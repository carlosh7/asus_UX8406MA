#!/bin/bash
# ============================================================================
# test-kb-backlight-bt.sh — la luz del teclado por Bluetooth y sin sensor de luz
# (ronda 12, B5 + M8)
#
# Defectos:
#   - la luz del teclado y el gancho de despertar solo reconocían el teclado por
#     USB. Desprendido del cuerpo (va por Bluetooth) el gestor le apagaba la luz
#     en cada ciclo, y al despertar no se la encendía;
#   - el sensor de luz se buscaba una sola vez, al arrancar, y sin él no se
#     decía nada;
#   - el gancho de despertar anotaba «nivel N» aunque la orden hubiera fallado,
#     y no creaba la carpeta del estado.
# Stubs por PATH: lsusb, dbus-send y un bk.py doble. Nada toca el teclado real.
# Uso: ./test-kb-backlight-bt.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

GESTOR="$(pwd)/kb-backlight-unified.sh"
GANCHO="$(pwd)/suspend-backlight.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
PID=0
export T
parar() { [ "$PID" -gt 0 ] && kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=0; }   # nunca «kill 0»: mataría al grupo entero
trap 'parar; rm -rf "$T"' EXIT

mkdir -p "$T/bin" "$T/iio" "$T/hid"
# lsusb: el teclado está por USB solo si existe $T/usb
printf '#!/bin/sh\n[ -e "$T/usb" ] && echo "Bus 003 Device 002: ID 0b05:1b2c ASUSTek Computer, Inc. ASUS Zenbook Duo Keyboard"\nexit 0\n' > "$T/bin/lsusb"
# dbus-send: siempre activo (100 ms de inactividad)
printf '#!/bin/sh\necho "   uint64 100"\nexit 0\n' > "$T/bin/dbus-send"
# bk.py doble: deja rastro del nivel; falla si existe $T/bk.falla
printf 'import sys, os\nopen(os.environ["T"] + "/bk-calls.txt", "a").write(sys.argv[1] + "\\n")\nsys.exit(1 if os.path.exists(os.environ["T"] + "/bk.falla") else 0)\n' > "$T/bk.py"
chmod +x "$T/bin/"* "$T/bk.py"

BT="0005:00000B05:00001B2D.0001"
teclado_bt() { mkdir -p "$T/hid/$BT"; printf 'DRIVER=hid-generic\nHID_ID=0005:00000B05:00001B2D\nHID_NAME=ASUS Zenbook Duo Keyboard\n' > "$T/hid/$BT/uevent"; }
otro_asus_bt() { mkdir -p "$T/hid/0005:00000B05:0000ABCD.0001"; printf 'DRIVER=hid-generic\nHID_ID=0005:00000B05:0000ABCD\nHID_NAME=Otra cosa ASUS\n' > "$T/hid/0005:00000B05:0000ABCD.0001/uevent"; }
sensor() { mkdir -p "$T/iio/iio:device3"; echo als > "$T/iio/iio:device3/name"; echo "$1" > "$T/iio/iio:device3/in_illuminance_raw"; }
nuevo() {
    parar
    rm -rf "$T/iio" "$T/hid" "$T/usb" "$T"/{state,ts,log,out,bk-calls.txt,bk.falla,estados,manual}
    mkdir -p "$T/iio" "$T/hid"
}
comun() {     # variables de entorno comunes al gestor y al gancho
    env -u DBUS_SESSION_BUS_ADDRESS PATH="$T/bin:/usr/bin:/bin" T="$T" \
        ZB_SKIP_CONF=1 ZB_BK_SCRIPT="$T/bk.py" ZB_HID_DEVICES_DIR="$T/hid" ZB_IIO_DIR="$T/iio" \
        ZB_LOG_FILE="$T/log" ZB_MANUAL_LOCK="$T/manual" "$@"
}
# La marca de ciclo manual (la deja la tecla F4) va también a la carpeta temporal:
# si el dueño pulsa F4 en el equipo de verdad, su marca real pone el gestor en
# «ajuste manual» 5 min y este banco fallaba sin que nada hubiera cambiado.
gestor() {    # pone en marcha el gestor con la luz del teclado.
              # `env` va directo y con «&» detrás: así $! es el proceso del propio
              # gestor y parar() lo alcanza (envuelto en una función, $! sería el
              # subshell y el gestor quedaría huérfano).
    env -u DBUS_SESSION_BUS_ADDRESS PATH="$T/bin:/usr/bin:/bin" T="$T" \
        ZB_SKIP_CONF=1 ZB_BK_SCRIPT="$T/bk.py" ZB_HID_DEVICES_DIR="$T/hid" ZB_IIO_DIR="$T/iio" \
        ZB_LOG_FILE="$T/log" ZB_STATE_FILE="$T/state" ZB_TIMESTAMP_FILE="$T/ts" \
        ZB_MANUAL_LOCK="$T/manual" \
        ZB_ACTIVE=0.1 ZB_IDLE_POLL=0.1 INACTIVITY_TIMEOUT=30000 bash "$GESTOR" > "$T/out" 2>&1 &
    PID=$!
}
gancho() {    # gancho <pre|post> [VAR=valor…] → código de salida
    local modo="$1"; shift
    comun ZB_STATE_FILE="${ESTADO:-$T/state}" ZB_RESUME_WAIT=0 ZB_RESUME_RETRY_SLEEP=0.2 "$@" bash "$GANCHO" "$modo" > "$T/out" 2>&1
    echo $?
}
llamadas() { tr '\n' ' ' < "$T/bk-calls.txt" 2>/dev/null | sed 's/ $//'; }
cuenta() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }
espera() {    # espera <patrón> <archivo> [segundos] → sí/no
    local i
    for i in $(seq 1 $((${3:-5} * 20))); do
        [ -e "$2" ] && grep -q -- "$1" "$2" && { echo sí; return; }
        sleep 0.05
    done
    echo no
}

