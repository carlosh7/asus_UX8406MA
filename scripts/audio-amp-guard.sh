#!/bin/bash
# ============================================================================
# audio-amp-guard.sh — prueba REAL + escalera de recuperación de los
# amplificadores CS35L41 (parlantes mudos)
#
# Ronda 11 (2026-12-21). Sustituye la lógica de resume-audio-repair.sh (ronda
# 10c), que deducía el estado contando mensajes del kernel en una ventana y
# llegó a reportar "REPARADO" 3 veces el 19-dic con los amps aún atascados.
#
# Medido en Maverick (journal 29-oct → 21-dic):
#   · El atasco nace en un despertar y sobrevive al reinicio tibio, al reset por
#     hardware del driver ("Asserting Reset"), a la recarga de firmware y al
#     unbind/bind. Solo un apagado real lo ha limpiado.
#   · Los amps solo intentan encender (PUP) cuando algo reproduce: "no hay
#     fallos en el log" no significa "sanan"; significa que nadie reprodujo.
#
# Por eso TODO se decide con una prueba real: reproduce 1 s de silencio directo
# por ALSA y mira si el kernel registró CS35L41_PUP_DONE_MASK justo después.
# La prueba tiene que ser DIRECTA: si PipeWire tiene la tarjeta abierta y
# mezclamos un silencio por encima, el amp ya está "encendido" y no vuelve a
# intentarlo → falso OK (visto el 21-dic 14:59). Por eso, si la tarjeta está
# ocupada, `recover` (y `probe --hold`) pausan el audio del usuario unos
# segundos, prueban directo y lo reanudan.
#
# Uso:
#   audio-amp-guard.sh probe [--hold]    solo prueba: rc 0 enciende, 1 atascado, 2 sin poder probar
#   audio-amp-guard.sh recover [--tone]  prueba; si falla, escalera; verifica tras cada peldaño
#   audio-amp-guard.sh watch             vigía (servicio): prueba al arrancar y tras cada fallo
#   audio-amp-guard.sh status            último veredicto de este arranque
#
# Escalera (prueba real tras cada peldaño). Por defecto SOLO 'rebind-amps'
# (unbind/bind de los amps: inofensivo, era lo único que hacía el hook 10c).
# Los otros peldaños existen pero van APAGADOS — medido el 21-dic (journal -t
# amp-guard, 15:09:44–15:10:19), kernel 7.0.0-48:
#   · rebind-hda  re-vincular la función PCI de audio: el unbind de SOF se aplica
#     pero devuelve error a userspace (ya se comprueba el estado real). Y no
#     sirve: un atasco que sobrevive a un reinicio tibio —que re-probea TODO—
#     no se cura re-vinculando una función.
#   · rescan-spi  remove/rescan del controlador SPI de los amps: ROMPE el
#     controlador hasta reiniciar ("sysfs: cannot create duplicate filename
#     '/kernel/software_nodes/node3/spi0'", los amps no vuelven).
#   · rescan-hda  remove/rescan de la función de audio: sin probar; mismo
#     razonamiento que rebind-hda.
# Solo para experimentos: AG_STAGES="rebind-amps rebind-hda" (no a la ligera).
#   Si la escalera no sirve: se marca el arranque como atascado y se avisa —
#   hace falta apagado completo (no reinicio). El vigía no vuelve a intentar en
#   este arranque salvo `recover --force`.
#
# Testable: rutas AG_* + PATH-stubs de journalctl/logger/aplay/sudo/loginctl
# (test-audio-amp-guard.sh).
# ============================================================================
set -u

MODE="recover"; TONE=0; DRY=0; FORCE=0; HOLD=0
for arg in "$@"; do
    case "$arg" in
        probe|recover|watch|status) MODE="$arg" ;;
        --tone) TONE=1 ;;
        --dry-run) DRY=1 ;;
        --force) FORCE=1 ;;
        --hold) HOLD=1 ;;
        *) echo "uso: $(basename "$0") [probe|recover|watch|status] [--tone] [--dry-run] [--force] [--hold]" >&2; exit 2 ;;
    esac
done

