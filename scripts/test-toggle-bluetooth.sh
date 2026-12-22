#!/bin/bash
# ============================================================================
# test-toggle-bluetooth.sh — banco de toggle-bluetooth.sh (sin root, sin tocar BT)
#
# Ronda 11: una F10 fantasma llega 2-3 s tras despertar también por el atajo de
# GNOME (custom2), que el mapper no filtra. El script ya no conmuta si el sistema
# despertó hace menos de BT_RESUME_GRACE segundos. Además imprime "estado=..." y
# solo notifica si hay bus de sesión.
#
# Ronda 12 (M4): el script comprueba el estado REAL tras conmutar y devuelve
# "estado=error" si no cambió; si rfkill directo falla, reintenta con
# `sudo -n /usr/sbin/rfkill` (regla NOPASSWD del instalador).
#
# Stubs por PATH: systemctl (hora del último despertar), rfkill CON ESTADO
# (block/unblock cambian lo que luego devuelve list), sudo, sleep, logger,
# notify-send. La fecha se calcula con el `date` real: nada duerme.
# Uso: ./test-toggle-bluetooth.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/toggle-bluetooth.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

# scenario <s desde el despertar|never> <estado inicial: yes=no bloqueado> <modo> [VAR=valor…]
#   modo ok        → block/unblock cambian el estado
#        stubborn  → block/unblock "funcionan" (código 0) pero el estado NO cambia
#        deny      → rfkill directo sale 1 y no cambia nada; el sudo -n sí cambia
#        noread    → `rfkill list` no se puede leer (sale 1)
#        nopower   → rfkill funciona pero `bluetoothctl power on` no enciende el adaptador
scenario() {
    local s=$1 blocked=$2 mode=$3
    shift 3
    local T; T="$(mktemp -d)"
    mkdir -p "$T/bin"
    echo "$blocked" > "$T/state"
    # Como en el equipo real: bloqueado → apagado; desbloqueado y encendido de fábrica
    [ "$blocked" = yes ] && echo no > "$T/powered" || echo yes > "$T/powered"
    cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
# systemd imprime "Mon 2026-12-21 14:13:01 -05" (en inglés); se fabrica una fecha
# real menos N s. LC_ALL=C: el día de la semana debe salir en inglés.
case "\$*" in *"suspend.target"*)
    [ "$s" = never ] && { echo "n/a"; exit 0; }
    tz=\$(date +%z); LC_ALL=C date -d "-$s seconds" "+%a %Y-%m-%d %H:%M:%S \${tz%??}"
    ;;
    *"hibernate.target"*|*"hybrid-sleep.target"*) echo "n/a" ;;
esac
EOF
    # rfkill con estado. VIA=vale cuando la llamada entra por el sudo -n.
    # Un block apaga el adaptador (como en el equipo real); un unblock NO lo enciende.
    cat > "$T/bin/rfkill" <<EOF
#!/bin/bash
echo "rfkill \$*" >> "$T/rfkill.log"
st="$T/state"
case "\$1" in
    list)
        [ "$mode" = noread ] && exit 1
        [ "\$(cat "\$st")" = yes ] && printf '1: asus-bluetooth: Bluetooth\n\tSoft blocked: yes\n\tHard blocked: no\n3: hci0: Bluetooth\n\tSoft blocked: yes\n'
        exit 0 ;;
    block|unblock)
        if [ "$mode" = stubborn ]; then exit 0; fi
        if [ "$mode" = deny ] && [ "\${VIA:-}" != sudo ]; then exit 1; fi
        [ "\$1" = block ] && { echo yes > "\$st"; echo no > "$T/powered"; } || echo no > "\$st"
        exit 0 ;;
esac
exit 1
EOF
    # bluetoothctl con estado. En modo nopower `power on` no hace efecto.
    cat > "$T/bin/bluetoothctl" <<EOF
#!/bin/bash
echo "bluetoothctl \$*" >> "$T/bt.log"
if [ "\$1" = show ]; then
    echo "Controller AA:BB:CC:DD:EE:FF (public)"
    printf '\tPowered: %s\n' "\$(cat "$T/powered")"
fi
if [ "\$1" = power ] && [ "\$2" = on ] && [ "$mode" != nopower ]; then echo yes > "$T/powered"; fi
exit 0
EOF
    # El sudo simulado SOLO emula la entrada NOPASSWD del instalador y ejecuta el
    # rfkill SIMULADO por su ruta completa: nunca puede reachar al binario real.
    printf '#!/bin/bash\necho "sudo $*" >> %s/rfkill.log\n[ "$1" = -n ] && shift\n[ "$1" = /usr/sbin/rfkill ] || exit 1\nshift\nVIA=sudo exec %s/bin/rfkill "$@"\n' "$T" "$T" > "$T/bin/sudo"
    printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
    printf '#!/bin/sh\necho "$*" >> %s/logger.log\n' "$T" > "$T/bin/logger"
    printf '#!/bin/sh\necho "notify: $*" >> %s/notify.log\n' "$T" > "$T/bin/notify-send"
    chmod +x "$T/bin/"*
    env -u DBUS_SESSION_BUS_ADDRESS PATH="$T/bin:/usr/bin:/bin" "$@" bash "$SCRIPT" > "$T/out.log" 2>&1
    echo "$?" > "$T/rc"
    echo "$T"
}
last() { tail -1 "$1/out.log"; }
rfk() { grep -c "^rfkill " "$1/rfkill.log" 2>/dev/null || echo 0; }