# --- A: el gestor de la luz (kb-backlight-unified.sh) ---------------------------------------
# A1: teclado SOLO por Bluetooth, oscuridad → la luz se enciende (antes: apagada en cada ciclo)
nuevo; teclado_bt; sensor 1000
gestor
check "A1 teclado por Bluetooth: enciende la luz en oscuridad" "sí" "$(espera 'Backlight: 2 -> 1' "$T/log")"
check "A1 nunca lo trata como «sin teclado»" "0" "$(cuenta -- '-> 0$' "$T/log")"
parar

# A2: sin teclado alguno → luz a 0
nuevo; sensor 1000
gestor
check "A2 sin teclado (ni USB ni BT): apaga" "sí" "$(espera 'Backlight: 2 -> 0' "$T/log")"
parar

# A3: otro aparato ASUS por Bluetooth no es el teclado
nuevo; otro_asus_bt; sensor 1000
gestor
check "A3 otro ASUS por BT no cuenta como teclado" "sí" "$(espera 'Backlight: 2 -> 0' "$T/log")"
parar

# A4: el sensor de luz aparece tarde
nuevo; teclado_bt
gestor
check "A4 arranca sin sensor (rótulo)" "sí" "$(espera 'ALS: (no encontrado aún)' "$T/log")"
check "A4 avisa del sensor ausente" "sí" "$(espera 'AVISO: sensor de luz (als) no encontrado' "$T/log")"
check "A4 sin sensor: luz encendida (como en oscuridad)" "sí" "$(espera 'Backlight: 2 -> 1' "$T/log")"
sleep 0.5
check "A4 el aviso no se repite cada ciclo" "1" "$(cuenta 'sensor de luz (als) no encontrado' "$T/log")"
sensor 9000
check "A4 al aparecer el sensor con luz, la apaga" "sí" "$(espera 'Backlight: 1 -> 0' "$T/log")"
parar

# --- B: el gancho de suspender/despertar (suspend-backlight.sh) ------------------------------
# B1: despertar con el teclado por Bluetooth, oscuridad → nivel 3
nuevo; teclado_bt; sensor 1000
gancho post > /dev/null
check "B1 despertar con teclado BT: enciende" "3" "$(llamadas)"
check "B1 estado" "3" "$(cat "$T/state" 2>/dev/null)"
check "B1 diario" "sí" "$(grep -q 'Resume: backlight set to 3' "$T/log" && echo sí || echo no)"

# B2: despertar sin teclado → no toca la luz y lo dice
nuevo; sensor 1000
gancho post ZB_RESUME_RETRY_MAX=2 > /dev/null
check "B2 sin teclado: no llama a bk.py" "" "$(llamadas)"
check "B2 sin teclado: lo deja dicho" "sí" "$(grep -q 'teclado no detectado (ni USB ni Bluetooth)' "$T/log" && echo sí || echo no)"

# B3: el teclado Bluetooth vuelve unos segundos después de despertar → se le espera
nuevo; sensor 1000
( sleep 0.6; teclado_bt ) &
gancho post ZB_RESUME_RETRY_MAX=20 > /dev/null
wait
check "B3 teclado BT tardío: se enciende igual" "3" "$(llamadas)"
check "B3 y anota que esperó" "sí" "$(grep -q 'teclado de vuelta tras [1-9]' "$T/log" && echo sí || echo no)"

# B4: la orden falla → error honesto, sin estado falso
nuevo; teclado_bt; sensor 1000; : > "$T/bk.falla"
ESTADO="$T/estados/state" gancho post > /dev/null
check "B4 orden fallida: no anota estado" "no" "$([ -e "$T/estados/state" ] && echo sí || echo no)"
check "B4 orden fallida: error en el diario" "sí" "$(grep -q 'ERROR: Resume: no se pudo encender' "$T/log" && echo sí || echo no)"

# B5: al suspender → luz a 0; y la carpeta del estado se crea si falta
nuevo; teclado_bt
ESTADO="$T/estados/state" gancho pre > /dev/null
check "B5 al suspender apaga" "0" "$(llamadas)"
check "B5 estado 0 en carpeta recién creada" "0" "$(cat "$T/estados/state" 2>/dev/null)"

# B6: el teclado por USB sigue valiendo, como siempre
nuevo; : > "$T/usb"; sensor 1000
gancho post > /dev/null
check "B6 teclado por USB: enciende" "3" "$(llamadas)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
