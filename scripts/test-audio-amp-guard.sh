#!/bin/bash
# ============================================================================
# test-audio-amp-guard.sh — banco de audio-amp-guard.sh (sin root)
#
# Simula por rutas AG_* y PATH-stubs el sysfs (amps, PCI de audio, PCI del SPI),
# el /proc de ALSA y el kernel log. Lo que decide es la PRUEBA REAL: cada
# llamada a journalctl con --since devuelve el contenido de un escenario.
#
# Escenarios:
#   T1-T2   probe: sano → rc 0 / atascado → rc 1
#   T3-T4   recover: reparado en el peldaño 1 / en el 3 (escrituras exactas)
#   T5-T6   recover: escalera agotada → marcado, aviso; no reintenta salvo --force
#   T7-T9   probe no concluyente (sin amps / sin tarjeta / sin kernel log) → rc 2
#   T10-T11 WAV de silencio y de tono bien formados
#   T12     --dry-run no toca nada
#   T13     status lee el veredicto
#   T14     candado entre instancias
#   T15     watch: prueba inicial + reacción a fallos (sano y atascado al arrancar)
#   T16-T18 tarjeta ocupada por PipeWire: sin --hold no concluyente; con --hold pausa
#           el audio, prueba directo y reanuda; nunca "mezcla por encima" (falso OK
#           del 21-dic 14:59)
# Uso: ./test-audio-amp-guard.sh   (sin root)
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/audio-amp-guard.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}
has() { grep -q -- "$2" "$1" 2>/dev/null && echo yes || echo no; }

A0="spi0-CSC3551:00-cs35l41-hda.0"
A1="spi0-CSC3551:00-cs35l41-hda.1"
HDA="0000:00:1f.3"
SPI="0000:00:1e.3"
TODOS="rebind-amps rebind-hda rescan-spi rescan-hda"   # la escalera COMPLETA (experimental)
PUP="kernel: cs35l41-hda $A0: Failed waiting for CS35L41_PUP_DONE_MASK: -110"

mktree() {  # construye $T (sysfs + proc falsos)
    local d="$T/sys/devices/pci0000:00"
    local spk="$d/$SPI/pxa2xx-spi.5/spi_master/spi0"
    local snd="$d/$HDA/skl_hda_dsp_generic/sound/card0"
    mkdir -p "$spk/$A0" "$spk/$A1" "$snd/pcm0p" \
        "$T/proc/asound/card0/pcm0p" "$T/proc/asound/card0/pcm31p" \
        "$T/sys/bus/spi/devices" "$T/sys/bus/spi/drivers/cs35l41-hda" \
        "$T/sys/bus/pci/devices" "$T/sys/bus/pci/drivers/intel-lpss" \
        "$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl" "$T/sys/class/sound" \
        "$d/$SPI" "$d/$HDA" "$T/run" "$T/scen" "$T/bin"
    echo "spi:cs35l41-hda" > "$spk/$A0/modalias"
    echo "spi:cs35l41-hda" > "$spk/$A1/modalias"
    ln -s "$spk/$A0" "$T/sys/bus/spi/devices/$A0"
    ln -s "$spk/$A1" "$T/sys/bus/spi/devices/$A1"
    ln -s "$spk/$A0" "$T/sys/bus/spi/drivers/cs35l41-hda/$A0"
    ln -s "$spk/$A1" "$T/sys/bus/spi/drivers/cs35l41-hda/$A1"
    ln -s "$d/$SPI" "$T/sys/bus/pci/devices/$SPI"
    ln -s "$d/$HDA" "$T/sys/bus/pci/devices/$HDA"
    ln -s "$d/$SPI" "$T/sys/bus/pci/drivers/intel-lpss/$SPI"
    ln -s "$d/$HDA" "$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl/$HDA"
    ln -s "$T/sys/bus/pci/drivers/intel-lpss" "$d/$SPI/driver"
    ln -s "$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl" "$d/$HDA/driver"
    : > "$T/sys/bus/pci/rescan"; : > "$d/$SPI/remove"; : > "$d/$HDA/remove"
    ln -s "$snd" "$T/sys/class/sound/card0"
    for p in 0 31; do
        id="HDA Analog (*)"; [ "$p" = 31 ] && id="Deepbuffer HDA Analog (*)"
        printf 'card: 0\ndevice: %s\nsubdevice: 0\nstream: PLAYBACK\nid: %s\nname: \n' "$p" "$id" \
            > "$T/proc/asound/card0/pcm${p}p/info"
    done
    # --- stubs ---
    cat > "$T/bin/journalctl" <<EOF
#!/bin/bash
# -n 1 → comprobación de permisos; --since → escenario j<N>; -f → sigue y suelta líneas
[ -e "$T/journal_denied" ] && exit 1
prev=""; for a in "\$@"; do [ "\$prev" = -g ] && printf '%s\n' "\$a" > "$T/watch_pattern.txt"; prev="\$a"; done   # ronda 12: patrón vigilado
case " \$* " in
    *" -f "*) [ -f "$T/follow.txt" ] && cat "$T/follow.txt"; exit 0 ;;