SYSFS="${AG_SYSFS:-/sys}"
PROC="${AG_PROC:-/proc}"
RUNDIR="${AG_RUN:-/run/zenbook-duo}"
AMP_DRIVER="${AG_AMP_DRIVER:-cs35l41-hda}"
PUP_MSG="${AG_PUP_MSG:-CS35L41_PUP_DONE_MASK}"
# Ronda 12 (mejora 2): el vigía vigila las demás formas de fallar de los amps
# (… failed, Timed out waking device, Unable to exit Hibernate, IRQ sync …)
# además del texto exacto del timeout: si una actualización del kernel lo
# reformula, antes quedaba ciego para los despertares. Los mensajes rutinarios
# (Firmware Loaded, Calibration applied…) no disparan nada.
WATCH_MSG="${AG_WATCH_MSG:-$PUP_MSG|cs35l41.*(ailed|imed out|Unable|IRQ sync|rror)}"
PROBE_WAIT="${AG_PROBE_WAIT:-1.5}"      # s entre reproducir y leer el kernel log
REBIND_WAIT="${AG_REBIND_WAIT:-2}"      # s entre desvincular y volver a vincular
SETTLE="${AG_SETTLE:-4}"                # s tras vincular, antes de probar
DEV_TIMEOUT="${AG_DEV_TIMEOUT:-20}"     # s máximas esperando que un dispositivo vuelva
WATCH_STARTUP="${AG_WATCH_STARTUP:-60}" # s tras arrancar el vigía antes de la 1ª prueba
WATCH_DEBOUNCE="${AG_DEBOUNCE:-8}"      # s de calma tras un fallo, antes de probar
LOCK="$RUNDIR/amp-guard.lock"
STUCK="$RUNDIR/amp-stuck"               # este arranque la escalera ya se agotó
RESULT="$RUNDIR/amp-last"               # último veredicto (lo leen `status` y el doctor)
ALL_STAGES="rebind-amps rebind-hda rescan-spi rescan-hda"
STAGES=""
for s in ${AG_STAGES:-rebind-amps}; do      # solo nombres conocidos, sin repetidos
    case " $STAGES " in *" $s "*) continue ;; esac
    case " $ALL_STAGES " in *" $s "*) STAGES="$STAGES $s" ;; esac
done
STAGES="${STAGES# }"
[ -n "$STAGES" ] || STAGES="rebind-amps"
N_STAGES=$(echo "$STAGES" | wc -w)
PCI_TIMEOUT="${AG_PCI_TIMEOUT:-10}"     # s máximas esperando a que un (un)bind se aplique
# Audio del usuario en pausa. Los servicios son activados POR SOCKET: si solo se
# detienen, el primer cliente que reconecta (Chrome) los levanta en el mismo
# segundo y la tarjeta no llega a liberarse (visto el 21-dic 15:05: "Stopped
# pipewire-pulse.service" → "Started pipewire-pulse.service", mismo PID). Hay
# que bajar también los sockets, que son la puerta.
AUDIO_STOP=(pipewire-pulse.socket pipewire.socket pipewire-pulse.service pipewire.service wireplumber.service)
AUDIO_START=(pipewire.socket pipewire-pulse.socket pipewire.service pipewire-pulse.service wireplumber.service)

mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR="$(mktemp -d)"   # /run no escribible sin root
[ "$(id -u)" -eq 0 ] && chmod 755 "$RUNDIR" 2>/dev/null || true   # solo root: el dueño de una carpeta se daría permiso a sí mismo
# Archivos transitorios (WAV de prueba, salida de aplay): en la carpeta del
# sistema si es escribible y, si no, en una propia (ronda 12, M10: un usuario
# común no puede escribir en /run/zenbook-duo y la prueba se quedaba sin WAV).
WORKDIR="$RUNDIR"
if [ ! -w "$RUNDIR" ]; then
    WORKDIR="$(mktemp -d)"
    trap 'rm -rf "$WORKDIR"' EXIT
fi
PUP_COUNT=0
AMPS=()
HDA_PCI=""
SPI_PCI=""
CARD_NUM=""; CARD_DEV=""
HELD=0          # 1 = audio del usuario pausado por nosotros (hay que reanudarlo)
APLAY_BUSY=0
PCI_DRIVER=""   # driver de la última función PCI desvinculada (lo usa bind_pci)

