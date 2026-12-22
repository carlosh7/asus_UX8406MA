#!/bin/bash
# ============================================================================
# test-zenbook-doctor.sh — banco del doctor (ronda 12)
#
# El doctor es el reparador automático (cada 15 min). Antes no tenía banco.
# Aquí se simulan systemctl (con estado), loginctl (sesiones), sudo, dconf,
# gsettings, notify-send y las herramientas de /usr/local/bin. Rutas reales
# sobre /etc, /run y /sys sustituidas por temporales. Nada toca el sistema.
#
# Casos: salud total · unidad deshabilitada → se re-activa · unidad en
# doctor-ignore → no se toca · solo hay pantalla de login → no se aplica nada
# de usuario · sesión sin impulso de micrófono → se aplica · "user-settings"
# ignorado → no re-aplica táctil/atajos · sudoers desactualizado → se regenera
# · amps ATASCADO → queda registrado.
# Uso: ./test-zenbook-doctor.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

DOCTOR="$(pwd)/zenbook-doctor.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}
ME=$(id -un); MYUID=$(id -u)

BASE="$(mktemp -d)"
trap 'rm -rf "$BASE"' EXIT
# --- escenario base: todo sano ---------------------------------------------------
mkdir -p "$BASE/bin" "$BASE/conf" "$BASE/run" "$BASE/power/BAT0" "$BASE/iio/iio:device3" \
         "$BASE/units" "$BASE/dead" "$BASE/sysunits" "$BASE/userrun/$MYUID"
echo 0 > "$BASE/conf/fnlock-mode"
printf 'battery_limit=80\n' > "$BASE/conf/zenbook-duo.conf"
echo 80 > "$BASE/power/BAT0/charge_control_end_threshold"
: > "$BASE/iio/iio:device3/in_illuminance_raw"
echo "OK" > "$BASE/run/amp-last"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$BASE/userrun/$MYUID/bus"
: > "$BASE/userrun/$MYUID/zenbook-mic-boost.applied"

# systemctl con estado. $BASE/units/<unidad> = enabled|disabled; $BASE/dead/<unidad> = caída
cat > "$BASE/bin/systemctl" <<EOF
#!/bin/bash
echo "\$*" >> "$BASE/systemctl.log"
case "\$1" in
    is-enabled)
        u=\$2; [ -f "$BASE/units/\$u" ] || echo enabled > "$BASE/units/\$u"
        cat "$BASE/units/\$u"; [ "\$(cat "$BASE/units/\$u")" = enabled ] ;;
    is-active)  [ -e "$BASE/dead/\$2" ] && { echo inactive; exit 3; }; echo active ;;
    enable)     shift; [ "\$1" = --now ] && shift; echo enabled > "$BASE/units/\$1" ;;
    restart)    [ -e "$BASE/restart_falla/\$2" ] && exit 1      # unidad que no arranca
                rm -f "$BASE/dead/\$2" ;;
esac
EOF
# loginctl: sesiones desde $BASE/sessions ("id uid usuario asiento"); tipo en $BASE/type.<id>
cat > "$BASE/bin/loginctl" <<EOF
#!/bin/bash
if [ "\$1" = list-sessions ]; then cat "$BASE/sessions" 2>/dev/null; exit 0; fi
if [ "\$1" = show-session ]; then
    id=\$2
    case "\$*" in *" -p Type "*) cat "$BASE/type.\$id" 2>/dev/null ;; *" -p Name "*) cat "$BASE/name.\$id" 2>/dev/null ;; esac
fi
exit 0
EOF
# sudo: quita "-u usuario" y ejecuta el resto tal cual (sin cambiar de usuario)
printf '#!/bin/bash\necho "sudo $*" >> %s/sudo.log\n[ "$1" = -u ] && shift 2\nexec "$@"\n' "$BASE" > "$BASE/bin/sudo"
# dconf / gsettings / notify-send
printf '#!/bin/bash\necho "dconf $*" >> %s/user.log\n[ -e %s/sin_mapeo ] && exit 0\necho "[\\"eDP-1\\"]"\n' "$BASE" "$BASE" > "$BASE/bin/dconf"
printf '#!/bin/bash\necho "gsettings $*" >> %s/user.log\n[ -e %s/sin_atajos ] && exit 0\necho "[\x27/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/\x27]"\n' "$BASE" "$BASE" > "$BASE/bin/gsettings"
printf '#!/bin/sh\necho "notify $*" >> %s/user.log\n' "$BASE" > "$BASE/bin/notify-send"
# herramientas del proyecto (las que el doctor invoca de /usr/local/bin)
printf '#!/bin/bash\necho "mic-boost $XDG_RUNTIME_DIR $MIC_WAIT" >> %s/mic.log\n: > %s/userrun/%s/zenbook-mic-boost.applied\n' "$BASE" "$BASE" "$MYUID" > "$BASE/bin/mic-boost.sh"
printf '#!/bin/bash\necho "sudoers $*" >> %s/sudoers.log\nif [ "$1" = --check ]; then [ -e %s/sudoers_viejo ] && exit 1; exit 0; fi\nrm -f %s/sudoers_viejo\n' "$BASE" "$BASE" "$BASE" > "$BASE/bin/zenbook-sudoers.sh"
printf '#!/bin/bash\necho touch-remap >> %s/user.log\n' "$BASE" > "$BASE/bin/touch-remap.sh"
printf '#!/bin/bash\necho setup-hotkeys >> %s/user.log\n' "$BASE" > "$BASE/bin/setup-hotkeys.sh"
chmod +x "$BASE/bin/"*