esac
case " \$* " in *" -n 1 "*) exit 0 ;; esac
n=\$(cat "$T/scen/count" 2>/dev/null || echo 0); n=\$((n+1)); echo \$n > "$T/scen/count"
cat "$T/scen/j\$n.txt" 2>/dev/null
exit 0
EOF
    printf '#!/bin/sh\necho "$*" >> %s/logger.log\n' "$T" > "$T/bin/logger"
    cat > "$T/bin/aplay" <<EOF
#!/bin/bash
echo "\$*" >> "$T/aplay.log"
if [ -e "$T/aplay_busy" ]; then     #PipeWire tiene abierta la tarjeta (como Chrome el 21-dic)
    echo "aplay: main:831: audio open error: Device or resource busy" >&2
    exit 1
fi
cp "\${!#}" "$T/last.wav" 2>/dev/null
exit 0
EOF
    cat > "$T/bin/sudo" <<EOF
#!/bin/bash
echo "\$*" >> "$T/sudo.log"
case " \$* " in *" stop pipewire-pulse.socket"*) [ -e "$T/sudo_no_release" ] || rm -f "$T/aplay_busy" ;; esac   # pausar el audio libera la tarjeta (salvo simulación de fallo)
exit 0
EOF
    # loginctl con sesión gráfica (ronda 12: el vigía pregunta tipo y nombre, y
    # descarta la pantalla de login y a los usuarios de sistema)
    printf '#!/bin/sh\n[ "$1" = list-sessions ] && { echo "1 1000 jim seat0 tty2 yes -"; exit 0; }\ncase "$*" in *" -p Type "*) echo wayland ;; *" -p Name "*) echo jim ;; esac\n' > "$T/bin/loginctl"
    chmod +x "$T/bin/"*
}

new() {  # nuevo escenario: mktree + escenarios del kernel log (args: contenido j1..jN)
    T="$(mktemp -d)"; mktree
    local i=1 out
    for out in "$@"; do
        if [ -n "$out" ]; then printf '%s\n' "$out" > "$T/scen/j$i.txt"; fi
        i=$((i + 1))
    done
    touch "$T/.ref"   # referencia: todo archivo de sysfs más nuevo que esto fue ESCRITO
}
run() {  # run <args del guard> → rc (salida en $T/out.log); AG_STAGES_TEST cambia la escalera
    AG_SYSFS="$T/sys" AG_PROC="$T/proc" AG_RUN="$T/run" AG_PCI_TIMEOUT=0 \
    AG_STAGES="${AG_STAGES_TEST:-}" \
    AG_PROBE_WAIT=0 AG_REBIND_WAIT=0 AG_SETTLE=0 AG_WATCH_STARTUP=0 AG_DEBOUNCE=0 \
    PATH="$T/bin:$PATH" "$SCRIPT" "$@" > "$T/out.log" 2>&1
}
wlines() { [ -f "$1" ] && wc -l < "$1" || echo 0; }   # líneas escritas en un attr sysfs
sysw()   { find "$T/sys" -type f ! -name modalias -newer "$T/.ref" 2>/dev/null | wc -l; }
rm_t()   { rm -rf "$T"; }