say() {  # siempre al journal (tag amp-guard) y a stderr (la unidad manda stderr a null
         # para no duplicar; los hijos del vigía la redirigen a /dev/null)
    logger -t amp-guard -- "$*" 2>/dev/null || true
    echo "$*" >&2
    return 0
}
pause() { [ "$DRY" -eq 1 ] || sleep "$1"; }

# --- Usuario gráfico (notificaciones, audio en pausa) --------------------------
gui_uid() {  # uid de la sesión gráfica de un usuario normal. Ronda 12 (mejora 4):
             # la pantalla de login también ocupa seat0 y se tomaba la primera;
             # con varias sesiones se pausaba el audio del usuario equivocado.
    local sid _uid user _seat _rest t u
    while read -r sid _uid user _seat _rest; do
        t=$(loginctl show-session "$sid" -p Type --value 2>/dev/null)
        case "$t" in wayland|x11) ;; *) continue ;; esac
        u=$(loginctl show-session "$sid" -p Name --value 2>/dev/null)
        [ -n "$u" ] || u="$user"
        if [ "$(id -u "$u" 2>/dev/null || echo 0)" -ge 1000 ]; then
            id -u "$u"
            return 0
        fi
    done < <(loginctl list-sessions --no-legend 2>/dev/null)
    return 1
}
as_gui() {  # as_gui <cmd...> — como el usuario de la sesión, con su bus
    local uid; uid=$(gui_uid)
    [ -n "$uid" ] || return 1
    [ "$DRY" -eq 1 ] && { say "DRY: (usuario $uid) $*"; return 0; }
    sudo -u "#$uid" env XDG_RUNTIME_DIR="/run/user/$uid" \
        DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" "$@"
}
notify() { as_gui notify-send -t 8000 -u critical -a 'Zenbook Duo' "$1" "$2"; }
audio_hold() {     # libera la tarjeta: PipeWire/WirePlumber abajo (WirePlumber además
    [ "$HELD" -eq 1 ] && return 0   # muere con un assert de ALSA si la tarjeta cambia debajo)
    as_gui systemctl --user stop "${AUDIO_STOP[@]}"
    HELD=1
}
audio_release() {  # reanuda el audio del usuario
    [ "$HELD" -eq 1 ] || return 0
    as_gui systemctl --user start "${AUDIO_START[@]}"
    HELD=0
}

# --- Descubrimiento dinámico (nada de rutas fijas) -----------------------------
amp_devices() {  # nombres de dispositivo de los amps, vinculados o no
    local d
    for d in "$SYSFS"/bus/spi/devices/*/; do
        [ -r "${d}modalias" ] || continue
        grep -q ":$AMP_DRIVER\$" "${d}modalias" 2>/dev/null && basename "${d%/}"
    done
}
bound_amps() {  # cuántos amps están vinculados al driver
    local n=0 d
    for d in $(amp_devices); do
        [ -L "$SYSFS/bus/spi/drivers/$AMP_DRIVER/$d" ] && n=$((n + 1))
    done
    echo "$n"
}
find_analog_pcm() {  # → "tarjeta dispositivo" del PCM analógico (parlantes)
    local f id card dev
    for f in "$PROC"/asound/card[0-9]*/pcm[0-9]*p/info; do
        [ -r "$f" ] || continue
        id=$(sed -n 's/^id: *//p' "$f" 2>/dev/null | head -1)
        case "$id" in *Analog*) ;; *) continue ;; esac
        case "$id" in *Deepbuffer*) continue ;; esac
        card=$(sed -n 's/^card: *//p' "$f" | head -1)
        dev=$(sed -n 's/^device: *//p' "$f" | head -1)
        [ -n "$card" ] && [ -n "$dev" ] && { echo "$card $dev"; return 0; }
    done
    return 1
}
card_present() { find_analog_pcm >/dev/null 2>&1 && echo 1 || echo 0; }
pci_addr_of() {  # $1=ruta sysfs → 0000:00:1f.3 (vacío si no cuelga del bus PCI)
    realpath "$1" 2>/dev/null \
        | grep -oE '/pci[0-9a-f]{4}:[0-9a-f]{2}/[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f]/' \
        | head -1 | cut -d/ -f3
}
pci_driver() { basename "$(readlink "$SYSFS/bus/pci/devices/$1/driver" 2>/dev/null)" 2>/dev/null; }