# --- 1: despertó hace 3 s (el fantasma de hoy) → NO conmuta --------------------
t=$(scenario 3 no ok)
check "1 F10 a los 3s del despertar: no toca rfkill" "0" "$(rfk "$t")"
check "1 F10 a los 3s del despertar: estado=ignorada" "estado=ignorada" "$(last "$t")"
check "1 deja rastro del motivo" "yes" "$(grep -q 'despertó hace' "$t/logger.log" && echo yes || echo no)"
rm -rf "$t"

# --- 2: despertó hace 3 s pero estaba BLOQUEADO → tampoco lo enciende ----------
t=$(scenario 3 yes ok)
check "2 bloqueado + F10 a los 3s: no toca rfkill" "0" "$(rfk "$t")"
rm -rf "$t"

# --- 3: despertó hace 500 s → conmuta normalmente -------------------------------
t=$(scenario 500 no ok)
check "3 pasado el plazo: bloquea (apaga)" "rfkill block bluetooth" "$(grep -E '^rfkill (block|unblock)' "$t/rfkill.log" | tail -1)"
check "3 pasado el plazo: estado=off" "estado=off" "$(last "$t")"
check "3 pasado el plazo: código 0" "0" "$(cat "$t/rc")"
check "3 sin bus de sesión no notifica" "no" "$([ -e "$t/notify.log" ] && echo yes || echo no)"
rm -rf "$t"
t=$(scenario 500 yes ok)
check "3 estaba bloqueado: desbloquea (enciende)" "rfkill unblock bluetooth" "$(grep -E '^rfkill (block|unblock)' "$t/rfkill.log" | tail -1)"
check "3 estaba bloqueado: estado=on" "estado=on" "$(last "$t")"
check "3 estaba bloqueado: enciende el adaptador" "yes" "$(grep -q '^bluetoothctl power on' "$t/bt.log" && echo yes || echo no)"
rm -rf "$t"

# --- 4: nunca ha dormido en este arranque → conmuta ----------------------------
t=$(scenario never no ok)
check "4 sin suspensiones: conmuta" "estado=off" "$(last "$t")"
rm -rf "$t"

# --- 5: con bus de sesión (atajo de GNOME) sí notifica ---------------------------
t=$(scenario 500 no ok DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus)
check "5 con bus de sesión notifica" "yes" "$(grep -q 'Bluetooth Desactivado' "$t/notify.log" && echo yes || echo no)"
rm -rf "$t"

# --- 6: el plazo es configurable --------------------------------------------------
t=$(scenario 600 no ok BT_RESUME_GRACE=1000)
check "6 BT_RESUME_GRACE configurable: ignora a los 600s con plazo 1000" "estado=ignorada" "$(last "$t")"
rm -rf "$t"

# --- 7 (ronda 12): rfkill "acepta" pero el estado no cambia → no se anuncia ----------------
t=$(scenario 500 no stubborn)
check "7 estado sin cambiar: estado=error" "estado=error" "$(last "$t")"
check "7 estado sin cambiar: código 1" "1" "$(cat "$t/rc")"
check "7 estado sin cambiar: deja rastro" "yes" "$(grep -q 'no surtió efecto' "$t/logger.log" && echo yes || echo no)"
check "7 estado sin cambiar: no notifica" "no" "$([ -e "$t/notify.log" ] && echo yes || echo no)"
rm -rf "$t"

# --- 8 (ronda 12): rfkill directo denegado → reintenta con la regla sin contraseña ----------
t=$(scenario 500 no deny)
check "8 directo denegado: reintenta con sudo -n" "sudo -n /usr/sbin/rfkill block bluetooth" "$(grep '^sudo ' "$t/rfkill.log" | tail -1)"
check "8 directo denegado: estado=off" "estado=off" "$(last "$t")"
check "8 directo denegado: código 0" "0" "$(cat "$t/rc")"
rm -rf "$t"

# --- 9 (ronda 12): no se puede leer rfkill → error claro, sin intentar cambiar ---------------
t=$(scenario 500 no noread)
check "9 rfkill ilegible: estado=error" "estado=error" "$(last "$t")"
check "9 rfkill ilegible: código 1" "1" "$(cat "$t/rc")"
check "9 rfkill ilegible: no intenta block/unblock" "0" "$(grep -c -E '^rfkill (block|unblock)' "$t/rfkill.log")"
rm -rf "$t"

# --- 10 (ronda 12): rfkill desbloquea pero el adaptador no enciende → no se anuncia "on" ------
t=$(scenario 500 yes nopower)
check "10 adaptador no enciende: estado=error" "estado=error" "$(last "$t")"
check "10 adaptador no enciende: código 1" "1" "$(cat "$t/rc")"
check "10 adaptador no enciende: deja rastro" "yes" "$(grep -q 'sigue apagado' "$t/logger.log" && echo yes || echo no)"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