# --- T1: sano -----------------------------------------------------------------
new ""; run probe; rc=$?
check "T1 probe sano rc" "0" "$rc"
check "T1 mensaje OK" "yes" "$(has "$T/logger.log" 'PRUEBA: OK')"
check "T1 no escribe sysfs" "0" "$(sysw)"
rm_t

# --- T2: atascado ---------------------------------------------------------------
new "$PUP"; run probe; rc=$?
check "T2 probe atascado rc" "1" "$rc"
check "T2 cuenta 1 fallo" "yes" "$(has "$T/logger.log" 'ATASCADO — 1 fallos')"
check "T2 no escribe sysfs" "0" "$(sysw)"
rm_t

# --- T3: reparado en el peldaño 1 -----------------------------------------------
new "$PUP
$PUP" ""; run recover; rc=$?
D="$T/sys/bus/spi/drivers/cs35l41-hda"
check "T3 recover rc" "0" "$rc"
check "T3 unbind de 2 amps" "2" "$(wlines "$D/unbind")"
check "T3 bind de 2 amps" "2" "$(wlines "$D/bind")"
check "T3 solo el peldaño 1" "yes" "$(has "$T/logger.log" 'Peldaño 1/1: rebind-amps')"
check "T3 no pasa a otro peldaño" "no" "$(has "$T/logger.log" 'Peldaño 2/')"
check "T3 REPARADO en rebind-amps" "yes" "$(has "$T/logger.log" 'REPARADO (rebind-amps)')"
check "T3 no llega a tocar PCI" "0" "$(wlines "$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl/unbind")"
check "T3 pausa el audio (sockets primero: son la puerta que lo re-levanta)" "yes" "$(has "$T/sudo.log" 'systemctl --user stop pipewire-pulse.socket pipewire.socket pipewire-pulse.service pipewire.service wireplumber.service')"
check "T3 reanuda el audio del usuario" "yes" "$(has "$T/sudo.log" 'systemctl --user start pipewire.socket pipewire-pulse.socket pipewire.service pipewire-pulse.service wireplumber.service')"
check "T3 avisa Sonido reparado" "yes" "$(has "$T/sudo.log" 'Sonido reparado')"
check "T3 sin marca de atasco" "no" "$([ -e "$T/run/amp-stuck" ] && echo yes || echo no)"
check "T3 veredicto OK" "yes" "$(has "$T/run/amp-last" ' OK tras rebind-amps')"
rm_t

# --- T4: reparado en el peldaño 3 (escalera completa experimental) ---------------
new "$PUP
$PUP" "$PUP" "$PUP
$PUP" ""; AG_STAGES_TEST="$TODOS" run recover; rc=$?
check "T4 recover rc" "0" "$rc"
check "T4 REPARADO en rescan-spi" "yes" "$(has "$T/logger.log" 'REPARADO (rescan-spi)')"
check "T4 unbind amps: 2 por peldaño × 3" "6" "$(wlines "$T/sys/bus/spi/drivers/cs35l41-hda/unbind")"
check "T4 bind amps: peldaños 1 y 2" "4" "$(wlines "$T/sys/bus/spi/drivers/cs35l41-hda/bind")"
SOF="$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl"
check "T4 audio PCI unbind (peldaño 2)" "1" "$(wlines "$SOF/unbind")"
check "T4 audio PCI bind (peldaño 2)" "1" "$(wlines "$SOF/bind")"
check "T4 audio PCI bind usa la dirección real" "yes" "$(has "$SOF/bind" "$HDA")"
LP="$T/sys/bus/pci/drivers/intel-lpss"
check "T4 SPI PCI unbind (peldaño 3)" "1" "$(wlines "$LP/unbind")"
check "T4 SPI PCI remove" "1" "$(wlines "$T/sys/devices/pci0000:00/$SPI/remove")"
check "T4 rescan PCI (una vez)" "1" "$(wlines "$T/sys/bus/pci/rescan")"
check "T4 el audio no se remueve (peldaño 4 no alcanzado)" "0" "$(wlines "$T/sys/devices/pci0000:00/$HDA/remove")"
rm_t