locate() {  # deja en AMPS/HDA_PCI/SPI_PCI/CARD_* lo que hay en este equipo
    local a pcm
    AMPS=()
    for a in $(amp_devices); do AMPS+=("$a"); done
    SPI_PCI=""; HDA_PCI=""
    if [ "${#AMPS[@]}" -gt 0 ]; then
        SPI_PCI=$(pci_addr_of "$SYSFS/bus/spi/devices/${AMPS[0]}")
    fi
    pcm=$(find_analog_pcm) && read -r CARD_NUM CARD_DEV <<< "$pcm" \
        && HDA_PCI=$(pci_addr_of "$SYSFS/class/sound/card$CARD_NUM")
}

# --- Acciones sobre sysfs (con --dry-run solo se imprimen) ---------------------
syswrite() {  # syswrite <archivo> <valor>   (>> para que el banco de pruebas las recoja)
    if [ "$DRY" -eq 1 ]; then say "DRY: echo '$2' > $1"; return 0; fi
    echo "$2" >> "$1" 2>/dev/null
}
unbind_amps() { local d; for d in ${AMPS[@]+"${AMPS[@]}"}; do syswrite "$SYSFS/bus/spi/drivers/$AMP_DRIVER/unbind" "$d"; done; }
bind_amps()   { local d; for d in ${AMPS[@]+"${AMPS[@]}"}; do syswrite "$SYSFS/bus/spi/drivers/$AMP_DRIVER/bind" "$d"; done; }
unbind_pci() {  # $1=dirección. Se comprueba el ESTADO, no el rc de la escritura:
    local t=0           # el unbind de SOF se aplicó pero devolvió error (21-dic 15:09:53)
    PCI_DRIVER=$(pci_driver "$1")
    [ -n "$PCI_DRIVER" ] || { say "unbind $1: no hay driver vinculado"; return 1; }
    syswrite "$SYSFS/bus/pci/drivers/$PCI_DRIVER/unbind" "$1"
    [ "$DRY" -eq 1 ] && return 0
    [ "$PCI_TIMEOUT" -gt 0 ] || return 0     # 0 = sin verificación (banco de pruebas)
    while [ "$(pci_bound "$1")" -ge 1 ] && [ "$t" -lt $((PCI_TIMEOUT * 2)) ]; do
        sleep 0.5; t=$((t + 1))
    done
    [ "$(pci_bound "$1")" -eq 0 ] || { say "unbind $1: el kernel no lo soltó"; return 1; }
}
bind_pci() {    # $1=dirección — tras unbind_pci, que recuerda el driver en PCI_DRIVER
    local t=0
    [ -n "$PCI_DRIVER" ] || { say "bind $1: sin driver recordado (¿unbind previo?)"; return 1; }
    syswrite "$SYSFS/bus/pci/drivers/$PCI_DRIVER/bind" "$1"
    [ "$DRY" -eq 1 ] && return 0
    [ "$PCI_TIMEOUT" -gt 0 ] || return 0
    while [ "$(pci_bound "$1")" -lt 1 ] && [ "$t" -lt $((PCI_TIMEOUT * 2)) ]; do
        sleep 0.5; t=$((t + 1))
    done
    [ "$(pci_bound "$1")" -ge 1 ] || { say "bind $1: el driver no se vinculó"; return 1; }
}
pci_bound() { [ -e "$SYSFS/bus/pci/devices/$1/driver" ] && echo 1 || echo 0; }
remove_pci() { syswrite "$SYSFS/bus/pci/devices/$1/remove" 1; }
rescan_pci() { syswrite "$SYSFS/bus/pci/rescan" 1; }
wait_for() {  # wait_for <función que imprime un nº> <mínimo esperado>
    local t=0
    [ "$DRY" -eq 1 ] && return 0
    while [ "$("$1")" -lt "$2" ]; do
        sleep 1; t=$((t + 1))
        [ "$t" -ge "$DEV_TIMEOUT" ] && return 1
    done
    return 0
}