cnt() {          # cnt <patrón> <archivo> → coincidencias (archivo ausente = 0)
    if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi
}
run_doctor() {   # ejecuta el doctor sobre el escenario actual; deja el log en $BASE/doctor.log
    : > "$BASE/doctor.log"
    env -u ZB_CONF_DIR PATH="$BASE/bin:/usr/bin:/bin" \
        ZB_CONF_DIR="$BASE/conf" ZB_DOCTOR_LOG="$BASE/doctor.log" ZB_RUN_DIR="$BASE/run" \
        ZB_POWER_DIR="$BASE/power" ZB_IIO_DIR="$BASE/iio" ZB_BIN="$BASE/bin" \
        ZB_SYSUNIT_DIR="$BASE/sysunits" ZB_USER_RUN_DIR="$BASE/userrun" \
        bash "$DOCTOR" > "$BASE/out" 2>&1
}
reset() {        # vuelve al escenario sano
    rm -rf "$BASE/units" "$BASE/dead" "$BASE/restart_falla" "$BASE/sessions" "$BASE"/type.* "$BASE"/name.* \
           "$BASE/sin_mapeo" "$BASE/sin_atajos" "$BASE/sudoers_viejo" "$BASE"/{systemctl,sudo,user,mic,sudoers}.log
    mkdir -p "$BASE/units" "$BASE/dead"
    echo OK > "$BASE/run/amp-last"
    : > "$BASE/userrun/$MYUID/zenbook-mic-boost.applied"
    printf '7 %s gdm  seat0\n1 %s %s seat0\n' "$MYUID" "$MYUID" "$ME" > "$BASE/sessions"
    echo wayland > "$BASE/type.7"; echo gdm > "$BASE/name.7"
    echo wayland > "$BASE/type.1"; echo "$ME" > "$BASE/name.1"
}
session() {      # session usuario|saludo|ninguna
    case "$1" in
        usuario) printf '1 %s %s seat0\n' "$MYUID" "$ME" > "$BASE/sessions"; echo wayland > "$BASE/type.1"; echo "$ME" > "$BASE/name.1" ;;
        saludo)  printf '7 129 gdm seat0\n' > "$BASE/sessions"; echo wayland > "$BASE/type.7"; echo gdm > "$BASE/name.7" ;;
        ninguna) : > "$BASE/sessions" ;;
    esac
}

# --- A: todo sano → "todo OK", sin reparaciones ni avisos --------------------------------
reset; run_doctor; rc=$?
check "A el doctor termina bien" "0" "$rc"
check "A todo OK" "yes" "$(grep -q 'RESUMEN: todo OK' "$BASE/doctor.log" && echo yes || echo no)"
check "A sin reparaciones ni errores" "0" "$(grep -c -E 'REPARA:|ERROR:|AVISO:' "$BASE/doctor.log")"
check "A no re-aplica táctil ni atajos" "no" "$(grep -q -E 'touch-remap|setup-hotkeys' "$BASE/user.log" && echo yes || echo no)"
check "A no re-aplica el micrófono" "no" "$([ -e "$BASE/mic.log" ] && echo yes || echo no)"

# --- B: una unidad deshabilitada → se re-activa --------------------------------------------
reset; echo disabled > "$BASE/units/zenbook-nightlight.service"; run_doctor
check "B re-activa la unidad caída" "yes" "$(grep -q 'enable --now zenbook-nightlight.service' "$BASE/systemctl.log" && echo yes || echo no)"
check "B queda registrado" "yes" "$(grep -q 'REPARA: zenbook-nightlight deshabilitado' "$BASE/doctor.log" && echo yes || echo no)"

# --- C: la misma unidad, pero el dueño la dejó así a propósito → no se toca ---------------------
reset; echo disabled > "$BASE/units/zenbook-nightlight.service"; echo "zenbook-nightlight   # lo apagué a propósito" > "$BASE/conf/doctor-ignore"; run_doctor
check "C doctor-ignore: no la toca" "no" "$(grep -q 'zenbook-nightlight' "$BASE/systemctl.log" && echo yes || echo no)"
check "C doctor-ignore: no es un error" "yes" "$(grep -q 'RESUMEN: todo OK' "$BASE/doctor.log" && echo yes || echo no)"
rm -f "$BASE/conf/doctor-ignore"

# --- D: solo hay pantalla de login → nada de usuario ----------------------------------------
reset; session saludo; rm -f "$BASE/userrun/$MYUID/zenbook-mic-boost.applied"; : > "$BASE/sin_mapeo"; run_doctor
check "D saludo de login: no consulta ajustes de usuario" "0" "$(cnt -E 'dconf|gsettings' "$BASE/user.log")"
check "D saludo de login: no aplica el micrófono" "no" "$([ -e "$BASE/mic.log" ] && echo yes || echo no)"