# --- T5: escalera agotada ---------------------------------------------------------
new "$PUP" "$PUP" "$PUP" "$PUP" "$PUP"; AG_STAGES_TEST="$TODOS" run recover; rc=$?
check "T5 recover rc" "1" "$rc"
check "T5 marca de atasco" "yes" "$([ -e "$T/run/amp-stuck" ] && echo yes || echo no)"
check "T5 mensaje SIN SOLUCIÓN" "yes" "$(has "$T/logger.log" 'SIN SOLUCIÓN POR SOFTWARE (4 peldaños)')"
check "T5 aviso apagado completo" "yes" "$(has "$T/sudo.log" 'apagado completo')"
check "T5 remueve audio (peldaño 4)" "1" "$(wlines "$T/sys/devices/pci0000:00/$HDA/remove")"
check "T5 rescan PCI (peldaños 3 y 4)" "2" "$(wlines "$T/sys/bus/pci/rescan")"
check "T5 veredicto ATASCADO" "yes" "$(has "$T/run/amp-last" ' ATASCADO ')"
check "T5 audio del usuario reanudado" "yes" "$(has "$T/sudo.log" 'systemctl --user start pipewire.socket pipewire-pulse.socket pipewire.service pipewire-pulse.service wireplumber.service')"
# T6: no reintenta sin --force; con --force sí
n=$(wlines "$T/aplay.log"); run recover; rc=$?
check "T6 sin --force rc" "1" "$rc"
check "T6 sin --force avisa escalera agotada" "yes" "$(has "$T/logger.log" 'ESCALERA ya agotada')"
check "T6 sin --force no prueba de nuevo" "$n" "$(wlines "$T/aplay.log")"
run status
check "T6 status lee ATASCADO" "yes" "$(has "$T/out.log" 'amps: ATASCADO')"
run recover --force; rc=$?
check "T6 con --force vuelve a probar" "yes" "$([ "$(wlines "$T/aplay.log")" -gt "$n" ] && echo yes || echo no)"
rm_t

# --- T19: por defecto la escalera es SOLO rebind-amps. Medido 21-dic 15:09: los
#     peldaños PCI no curan y rescan-spi rompe el controlador hasta reiniciar ----
new "$PUP" "$PUP"; run recover; rc=$?
check "T19 escalera por defecto rc" "1" "$rc"
check "T19 solo 1 peldaño" "yes" "$(has "$T/logger.log" 'SIN SOLUCIÓN POR SOFTWARE (1 peldaños)')"
check "T19 no desvincula la función PCI de audio" "0" "$(wlines "$T/sys/bus/pci/drivers/sof-audio-pci-intel-mtl/unbind")"
check "T19 ni remueve ni re-escanea PCI" "0" "$(( $(wlines "$T/sys/bus/pci/rescan") + $(wlines "$T/sys/devices/pci0000:00/$SPI/remove") + $(wlines "$T/sys/devices/pci0000:00/$HDA/remove") ))"
check "T19 el rebind de amps sí se hizo" "2" "$(wlines "$T/sys/bus/spi/drivers/cs35l41-hda/unbind")"
check "T19 marca atasco y avisa" "yes" "$(has "$T/sudo.log" 'apagado completo')"
rm_t
# T20: AG_STAGES filtra desconocidos y repetidos
new "$PUP" "$PUP" "$PUP" "$PUP" "$PUP" "$PUP"; AG_STAGES_TEST="rebind-amps rebind-hda rebind-hda inventado" run recover; rc=$?
check "T20 AG_STAGES: 2 peldaños válidos, sin repetidos ni inventados" "yes" "$(has "$T/logger.log" 'SIN SOLUCIÓN POR SOFTWARE (2 peldaños)')"
rm_t

