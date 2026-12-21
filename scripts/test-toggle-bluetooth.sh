#!/bin/bash
# ============================================================================
# test-toggle-bluetooth.sh — banco de toggle-bluetooth.sh (sin root, sin tocar BT)
#
# Ronda 11: una F10 fantasma llega 2-3 s tras despertar también por el atajo de
# GNOME (custom2), que el mapper no filtra. El script ya no conmuta si el sistema
# despertó hace menos de BT_RESUME_GRACE segundos. Además imprime "estado=..." y
# solo notifica si hay bus de sesión.
#
# Stubs por PATH: systemctl (hora del último despertar), rfkill, logger,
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

scenario() {  # $1=s hace que despertó | $2=blocked(yes/no) | 3+=vars env → imprime salida
    local T; T="$(mktemp -d)"
    mkdir -p "$T/bin"
    cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
# systemd imprime "Mon 2026-12-21 14:13:01 -05" (en inglés); se fabrica una fecha
# real menos N s. LC_ALL=C: el día de la semana debe salir en inglés.
case "\$*" in *"suspend.target"*)
    [ "$1" = never ] && { echo "n/a"; exit 0; }
    tz=\$(date +%z); LC_ALL=C date -d "-$1 seconds" "+%a %Y-%m-%d %H:%M:%S \${tz%??}"
    ;;
    *"hibernate.target"*|*"hybrid-sleep.target"*) echo "n/a" ;;
esac
EOF
    cat > "$T/bin/rfkill" <<EOF
#!/bin/bash
echo "rfkill \$*" >> "$T/rfkill.log"
[ "\$1" = list ] && [ "\$2" = bluetooth ] && [ "$2" = yes ] && printf '1: hci0: Bluetooth\n\tSoft blocked: yes\n'
exit 0
EOF
    printf '#!/bin/sh\necho "$*" >> %s/logger.log\n' "$T" > "$T/bin/logger"
    printf '#!/bin/sh\necho "notify: $*" >> %s/notify.log\n' "$T" > "$T/bin/notify-send"
    chmod +x "$T/bin/"*
    shift 2
    env -u DBUS_SESSION_BUS_ADDRESS PATH="$T/bin:$PATH" "$@" bash "$SCRIPT" > "$T/out.log" 2>&1
    echo "$T"
}
last() { tail -1 "$1/out.log"; }

# --- 1: despertó hace 3 s (el fantasma de hoy) → NO conmuta --------------------
t=$(scenario 3 no)
check "1 F10 a los 3s del despertar: no toca rfkill" "0" "$([ -e "$t/rfkill.log" ] && wc -l < "$t/rfkill.log" || echo 0)"
check "1 F10 a los 3s del despertar: estado=ignorada" "estado=ignorada" "$(last "$t")"
check "1 deja rastro del motivo" "yes" "$(grep -q 'despertó hace' "$t/logger.log" && echo yes || echo no)"
rm -rf "$t"

# --- 2: despertó hace 3 s pero estaba BLOQUEADO → tampoco lo enciende ----------
t=$(scenario 3 yes)
check "2 bloqueado + F10 a los 3s: no toca rfkill" "0" "$([ -e "$t/rfkill.log" ] && wc -l < "$t/rfkill.log" || echo 0)"
rm -rf "$t"

# --- 3: despertó hace 500 s → conmuta normalmente -------------------------------
t=$(scenario 500 no)
check "3 pasado el plazo: bloquea (apaga)" "rfkill block bluetooth" "$(tail -1 "$t/rfkill.log")"
check "3 pasado el plazo: estado=off" "estado=off" "$(last "$t")"
check "3 sin bus de sesión no notifica" "no" "$([ -e "$t/notify.log" ] && echo yes || echo no)"
rm -rf "$t"
t=$(scenario 500 yes)
check "3 estaba bloqueado: desbloquea (enciende)" "rfkill unblock bluetooth" "$(tail -1 "$t/rfkill.log")"
check "3 estaba bloqueado: estado=on" "estado=on" "$(last "$t")"
rm -rf "$t"

# --- 4: nunca ha dormido en este arranque → conmuta ----------------------------
t=$(scenario never no)
check "4 sin suspensiones: conmuta" "estado=off" "$(last "$t")"
rm -rf "$t"

# --- 5: con bus de sesión (atajo de GNOME) sí notifica ---------------------------
t=$(scenario 500 no DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus)
check "5 con bus de sesión notifica" "yes" "$(grep -q 'Bluetooth Desactivado' "$t/notify.log" && echo yes || echo no)"
rm -rf "$t"

# --- 6: el plazo es configurable --------------------------------------------------
t=$(scenario 600 no BT_RESUME_GRACE=1000)
check "6 BT_RESUME_GRACE configurable: ignora a los 600s con plazo 1000" "estado=ignorada" "$(last "$t")"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