# --- Prueba real --------------------------------------------------------------
make_silence() {  # $1=archivo — WAV estéreo 48 kHz 16 bit, 1 s de ceros
    printf 'RIFF\x24\xee\x02\x00WAVEfmt \x10\x00\x00\x00\x01\x00\x02\x00\x80\xbb\x00\x00\x00\xee\x02\x00\x04\x00\x10\x00data\x00\xee\x02\x00' > "$1"
    head -c 192000 /dev/zero >> "$1"
}
make_tone() {  # $1=archivo — 0.6 s de 440 Hz a -18 dB con fundido (confirmación audible)
    python3 - "$1" <<'PY' 2>/dev/null || return 1
import math, struct, sys, wave
rate, n = 48000, 28800
amp = 32767 * 10 ** (-18 / 20)
w = wave.open(sys.argv[1], "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(rate)
w.writeframes(b"".join(struct.pack("<hh", v, v) for v in (
    int(amp * min(1.0, i / 480, (n - i) / 480) * math.sin(2 * math.pi * 440 * i / rate))
    for i in range(n))))
w.close()
PY
}
wav_of() {  # $1=0 silencio / 1 tono → $2=archivo
    if [ "$1" -eq 1 ] && make_tone "$2"; then return 0; fi
    make_silence "$2"
}
play_direct() {  # $1=wav $2=archivo de error → rc de aplay; APLAY_BUSY=1 si fue "ocupado"
    : > "$2"
    APLAY_BUSY=0
    LC_ALL=C timeout 10 aplay -q -D "plughw:CARD=$CARD_NUM,DEV=$CARD_DEV" "$1" 2>"$2" && return 0
    grep -qi busy "$2" && APLAY_BUSY=1
    return 1
}
one_line() { tr '\n' ' ' < "$1" 2>/dev/null | cut -c1-110; }

probe() {  # rc 0=enciende  1=atascado  2=no se pudo probar
    local wav t0 out rc err tries played
    PUP_COUNT=0
    [ "$DRY" -eq 1 ] && { say "DRY: prueba simulada como ATASCADO (se muestran los peldaños)"; return 1; }
    # Sin kernel log legible el conteo sería 0 → falso OK. Se exige poder leerlo.
    journalctl -k -n 1 --no-pager >/dev/null 2>&1 \
        || { say "PRUEBA: no puedo leer el kernel log (¿sin root?)"; return 2; }
    [ -n "$(amp_devices)" ] || { say "PRUEBA: no hay amps ($AMP_DRIVER) en sysfs"; return 2; }
    locate_pcm || { say "PRUEBA: sin tarjeta de sonido / PCM analógico"; return 2; }
    wav="$WORKDIR/probe.wav"; err="$WORKDIR/aplay.err"
    wav_of "$TONE" "$wav" || { say "PRUEBA: no pude generar el WAV"; return 2; }
    t0=$(date +%s)
    if ! play_direct "$wav" "$err"; then
        [ "$APLAY_BUSY" -eq 1 ] || { say "PRUEBA: aplay falló: $(one_line "$err")"; return 2; }
        # Tarjeta ocupada por PipeWire. Mezclar un silencio por encima NO vuelve a
        # pedir el encendido del amp (falso OK del 21-dic 14:59): hay que probar
        # directo, pausando el audio del usuario unos segundos.
        [ "$HOLD" -eq 1 ] || { say "PRUEBA: tarjeta ocupada por audio en curso (recover la pausa para probar)"; return 2; }
        audio_hold
        played=0
        for tries in 1 2 3 4 5; do
            if play_direct "$wav" "$err"; then played=1; break; fi
            [ "$APLAY_BUSY" -eq 1 ] || break
            pause 1
        done
        if [ "$played" -eq 0 ]; then
            say "PRUEBA: no pude liberar la tarjeta tras pausar el audio: $(one_line "$err")"
            return 2
        fi
        say "PRUEBA: la tarjeta estaba ocupada → audio del usuario en pausa durante la prueba"
    fi
    pause "$PROBE_WAIT"
    out=$(journalctl -k --no-pager --since "@$t0" 2>/dev/null); rc=$?
    if [ "$rc" -ne 0 ]; then say "PRUEBA: fallo leyendo el kernel log (rc=$rc)"; return 2; fi
    PUP_COUNT=$(printf '%s\n' "$out" | grep -c "$PUP_MSG")
    if [ "$PUP_COUNT" -gt 0 ]; then
        say "PRUEBA: ATASCADO — $PUP_COUNT fallos de encendido al reproducir"
        return 1
    fi
    say "PRUEBA: OK — los amps encienden (0 fallos de encendido)"
    return 0
}
locate_pcm() {  # solo el PCM (para reproducir el tono sin re-descubrir todo)
    local pcm
    pcm=$(find_analog_pcm) || return 1
    read -r CARD_NUM CARD_DEV <<< "$pcm"
}

# --- Escalera -----------------------------------------------------------------
stage_rebind_amps() {
    [ "${#AMPS[@]}" -gt 0 ] || { say "peldaño rebind-amps: sin amps en sysfs"; return 1; }
    unbind_amps; pause "$REBIND_WAIT"; bind_amps
    wait_for bound_amps "${#AMPS[@]}" \
        || { say "peldaño rebind-amps: los amps no volvieron a vincularse"; return 1; }
}
stage_rebind_hda() {
    [ -n "$HDA_PCI" ] || { say "peldaño rebind-hda: sin función PCI de audio"; return 1; }
    unbind_amps
    unbind_pci "$HDA_PCI" || { bind_amps; return 1; }
    pause "$REBIND_WAIT"
    bind_pci "$HDA_PCI" || return 1
    wait_for card_present 1 || { say "peldaño rebind-hda: la tarjeta de sonido no volvió"; return 1; }
    bind_amps
    wait_for bound_amps "${#AMPS[@]}" \
        || { say "peldaño rebind-hda: los amps no volvieron a vincularse"; return 1; }
}
stage_rescan_spi() {
    [ -n "$SPI_PCI" ] || { say "peldaño rescan-spi: sin controlador PCI del bus de los amps"; return 1; }
    unbind_amps
    unbind_pci "$SPI_PCI" || { bind_amps; return 1; }
    pause "$REBIND_WAIT"
    remove_pci "$SPI_PCI"
    pause "$REBIND_WAIT"
    rescan_pci
    # tras el rescan ACPI vuelve a enumerar los amps: no hace falta bind manual
    wait_for bound_amps "${#AMPS[@]}" || { say "peldaño rescan-spi: los amps no volvieron"; return 1; }
}
stage_rescan_hda() {
    [ -n "$HDA_PCI" ] || { say "peldaño rescan-hda: sin función PCI de audio"; return 1; }
    unbind_amps
    unbind_pci "$HDA_PCI" || { bind_amps; return 1; }
    pause "$REBIND_WAIT"
    remove_pci "$HDA_PCI"
    pause "$REBIND_WAIT"
    rescan_pci
    wait_for card_present 1 || { say "peldaño rescan-hda: la tarjeta de sonido no volvió"; return 1; }
    bind_amps
    wait_for bound_amps "${#AMPS[@]}" \
        || { say "peldaño rescan-hda: los amps no volvieron a vincularse"; return 1; }
}
run_stage() {
    case "$1" in
        rebind-amps) stage_rebind_amps ;;
        rebind-hda)  stage_rebind_hda ;;
        rescan-spi)  stage_rescan_spi ;;
        rescan-hda)  stage_rescan_hda ;;
        *) return 1 ;;
    esac
}