# --- T7-T9: prueba no concluyente → rc 2, nunca falso OK ---------------------------
new ""; rm "$T/sys/bus/spi/devices/$A0" "$T/sys/bus/spi/devices/$A1"; run probe; rc=$?
check "T7 sin amps rc" "2" "$rc"
check "T7 sin amps mensaje" "yes" "$(has "$T/logger.log" 'no hay amps')"
rm_t
new ""; rm -rf "$T/proc"; run probe; rc=$?
check "T8 sin tarjeta rc" "2" "$rc"
check "T8 sin tarjeta mensaje" "yes" "$(has "$T/logger.log" 'sin tarjeta de sonido')"
rm_t
new "$PUP"; : > "$T/journal_denied"; run probe; rc=$?
check "T9 sin kernel log rc (no falso OK)" "2" "$rc"
check "T9 sin kernel log mensaje" "yes" "$(has "$T/logger.log" 'no puedo leer el kernel log')"
rm_t

# --- T10-T11: WAV de la prueba -----------------------------------------------------
wav_head() { [ "$(head -c 4 "$1")" = RIFF ] && [ "$(dd if="$1" bs=1 skip=8 count=4 2>/dev/null)" = WAVE ] && echo yes || echo no; }
wav_signal() { [ "$(tail -c +45 "$1" | tr -d '\000' | wc -c)" -gt 0 ] && echo yes || echo no; }   # datos no cero
new ""; run probe
check "T10 silencio: cabecera RIFF/WAVE" "yes" "$(wav_head "$T/last.wav")"
check "T10 silencio: 44 B cabecera + 192000 B datos" "192044" "$(stat -c %s "$T/last.wav" 2>/dev/null || echo 0)"
check "T10 silencio: solo ceros tras la cabecera" "no" "$(wav_signal "$T/last.wav")"
rm_t
new ""; run probe --tone
check "T11 tono: 44 B + 28800 muestras × 4 B" "115244" "$(stat -c %s "$T/last.wav" 2>/dev/null || echo 0)"
check "T11 tono: con señal (no silencio)" "yes" "$(wav_signal "$T/last.wav")"
rm_t

# --- T12: --dry-run no toca nada ----------------------------------------------------
new ""; run recover --dry-run; rc=$?
check "T12 dry-run rc (simula atascado)" "1" "$rc"
check "T12 dry-run imprime peldaños" "yes" "$(has "$T/logger.log" 'DRY: echo')"
check "T12 dry-run no escribe sysfs" "0" "$(sysw)"
check "T12 dry-run no reproduce" "0" "$(wlines "$T/aplay.log")"
check "T12 dry-run no marca atasco" "no" "$([ -e "$T/run/amp-stuck" ] && echo yes || echo no)"
rm_t
new ""; run status
check "T13 status sin veredicto" "yes" "$(has "$T/out.log" 'sin veredicto')"
rm_t

# --- T14: candado entre instancias ---------------------------------------------------
new ""; (
    exec 8>"$T/run/amp-guard.lock"; flock 8
    run probe; echo "$?" > "$T/rc14"; sleep 0 ) &
wait
check "T14 con el candado ocupado rc" "3" "$(cat "$T/rc14")"
rm_t

# --- T15: watch ----------------------------------------------------------------------
new "" "" "" ""; printf '%s\n%s\n' "$PUP" "$PUP" > "$T/follow.txt"; run watch; rc=$?
check "T15 watch sano rc" "0" "$rc"
check "T15 watch: prueba inicial + 1 por cada fallo leído" "3" "$(wlines "$T/aplay.log")"
check "T15 watch sano: no lanza escalera" "no" "$(has "$T/logger.log" 'ATASCADO confirmado')"
rm_t
new "$PUP" ""; run watch; rc=$?
check "T15 watch atascado al arrancar: revisa con origen" "yes" "$(has "$T/logger.log" 'posible atasco (origen: arranque)')"
check "T15 watch: reparado por la escalera" "yes" "$(has "$T/logger.log" 'REPARADO (rebind-amps)')"
rm_t

