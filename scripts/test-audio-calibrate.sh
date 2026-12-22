#!/bin/bash
# ============================================================================
# test-audio-calibrate.sh — banco de audio-calibrate.sh (ronda 12, M5)
#
# Bug: el script usaba números fijos — índice de tarjeta 0, numid 2/5/14/15 y
# los id de nodo 58/60 de PipeWire — que solo valen en un arranque recién hecho
# (el 21-dic el micrófono era el nodo 59: escribía en otro). Ahora todo se
# busca por nombre. Stubs por PATH: amixer, pw-dump, wpctl, sudo, udevadm.
# Nada toca el mezclador, PipeWire ni /etc.
# Uso: ./test-audio-calibrate.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/audio-calibrate.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

# scenario <L0:on|off> <R0:on|off>
scenario() {
    local T; T="$(mktemp -d)"
    mkdir -p "$T/bin" "$T/home/.config/easyeffects/output"
    echo '{"output": {"plugins": {"limiter#0": {}}}}' > "$T/home/.config/easyeffects/output/ZenbookDuo.json"
    echo "$1" > "$T/l0"; echo "$2" > "$T/r0"
    # amixer simulado: cget responde por nombre; cset/sset solo dejan rastro
    cat > "$T/bin/amixer" <<'STUB'
#!/bin/bash
echo "amixer $*" >> "$T/amixer.log"
case "$*" in          # la orden viene en $3 ("-c" y la tarjeta ocupan $1 y $2)
    *" cget "*)
        case "$*" in
            *"L0 DSP1 Firmware Load"*) echo "  : values=$(cat "$T/l0")" ;;
            *"R0 DSP1 Firmware Load"*) echo "  : values=$(cat "$T/r0")" ;;
            *"Speaker Phantom Jack"*)   echo "  : values=on" ;;
            *"Headphone Jack"*)         echo "  : values=off" ;;
            *) echo "  : values=?" ;;
        esac ;;
esac
exit 0
STUB
    # pw-dump simulado: los id cambian respecto al día que se escribió el script.
    # Como el de verdad: sin XDG_RUNTIME_DIR no encuentra PipeWire (es lo que deja
    # el «sudo -u <dueño>» del instalador: entorno limpio).
    cat > "$T/bin/pw-dump" <<'STUB'
#!/bin/bash
[ -n "${XDG_RUNTIME_DIR:-}" ] || { echo "Error connecting: No such file or directory" >&2; exit 1; }
echo "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR" >> "$T/pw.env"
cat <<JSON
[{"id":55,"info":{"props":{"media.class":"Audio/Sink","node.name":"alsa_output.pci-0000_00_1f_3.HiFi__HDMI3__sink"}}},
 {"id":78,"info":{"props":{"media.class":"Audio/Source","node.name":"alsa_input.pci-0000_00_1f_3.HiFi__Mic1__source","node.nick":"Meteor Lake-P HD Audio Controller Digital Microphone"}}},
 {"id":77,"info":{"props":{"media.class":"Audio/Sink","node.name":"alsa_output.pci-0000_00_1f_3.HiFi__Speaker__sink","node.nick":"Speaker"}}}]
JSON
STUB
    printf '#!/bin/bash\necho "wpctl $*" >> %s/wpctl.log\n' "$T" > "$T/bin/wpctl"
    printf '#!/bin/bash\necho "sudo $*" >> %s/sudo.log\nexec "$@"\n' "$T" > "$T/bin/sudo"
    printf '#!/bin/sh\nexit 0\n' > "$T/bin/udevadm"
    chmod +x "$T/bin/"*
    env -u XDG_RUNTIME_DIR HOME="$T/home" T="$T" PATH="$T/bin:/usr/bin:/bin" \
        ZB_AMP_UDEV_RULE="$T/udev.rules" bash "$SCRIPT" > "$T/out.log" 2>&1
    echo "$?" > "$T/rc"
    echo "$T"
}
n() {            # n [-E] <patrón> <archivo> → coincidencias (archivo ausente = 0)
    if [ "$1" = -E ]; then
        if [ -e "$3" ]; then grep -c -E -- "$2" "$3"; else echo 0; fi
    else
        if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi
    fi
}