# --- E: sesión de usuario sin impulso de micrófono → se aplica una vez -------------------------
reset; rm -f "$BASE/userrun/$MYUID/zenbook-mic-boost.applied"; run_doctor
check "E aplica el impulso del micrófono" "yes" "$(grep -q "^mic-boost $BASE/userrun/$MYUID 3$" "$BASE/mic.log" && echo yes || echo no)"
check "E queda registrado" "yes" "$(grep -q 'REPARA: impulso del micrófono' "$BASE/doctor.log" && echo yes || echo no)"
run_doctor
check "E no repite si ya está aplicado" "1" "$(grep -c '^mic-boost' "$BASE/mic.log")"

# --- F: el dueño borra sus atajos a propósito ("user-settings") → no se re-aplican ------------
reset; : > "$BASE/sin_atajos"; : > "$BASE/sin_mapeo"; run_doctor
check "F sin opt-out: re-aplica atajos y táctil" "yes" "$(grep -q -E 'setup-hotkeys' "$BASE/user.log" && grep -q 'touch-remap' "$BASE/user.log" && echo yes || echo no)"
reset; : > "$BASE/sin_atajos"; : > "$BASE/sin_mapeo"; echo "user-settings" > "$BASE/conf/doctor-ignore"; run_doctor
check "F con user-settings: no toca sus ajustes" "no" "$(grep -q -E 'setup-hotkeys|touch-remap|dconf|gsettings' "$BASE/user.log" && echo yes || echo no)"

# --- G: la regla de sudo de brillo quedó vieja → se regenera ---------------------------------
reset; : > "$BASE/sudoers_viejo"; run_doctor
check "G detecta y regenera la regla" "yes" "$(grep -q -- '--check' "$BASE/sudoers.log" && grep -q '^sudoers $' "$BASE/sudoers.log" && echo yes || echo no)"
check "G queda registrado" "yes" "$(grep -q 'REPARA: sudoers de brillo desactualizado' "$BASE/doctor.log" && echo yes || echo no)"
check "G regla al día después" "no" "$([ -e "$BASE/sudoers_viejo" ] && echo yes || echo no)"

# --- H: amps ATASCADOS → registrado como error, sin tocarlos ---------------------------------
reset; echo "ATASCADO (prueba)" > "$BASE/run/amp-last"; run_doctor
check "H amps atascados: error registrado" "yes" "$(grep -q 'ERROR: amps CS35L41 ATASCADOS' "$BASE/doctor.log" && echo yes || echo no)"

# --- I: unidad fallida → reinicio -----------------------------------------------------------------
reset; : > "$BASE/dead/zenbook-thermal.service"; run_doctor
check "I reinicia la unidad caída" "yes" "$(grep -q 'restart zenbook-thermal.service' "$BASE/systemctl.log" && echo yes || echo no)"

# --- J: el propio timer del doctor deshabilitado → lo rehabilita -----------------------------
reset; echo disabled > "$BASE/units/zenbook-doctor.timer"; run_doctor
check "J re-habilita su timer" "yes" "$(grep -q 'enable --now zenbook-doctor.timer' "$BASE/systemctl.log" && echo yes || echo no)"

# --- K: una unidad caída que NO arranca → error en el diario Y en el resumen ---------------
# (regresión del 21-dic en vivo: «ERROR: mic-boost no pudo reiniciarse» y dos líneas
# después «RESUMEN: todo OK»)
reset; : > "$BASE/dead/mic-boost.service"
mkdir -p "$BASE/restart_falla"; : > "$BASE/restart_falla/mic-boost.service"
run_doctor; rc=$?
check "K unidad que no arranca: registra el error" "yes" "$(grep -q 'ERROR: mic-boost no pudo reiniciarse' "$BASE/doctor.log" && echo yes || echo no)"
check "K el resumen ya no dice «todo OK»" "no" "$(grep -q 'RESUMEN: todo OK' "$BASE/doctor.log" && echo yes || echo no)"
check "K el resumen cuenta el error" "yes" "$(grep -q 'RESUMEN: 1 error(es) sin resolver' "$BASE/doctor.log" && echo yes || echo no)"
check "K y avisa en pantalla" "yes" "$(grep -q 'notify.*1 error(es) sin resolver' "$BASE/user.log" && echo yes || echo no)"
check "K el doctor mismo termina sin caerse" "0" "$rc"
# …y si además hubo reparaciones, el resumen menciona ambas cosas
reset; : > "$BASE/dead/mic-boost.service"; : > "$BASE/dead/zenbook-thermal.service"
mkdir -p "$BASE/restart_falla"; : > "$BASE/restart_falla/mic-boost.service"; run_doctor
check "K error + reparación: resumen con las dos cosas" "yes" "$(grep -q 'RESUMEN: 1 error(es) sin resolver · 1 reparación(es) aplicada(s)' "$BASE/doctor.log" && echo yes || echo no)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