# --- T16: tarjeta ocupada por PipeWire (el falso OK del 21-dic 14:59) ---------------
new ""; : > "$T/aplay_busy"; run probe; rc=$?
check "T16 ocupada sin --hold: no concluyente (nunca falso OK)" "2" "$rc"
check "T16 ocupada sin --hold: no pausa el audio" "no" "$(has "$T/sudo.log" 'stop pipewire-pulse')"
rm_t
new ""; : > "$T/aplay_busy"; run probe --hold; rc=$?
check "T16 ocupada con --hold: rc" "0" "$rc"
check "T16 ocupada con --hold: pausa para probar directo" "yes" "$(has "$T/logger.log" 'audio del usuario en pausa')"
check "T16 ocupada con --hold: reanuda al terminar" "yes" "$(has "$T/sudo.log" 'start pipewire.socket pipewire-pulse.socket pipewire.service pipewire-pulse.service wireplumber.service')"
check "T16 ocupada con --hold: veredicto OK real" "yes" "$(has "$T/logger.log" 'PRUEBA: OK')"
rm_t
new "$PUP" ""; : > "$T/aplay_busy"; run recover; rc=$?
check "T17 ocupada + atascado: rc" "0" "$rc"
check "T17 ocupada + atascado: detecta el atasco de verdad" "yes" "$(has "$T/logger.log" 'ATASCADO confirmado por prueba real (1 fallos)')"
check "T17 ocupada + atascado: reparado en peldaño 1" "yes" "$(has "$T/logger.log" 'REPARADO (rebind-amps)')"
check "T17 ocupada + atascado: audio reanudado una sola vez" "1" "$(grep -c 'start pipewire.socket' "$T/sudo.log")"
rm_t
new "$PUP"; : > "$T/aplay_busy"; : > "$T/sudo_no_release"; run probe --hold; rc=$?
check "T18 ocupada y no se libera: rc no concluyente" "2" "$rc"
check "T18 ocupada y no se libera: aviso" "yes" "$(has "$T/logger.log" 'no pude liberar la tarjeta')"
check "T18 ocupada y no se libera: aun así reanuda" "yes" "$(has "$T/sudo.log" 'start pipewire.socket')"
rm_t

# --- T19 (ronda 12, M10): candado de usuario -------------------------------------------------
# /run/zenbook-duo es de root: un usuario común no puede abrir el candado del sistema.
# Antes: "Permiso denegado" y respuesta engañosa "candado ocupado". Ahora usa un
# candado propio y prueba igual.
new ""; mkdir -p "$T/xdg"; chmod 555 "$T/run"
AG_SYSFS="$T/sys" AG_PROC="$T/proc" AG_RUN="$T/run" AG_PROBE_WAIT=0 \
    AG_SYSFS_X=1 XDG_RUNTIME_DIR="$T/xdg" PATH="$T/bin:$PATH" \
    "$SCRIPT" probe > "$T/out.log" 2>&1; rc=$?
check "T19 candado de usuario: rc (sano)" "0" "$rc"
check "T19 candado de usuario: avisa que es de usuario" "yes" "$(has "$T/logger.log" 'candado de usuario')"
check "T19 candado de usuario: no hay permiso denegado" "no" "$(grep -q 'Permiso denegado\|Permission denied' "$T/out.log" && echo yes || echo no)"
check "T19 candado de usuario: no dice 'otra instancia'" "no" "$(has "$T/logger.log" 'otra instancia')"
check "T19 candado de usuario: el candado vive en el runtime del usuario" "yes" "$([ -e "$T/xdg/audio-amp-guard.$(id -u).lock" ] && echo yes || echo no)"
chmod 755 "$T/run"; rm_t
new "$PUP"; mkdir -p "$T/xdg"; chmod 555 "$T/run"
AG_SYSFS="$T/sys" AG_PROC="$T/proc" AG_RUN="$T/run" AG_PROBE_WAIT=0 \
    XDG_RUNTIME_DIR="$T/xdg" PATH="$T/bin:$PATH" \
    "$SCRIPT" probe > "$T/out.log" 2>&1; rc=$?