# --- 1: firmware ya cargado → no se recarga nada -------------------------------------------
t=$(scenario on on)
check "1 termina bien" "0" "$(cat "$t/rc")"
check "1 con entorno limpio (sudo -u del instalador): PipeWire por el uid" "/run/user/$(id -u)" "$(sed -n '1s/^XDG_RUNTIME_DIR=//p' "$t/pw.env")"
check "1 ningún numid fijo" "0" "$(n 'numid=' "$t/amixer.log")"
check "1 L0 leído por nombre" "1" "$(n "cget iface=CARD,name='L0 DSP1 Firmware Load'" "$t/amixer.log")"
check "1 R0 leído por nombre" "1" "$(n "cget iface=CARD,name='R0 DSP1 Firmware Load'" "$t/amixer.log")"
check "1 jacks leídos por nombre" "2" "$(n -E "cget iface=CARD,name='(Speaker Phantom|Headphone) Jack'" "$t/amixer.log")"
check "1 firmware ya cargado: no lo recarga" "0" "$(n 'cset' "$t/amixer.log")"
check "1 volumen del parlante en el nodo de HOY (77)" "1" "$(n '^wpctl set-volume 77 1.0' "$t/wpctl.log")"
check "1 volumen del micrófono en el nodo de HOY (78)" "1" "$(n '^wpctl set-volume 78 1.0' "$t/wpctl.log")"
check "1 nunca escribe en los nodos viejos 58/60" "0" "$(n -E '^wpctl set-volume (58|60) ' "$t/wpctl.log")"
check "1 regla udev creada con amp-enable.sh" "yes" "$(grep -q 'amp-enable.sh' "$t/udev.rules" && echo yes || echo no)"
check "1 regla udev sin el amixer inválido" "no" "$(grep -q 'amixer -c %k' "$t/udev.rules" && echo yes || echo no)"
regla() { grep -v '^#' "$1" | tr -s '[:space:]' ' ' | sed 's/^ //;s/ $//'; }   # la regla sin comentarios ni espacios de más
check "1 la regla es la del repo" "yes" "$(regla "$t/udev.rules" | cmp -s - <(regla "$(dirname "$SCRIPT")/../config/udev/99-zenbook-duo-amp.rules") && echo yes || echo no)"
rm -rf "$t"

# --- 2: amplificador derecho apagado → se enciende, y solo él -------------------------------
t=$(scenario on off)
check "2 enciende R0 por nombre" "1" "$(n "cset iface=CARD,name='R0 DSP1 Firmware Load' 1" "$t/amixer.log")"
check "2 no toca L0 (ya estaba encendido)" "0" "$(n "cset iface=CARD,name='L0" "$t/amixer.log")"
check "2 termina bien" "0" "$(cat "$t/rc")"
rm -rf "$t"

# --- 3: izquierdo apagado → se enciende, y solo él --------------------------------------------
t=$(scenario off on)
check "3 enciende L0 por nombre" "1" "$(n "cset iface=CARD,name='L0 DSP1 Firmware Load' 1" "$t/amixer.log")"
check "3 no toca R0" "0" "$(n "cset iface=CARD,name='R0" "$t/amixer.log")"
rm -rf "$t"

# --- 4: volúmenes del mezclador en la tarjeta resuelta, no en «0» a ciegas ----------------------
t=$(scenario on on)
check "4 sset usa la tarjeta resuelta" "yes" "$(grep -q -E 'amixer -c [0-9]+ sset Master 100%' "$t/amixer.log" && echo yes || echo no)"
rm -rf "$t"

# --- 5: sin PipeWire (sin sesión) → lo dice y no inventa nodos --------------------------------
t=$(scenario on on)
printf '#!/bin/sh\nexit 1\n' > "$t/bin/pw-dump"; chmod +x "$t/bin/pw-dump"
rm -f "$t/wpctl.log"        # solo cuenta lo que haga ESTA segunda pasada
env -u XDG_RUNTIME_DIR HOME="$t/home" T="$t" PATH="$t/bin:/usr/bin:/bin" \
    ZB_AMP_UDEV_RULE="$t/udev2.rules" bash "$SCRIPT" > "$t/out.log" 2>&1
check "5 sin PipeWire: no fija ningún volumen" "0" "$(n 'set-volume' "$t/wpctl.log")"
check "5 sin PipeWire: avisa del nodo no encontrado" "2" "$(grep -c 'nodo de .* no encontrado' "$t/out.log")"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
