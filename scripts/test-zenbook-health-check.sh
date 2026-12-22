#!/bin/bash
# ============================================================================
# test-zenbook-health-check.sh — banco del revisador de salud (ronda 12, N15)
#
# zenbook-health-check.sh es la última puerta de deploy.sh e install.sh y no
# tenía banco. Simula el equipo entero: sysfs en una carpeta temporal (ZB_SYSFS)
# y systemctl, loginctl, lsusb, gsettings, pw-dump, gdbus, journalctl, pgrep y
# apt por PATH. El revisador solo lee: el caso A10 comprueba que no escribió
# nada en el sysfs simulado, y ninguno necesita sudo.
#
# Casos: todo sano · teclado por USB/Bluetooth/ninguno · zona térmica
# renombrada · tarjeta DRM con otro número · impulso del micrófono aplicado /
# sin aplicar / a medias / sin PipeWire · pantalla de login antes que el dueño ·
# apt no responde · vigía de audio caído · límite de carga de la config · amps
# atascados.
# Uso: ./test-zenbook-health-check.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

HC="$(pwd)/zenbook-health-check.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}
ME=$(id -un); MYUID=$(id -u)

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/conf" "$T/svc" "$T/userrun/$MYUID"
echo "battery_limit=80" > "$T/conf/zenbook-duo.conf"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/userrun/$MYUID/bus"

# --- comandos simulados -----------------------------------------------------------------
cat > "$T/bin/systemctl" <<EOF
#!/bin/bash
# \$T/svc/<unidad> = "activo habilitado"; si no existe, la unidad está sana
u=\$2; [ -e "$T/svc/\$u" ] || echo "active enabled" > "$T/svc/\$u"
case "\$1" in is-active) cut -d' ' -f1 "$T/svc/\$u" ;; is-enabled) cut -d' ' -f2 "$T/svc/\$u" ;; esac
EOF
cat > "$T/bin/loginctl" <<EOF
#!/bin/bash
if [ "\$1" = list-sessions ]; then cat "$T/sessions" 2>/dev/null; exit 0; fi
if [ "\$1" = show-session ]; then
    id=\$2
    case "\$*" in *" -p Type "*) cat "$T/type.\$id" 2>/dev/null ;; *" -p Name "*) cat "$T/name.\$id" 2>/dev/null ;; esac