check "T19 candado de usuario: detecta atasco igual (rc 1)" "1" "$rc"
chmod 755 "$T/run"; rm_t

# --- T20 (ronda 12, mejora 4): la pantalla de login no es la sesión del dueño ----------------
new ""; touch "$T/aplay_busy"
printf '#!/bin/sh\n[ "$1" = list-sessions ] && { echo "7 129 gdm seat0 tty1 yes closing"; echo "1 1000 jim seat0 tty2 yes -"; exit 0; }\ncase "$*" in *" -p Type "*) echo wayland ;; *" -p Name "*) case "$2" in 7) echo gdm ;; *) echo jim ;; esac ;; esac\n' > "$T/bin/loginctl"
chmod +x "$T/bin/loginctl"
run probe --hold; rc=$?
check "T20 con saludo + dueño: pausa el audio del DUEÑO" "yes" "$(grep -q -- '-u #1000' "$T/sudo.log" && echo yes || echo no)"
check "T20 con saludo + dueño: nunca actúa como el saludo" "no" "$(grep -q -- '-u #129' "$T/sudo.log" && echo yes || echo no)"
check "T20 con saludo + dueño: rc" "0" "$rc"
rm_t
new ""; touch "$T/aplay_busy"
printf '#!/bin/sh\n[ "$1" = list-sessions ] && { echo "7 129 gdm seat0 tty1 yes -"; exit 0; }\ncase "$*" in *" -p Type "*) echo wayland ;; *" -p Name "*) echo gdm ;; esac\n' > "$T/bin/loginctl"
chmod +x "$T/bin/loginctl"
run probe --hold; rc=$?
check "T20 solo saludo: no concluyente (rc 2), nunca falso OK" "2" "$rc"
check "T20 solo salido: no actúa como el saludo" "no" "$([ -e "$T/sudo.log" ] && grep -q -- '-u #' "$T/sudo.log" && echo yes || echo no)"
rm_t

# --- T21 (ronda 12, mejora 2): patrón de vigilancia amplio -----------------------------------
new "" "" "" ""; : > "$T/follow.txt"; run watch; rc=$?
PAT=$(cat "$T/watch_pattern.txt" 2>/dev/null)
check "T21 watch registra el patrón vigilado" "yes" "$([ -n "$PAT" ] && echo yes || echo no)"
check "T21 vigila el timeout clásico" "yes" "$(printf '%s\n' "$PUP" | grep -q -P -- "$PAT" && echo yes || echo no)"
for msg in "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.1: Wake failed, re-enter hibernate: -42" \
           "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.1: Timed out waking device" \
           "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.1: Unable to exit Hibernate." \
           "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.1: IRQ sync failed to resume: -22"; do
    check "T21 vigila: ${msg##*: }" "yes" "$(printf '%s\n' "$msg" | grep -q -P -- "$PAT" && echo yes || echo no)"
done
for msg in "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.0: Firmware Loaded - Type: spk-prot, Gain: 17" \
           "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.0: Calibration applied: R0=10293" \
           "cs35l41-hda spi0-CSC3551:00-cs35l41-hda.0: DSP1: Firmware: 400a4 vendor: 0x2 v.0, 2 algorithms"; do
    check "T21 ignora mensaje rutinario: ${msg##*: }" "no" "$(printf '%s\n' "$msg" | grep -q -P -- "$PAT" && echo yes || echo no)"
done
check "T21 watch con patrón amplio: rc" "0" "$rc"
rm_t

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