write_result() {  # $1=veredicto $2=detalle
    [ "$DRY" -eq 1 ] && return 0
    echo "$(date '+%F %T') $1 ${2:-}" > "$RESULT" 2>/dev/null || true
    chmod 644 "$RESULT" 2>/dev/null || true
}

probe_tone_confirm() {  # confirmación audible para el usuario (modo manual --tone);
    local wav err       # requiere la tarjeta libre (audio del usuario en pausa)
    locate_pcm || return 0
    wav="$WORKDIR/tone.wav"; err="$WORKDIR/aplay.err"
    make_tone "$wav" || return 0
    say "CONFIRMACIÓN: si escuchas un tono breve, los parlantes funcionan"
    play_direct "$wav" "$err" || say "CONFIRMACIÓN: el tono no pudo reproducirse: $(one_line "$err")"
}

recover() {
    local rc stage tried=0
    HOLD=1   # recover sí puede pausar el audio del usuario para probar directo
    if [ -e "$STUCK" ] && [ "$FORCE" -eq 0 ]; then
        say "ESCALERA ya agotada en este arranque (marcado en $STUCK) — para reintentar: $(basename "$0") recover --force"
        return 1
    fi
    [ "$DRY" -eq 1 ] || rm -f "$STUCK"
    locate
    probe; rc=$?
    if [ "$rc" -eq 0 ]; then
        [ "$TONE" -eq 1 ] && probe_tone_confirm
        audio_release
        write_result OK "sin intervención"
        return 0
    fi
    if [ "$rc" -eq 2 ]; then
        audio_release
        write_result DESCONOCIDO "la prueba no pudo ejecutarse"
        return 2
    fi

    say "ATASCADO confirmado por prueba real ($PUP_COUNT fallos) — aplicando escalera"
    audio_hold   # tarjeta libre para las pruebas y el tono; WirePlumber a salvo del assert
    for stage in $STAGES; do
        tried=$((tried + 1))
        say "Peldaño $tried/$N_STAGES: $stage"
        if run_stage "$stage"; then
            pause "$SETTLE"
            probe; rc=$?
            if [ "$rc" -eq 0 ]; then
                [ "$TONE" -eq 1 ] && probe_tone_confirm
                audio_release
                say "REPARADO ($stage): prueba real limpia tras el peldaño"
                notify "Sonido reparado" "Los amplificadores estaban atascados y se recuperaron ($stage)."
                write_result OK "tras $stage"
                return 0
            fi
        fi
    done
    audio_release
    [ "$DRY" -eq 1 ] || touch "$STUCK"
    say "SIN SOLUCIÓN POR SOFTWARE ($tried peldaños): el atasco solo se limpia con apagado completo"
    notify "Sonido: hace falta apagado completo" \
"Los amplificadores de los parlantes quedaron atascados al despertar y no se recuperaron solos. Guarda tu trabajo, apaga el equipo del todo (no reiniciar), espera 10 s y enciéndelo."
    write_result ATASCADO "la escalera no bastó ($tried peldaños)"
    return 1
}