fi
exit 0
EOF
printf '#!/bin/sh\n[ -e %s/usbkb ] && echo "Bus 001 Device 004: ID 0b05:1b2c ASUSTek Computer Corp. Keyboard"\nexit 0\n' "$T" > "$T/bin/lsusb"
printf '#!/bin/bash\necho "gsettings $*" >> %s/cmds.log\ncat %s/nl\n' "$T" "$T" > "$T/bin/gsettings"
# pw-dump: la forma REAL del equipo (ronda 12, A3). El volumen de un nodo va en
# info.params.Props; en info.props no está (sale None). Con «legado» se genera la
# forma vieja (en info.props), que también se acepta.
printf '#!/bin/bash\necho "pw-dump XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR" >> %s/cmds.log\n[ -e %s/nopw ] && exit 1\ncat %s/pwdump.json\n' "$T" "$T" "$T" > "$T/bin/pw-dump"
pwdump() {   # pwdump <canales del micrófono digital (JSON)> [legado]
    local params enprops
    if [ "${2:-}" = legado ]; then
        params=""; enprops=", \"channelVolumes\": $1"
    else
        params=", \"params\": {\"Props\": [{\"volume\": 1.0, \"mute\": false, \"channelVolumes\": $1, \"softVolumes\": [5.0, 5.0]}]}"
        enprops=""
    fi
    cat > "$T/pwdump.json" <<JSON
[{"id":58,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Sink","node.nick":"Speaker"}}},
 {"id":61,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Source","node.nick":"Headset Headphone Microphone"},"params":{"Props":[{"channelVolumes":[1.0, 1.0]}]}}},
 {"id":59,"type":"PipeWire:Interface:Node","info":{"props":{"media.class":"Audio/Source","node.nick":"Meteor Lake Digital Microphone"$enprops}$params}}]
JSON
}
# gdbus como el de verdad: sin la dirección del bus de sesión (ni XDG_RUNTIME_DIR)
# no puede conectar a Mutter y falla
printf '#!/bin/bash\necho "gdbus $*" >> %s/cmds.log\n[ -e %s/nomutter ] && exit 1\n[ -n "${DBUS_SESSION_BUS_ADDRESS:-}${XDG_RUNTIME_DIR:-}" ] || { echo "Error connecting: Cannot autolaunch D-Bus without X11 $DISPLAY" >&2; exit 1; }\nexit 0\n' "$T" "$T" > "$T/bin/gdbus"
printf '#!/bin/bash\n[ -e %s/pup ] && echo "kernel: snd_hda_codec_cs35l41 CS35L41_PUP_DONE_MASK: -110"\necho "kernel: línea sin errores"\n' "$T" > "$T/bin/journalctl"
printf '#!/bin/bash\n[ -e %s/sinpipewire ] && exit 1\nexit 0\n' "$T" > "$T/bin/pgrep"
cat > "$T/bin/apt" <<EOF
#!/bin/bash
[ -e "$T/aptfalla" ] && exit 100
n=\$(cat "$T/aptpend" 2>/dev/null || echo 0)
i=0; while [ "\$i" -lt "\$n" ]; do echo "paquete\$i/resolute amd64 upgradable"; i=\$((i + 1)); done
exit 0
EOF
# sudo simulado: solo «-u <usuario> <comando…>». Como el sudo de verdad, arranca
# el comando con un ENTORNO LIMPIO (sin DBUS_SESSION_BUS_ADDRESS ni
# XDG_RUNTIME_DIR): es justo lo que hacía fallar la comprobación de Mutter. Sin
# privilegios: solo cambia el entorno y ejecuta el comando.
printf '#!/bin/bash\necho "sudo $*" >> %s/sudo.log\n[ "$1" = -u ] || exit 98\nshift; shift\nexec env -i PATH="$PATH" HOME="$HOME" USER="$USER" LOGNAME="$USER" SHELL="$SHELL" TERM="$TERM" "$@"\n' "$T" > "$T/bin/sudo"
# id simulado: «id -u <usuario>» devuelve $T/id.de.<usuario> si existe, para
# fingir que el dueño tiene otro uid y que el revisador debe pasar por sudo.
# Todo lo demás, el id de verdad.
cat > "$T/bin/id" <<EOF
#!/bin/bash
if [ "\$#" -eq 2 ] && [ "\$1" = -u ] && [ -e "$T/id.de.\$2" ]; then cat "$T/id.de.\$2"; exit 0; fi
exec /usr/bin/id "\$@"
EOF
printf '#!/bin/sh\nexit 1\n' > "$T/bin/logname"
chmod +x "$T/bin/"*

# --- equipo simulado --------------------------------------------------------------------
S="$T/sys"
f() { mkdir -p "$S/$(dirname "$1")"; printf '%s' "$2" > "$S/$1"; }
sys_sano() {   # sysfs de un equipo sano. A propósito: tarjeta «card0» (no card1),
               # perfil en el índice 1 y zona x86_pkg_temp en la 5: el revisador
               # viejo suponía card1 y platform-profile-0
    rm -rf "$S"; : > "$S/../marker"
    f bus/iio/devices/iio:device0/in_illuminance_raw 50405
    f class/drm/card0-eDP-1/status connected
    f class/drm/card0-eDP-2/status connected
    f bus/usb/devices/1-3/idVendor 8087; f bus/usb/devices/1-3/idProduct 0033; f bus/usb/devices/1-3/power/autosuspend -1
    f bus/usb/devices/1-4/idVendor 0b05; f bus/usb/devices/1-4/idProduct 1b2c; f bus/usb/devices/1-4/power/autosuspend -1
    f class/hwmon/hwmon2/name asus; f class/hwmon/hwmon2/fan1_input 2500
    f class/power_supply/BAT0/charge_control_end_threshold 80; f class/power_supply/BAT0/capacity 79
    f class/input/input5/name "ELAN9008:00 04F3:425B"
    f class/input/input6/name "ELAN9009:00 04F3:425A"
    mkdir -p "$S/module/snd_hda_intel" "$S/module/iwlwifi" "$S/bus/hid/devices"
    f class/thermal/thermal_zone0/type acpitz; f class/thermal/thermal_zone0/temp 40000
    f class/thermal/thermal_zone5/type x86_pkg_temp; f class/thermal/thermal_zone5/temp 45300
    f devices/platform/asus-nb-wmi/platform-profile/platform-profile-1/profile balanced
}
reset() {       # escenario sano: equipo, servicios, sesión del que lo lanza, PipeWire con impulso
    sys_sano
    rm -rf "$T/svc"; mkdir -p "$T/svc"
    rm -f "$T"/{cmds,sudo}.log "$T"/{nopw,nomutter,pup,sinpipewire,aptfalla,usbkb,aptpend}
    rm -rf "$T/id.de.$ME" "$T/userrun/4242"
    echo "battery_limit=80" > "$T/conf/zenbook-duo.conf"
    # el bus de sesión del usuario simulado (un caso lo quita: se vuelve a crear)
    [ -S "$T/userrun/$MYUID/bus" ] || \
        python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/userrun/$MYUID/bus"
    echo true > "$T/nl"
    printf '3 %s %s seat0\n' "$MYUID" "$ME" > "$T/sessions"
    echo wayland > "$T/type.3"; echo "$ME" > "$T/name.3"
    pwdump '[10.0, 10.0]'
}
run() {         # ejecuta el revisador (admite VAR=valor extra); salida en $T/out, código en $T/rc
    env -u SUDO_USER -u XDG_SESSION_TYPE -u DBUS_SESSION_BUS_ADDRESS \
        PATH="$T/bin:/usr/bin:/bin" USER="$ME" \
        ZB_SYSFS="$S" ZB_HID_DEVICES_DIR="$S/bus/hid/devices" ZB_CONF_DIR="$T/conf" \
        ZB_USER_RUN_DIR="$T/userrun" "$@" \
        bash "$HC" > "$T/out" 2>&1
    echo $? > "$T/rc"
}
tiene() { if grep -q -- "$1" "$T/out" 2>/dev/null; then echo yes; else echo no; fi; }
cuenta() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }   # archivo ausente = 0

# --- A: todo sano → pasa, sin avisos, leyendo las rutas «raras» ---------------------------
reset; : > "$T/usbkb"; touch "$T/marker"; run
check "A1 equipo sano: código 0" "0" "$(cat "$T/rc")"
check "A1 equipo sano: ALL CHECKS PASSED" "yes" "$(tiene 'ALL CHECKS PASSED')"
check "A1 sin líneas de problema" "0" "$(grep -c -E '❌|⚠️' "$T/out")"
check "A1 dueño y sesión detectados" "yes" "$(grep -q "Usuario gráfico: $ME  Sesión: wayland" "$T/out" && echo yes || echo no)"
check "A5 impulso del micrófono: dice el valor real" "yes" "$(tiene '✅ Mic boost applied (channelVolumes=\[10.0, 10.0\])')"
check "A6 vigía de audio en la lista de servicios" "yes" "$(tiene '✅ zenbook-audio-guard (active + enabled)')"
check "A7 pantalla en card0 (el viejo suponía card1)" "yes" "$(tiene '✅ eDP-1: connected')"
check "A8 perfil leído del índice 1" "yes" "$(tiene '📊 Profile: balanced')"
check "A9 temperatura de x86_pkg_temp" "yes" "$(tiene '✅ CPU temp: 45°C')"
check "A10 no escribió nada en el sysfs simulado" "0" "$(find "$S" -newer "$T/marker" | wc -l)"
check "A10 y no pidió sudo" "0" "$(cuenta . "$T/sudo.log")"

# --- B: teclado por Bluetooth o desprendido ---------------------------------------------
reset; : > "$T/usbkb"
check "B teclado por USB" "yes" "$(run; tiene '✅ USB keyboard attached')"
reset; f bus/hid/devices/0005:00000B05:00001B2D.0001/uevent $'DRIVER=hid-generic\nHID_ID=0005:00000B05:00001B2D\nHID_NAME=ASUS Keyboard'
run
check "B teclado por Bluetooth: cuenta como conectado" "yes" "$(tiene '✅ Bluetooth keyboard attached')"
check "B teclado por Bluetooth: sin aviso" "yes" "$(tiene 'ALL CHECKS PASSED')"
reset; run
check "B sin teclado: aviso (no error) y código 0" "0yes" "$(cat "$T/rc")$(tiene 'PASSED with 1 warning(s)')"

# --- C: la zona térmica cambió de nombre ---------------------------------------------------
reset; f class/thermal/thermal_zone5/type TCPU; f class/thermal/thermal_zone5/temp 60000; run
check "C sin x86_pkg_temp: usa TCPU" "yes" "$(tiene '✅ CPU temp: 60°C')"
reset; rm "$S/class/thermal/thermal_zone5/temp"; run
check "C sin zona del CPU: error" "1" "$(cat "$T/rc")"
check "C sin zona del CPU: lo dice" "yes" "$(tiene '❌ Cannot read CPU temp')"

# --- D: la tarjeta DRM -----------------------------------------------------------------------
reset; rm "$S/class/drm/card0-eDP-2/status"; run
check "D sin pantalla de abajo: aviso" "yes" "$(tiene '⚠️  eDP-2 not found')"
reset; mv "$S/class/drm/card0-eDP-1" "$S/class/drm/card2-eDP-1"; run
check "D tarjeta renumerada a card2: la encuentra" "yes" "$(tiene '✅ eDP-1: connected')"

# --- E: impulso del micrófono ------------------------------------------------------------------
reset; : > "$T/usbkb"; pwdump '[1.0, 1.0]'; run
check "E sin impulso: aviso con el valor real" "yes" "$(tiene '⚠️  Mic boost NOT applied this session (channelVolumes=\[1.0, 1.0\])')"
check "E sin impulso: código 0 y 1 aviso" "0yes" "$(cat "$T/rc")$(tiene 'PASSED with 1 warning(s)')"
reset; pwdump '[10.0, 1.0]'; run
check "E a medias: no vale" "yes" "$(tiene 'Mic boost NOT applied')"
reset; pwdump '[10.0, 10.0]' legado; run
check "E forma vieja (info.props): también vale" "yes" "$(tiene '✅ Mic boost applied (channelVolumes=\[10.0, 10.0\])')"
reset; : > "$T/nopw"; run
check "E sin PipeWire: aviso, no «aplicado»" "yes" "$(tiene '⚠️  Cannot read mic boost')"
reset; rm -f "$T/userrun/$MYUID/bus"; run
check "E sin bus de sesión: aviso" "yes" "$(tiene 'No graphical session bus, cannot check mic boost')"

# --- F: quién es «el dueño» (la pantalla de login también es sesión Wayland) -----------------
reset; : > "$T/usbkb"
printf '7 129 gdm seat0\n3 %s %s seat0\n' "$MYUID" "$ME" > "$T/sessions"
echo wayland > "$T/type.7"; echo gdm > "$T/name.7"
run
check "F saludo de login primero: manda el que lo lanza" "yes" "$(grep -q "Usuario gráfico: $ME  Sesión: wayland" "$T/out" && echo yes || echo no)"
check "F y mira el PipeWire del dueño" "yes" "$(grep -q "^pw-dump XDG_RUNTIME_DIR=$T/userrun/$MYUID$" "$T/cmds.log" && echo yes || echo no)"
reset; : > "$T/usbkb"
printf '7 129 gdm seat0\n3 %s %s seat0\n' "$MYUID" "$ME" > "$T/sessions"
echo wayland > "$T/type.7"; echo gdm > "$T/name.7"; echo wayland > "$T/type.3"; echo "$ME" > "$T/name.3"
run USER=root
check "F lanzado por root (unidad de sistema): elige al usuario normal" "yes" "$(grep -q "Usuario gráfico: $ME  Sesión: wayland" "$T/out" && echo yes || echo no)"
reset; : > "$T/usbkb"
printf '7 129 gdm seat0\n' > "$T/sessions"; echo wayland > "$T/type.7"; echo gdm > "$T/name.7"
run USER=root
check "F solo hay pantalla de login: no hay dueño" "yes" "$(tiene 'Usuario gráfico: (no detectado)')"
check "F solo hay pantalla de login: no consulta ajustes de nadie" "0" "$(cuenta -E 'gsettings|pw-dump' "$T/cmds.log")"
check "F solo hay pantalla de login: 2 avisos y código 0" "0yes" "$(cat "$T/rc")$(tiene 'PASSED with 2 warning(s)')"
reset; run USER=root SUDO_USER="$ME"
check "F con sudo: manda SUDO_USER" "yes" "$(grep -q "Usuario gráfico: $ME  Sesión: wayland" "$T/out" && echo yes || echo no)"

# --- G: apt -----------------------------------------------------------------------------------
reset; : > "$T/aptfalla"; run
check "G apt no responde: lo dice" "yes" "$(tiene 'No se pudo consultar apt (código 100)')"
check "G apt no responde: no dice «todo al día»" "no" "$(tiene 'System up to date')"
reset; echo 3 > "$T/aptpend"; run
check "G 3 paquetes pendientes: cuenta 3" "yes" "$(tiene '⚠️  3 paquete(s) pendientes')"

# --- H: servicios y límite de carga -----------------------------------------------------------
reset; echo "failed enabled" > "$T/svc/zenbook-audio-guard.service"; run
check "H vigía de audio caído: error y código 1" "1yes" "$(cat "$T/rc")$(tiene '❌ zenbook-audio-guard (failed)')"
reset; echo "active disabled" > "$T/svc/mic-boost.service"; run
check "H unidad activa pero deshabilitada: aviso" "yes" "$(tiene '⚠️  mic-boost active but not enabled')"
reset; echo "battery_limit=60" > "$T/conf/zenbook-duo.conf"; run
check "H límite 60 en la config y 80 en el equipo: aviso con el 60" "yes" "$(tiene 'Charge limit: 80% (expected 60)')"
reset; echo "battery_limit=60" > "$T/conf/zenbook-duo.conf"
f class/power_supply/BAT0/charge_control_end_threshold 60; run
check "H dueño que elige 60: sin aviso" "yes" "$(tiene '✅ Charge limit: 60%')"

# --- I: amplificadores y módulos ---------------------------------------------------------------
reset; : > "$T/pup"; run
check "I amps atascados en el diario: error" "1yes" "$(cat "$T/rc")$(tiene 'CS35L41 amps in broken state (1 PUP_DONE error(s))')"
reset; rm -rf "$S/module/iwlwifi"; run
check "I WiFi sin cargar: aviso y nota de reinicio" "yes" "$(tiene 'ℹ️  Algunos módulos requieren REINICIO')"
reset; : > "$T/sinpipewire"; run
check "I sin PipeWire: aviso" "yes" "$(tiene 'PipeWire not running')"

# --- J: lanzado por root (deploy.sh): salta al dueño con sudo y entorno limpio ----------------
# Regresión del 21-dic: sudo arranca el comando sin la dirección del bus de sesión y
# el revisador avisaba «Mutter display config not reachable» en cada despliegue.
# (falso: medido en el equipo, «Cannot autolaunch D-Bus without X11 $DISPLAY»).
reset; : > "$T/usbkb"
echo 4242 > "$T/id.de.$ME"; mkdir -p "$T/userrun/4242"
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$T/userrun/4242/bus"
run
check "J por sudo: Mutter alcanzable (sin aviso falso)" "yes" "$(tiene '✅ Mutter display config reachable')"
check "J por sudo: todo en verde" "yes" "$(tiene 'ALL CHECKS PASSED')"
check "J por sudo: pasó por sudo para llegar al dueño" "yes" "$(grep -q "^sudo -u $ME " "$T/sudo.log" && echo yes || echo no)"
check "J por sudo: con el bus de sesión pasado a mano" "yes" "$(grep -q "DBUS_SESSION_BUS_ADDRESS=unix:path=$T/userrun/4242/bus" "$T/sudo.log" && echo yes || echo no)"
check "J por sudo: el impulso del micrófono se leyó igual" "yes" "$(tiene '✅ Mic boost applied (channelVolumes=\[10.0, 10.0\])')"
check "J por sudo: y la luz nocturna también" "yes" "$(tiene '✅ Night light enabled')"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