trigger() {  # vigía: calma → prueba real (pausando audio si hace falta) → escalera solo
    pause "$WATCH_DEBOUNCE"   # si el atasco es real; si ya se agotó en este arranque, nada
    [ -e "$STUCK" ] && return 0
    say "VIGÍA: revisando posible atasco (origen: $1)"
    "$0" recover >/dev/null 2>&1
}

watch() {
    say "VIGÍA: primera prueba en ${WATCH_STARTUP}s; luego vigilando '$WATCH_MSG'"
    # Los amps solo fallan cuando algo reproduce: sin esta prueba inicial un
    # arranque mudo pasaría horas sin detectarse.
    pause "$WATCH_STARTUP"
    trigger "arranque"
    journalctl -k -f -n 0 -o cat -g "$WATCH_MSG" 2>/dev/null | while IFS= read -r _line; do
        trigger "fallo PUP"
    done
}

take_lock() {
    # Ronda 12 (M10): /run/zenbook-duo es de root. Un usuario común (`probe` sin
    # sudo) no puede abrir el candado del sistema: fallaba con "Permiso
    # denegado" y encima respondía "candado ocupado". Usa un candado propio.
    local lock="$LOCK"
    if [ ! -w "$RUNDIR" ]; then
        lock="${XDG_RUNTIME_DIR:-/tmp}/audio-amp-guard.$(id -u).lock"
        say "AVISO: candado de usuario ($lock): no coordina con el servicio del sistema"
    fi
    : >> "$lock" 2>/dev/null
    exec 9>>"$lock" || { say "no se puede abrir el candado ($lock)"; exit 3; }
    flock -n 9 || { say "otra instancia trabaja ahora mismo"; exit 3; }
}

case "$MODE" in
    status)
        if [ -r "$RESULT" ]; then
            case "$(cat "$RESULT")" in
                *" OK "*)         echo "amps: OK ($(cat "$RESULT"))" ;;
                *" ATASCADO "*)   echo "amps: ATASCADO ($(cat "$RESULT"))" ;;
                *)                echo "amps: sin veredicto útil ($(cat "$RESULT"))" ;;
            esac
        else
            echo "amps: sin veredicto en este arranque (el vigía prueba a los ${WATCH_STARTUP}s)"
        fi ;;
    watch) watch ;;
    probe)
        take_lock
        locate; probe; rc=$?
        audio_release
        exit "$rc" ;;
    recover)
        take_lock
        recover; exit $? ;;
esac
