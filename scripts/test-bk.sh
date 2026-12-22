#!/bin/bash
# ============================================================================
# test-bk.sh — banco de bk.py, la luz del teclado (ronda 12, B4)
#
# Defectos:
#   - daba por buena la orden por Bluetooth aunque hubiera fallado: miraba el
#     código de salida de bluetoothctl, que sale 0 siempre;
#   - guardaba la dirección Bluetooth del teclado en /tmp, donde cualquiera
#     podría cambiarla.
# Ahora la orden por Bluetooth va por el núcleo (hidraw: es el único camino que
# llega al teclado, porque BlueZ reserva su servicio HID) y se lee de vuelta para
# no dar por puesta una luz que el teclado no aceptó; el camino D-Bus de antes
# queda como último recurso. La caché de la dirección vive en la carpeta del
# usuario, legible solo por él.
# Simulación por PYTHONPATH, PATH y un pequeño arrancador que sustituye ioctl:
# un dbus doble, un usb doble (así el teclado USB real nunca se toca), un
# bluetoothctl doble y un teclado Bluetooth doble (hidraw simulado). Nada llega
# al hardware.
# Uso: ./test-bk.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/bk.py"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/run" "$T/py/usb" "$T/py-nodbus" "$T/dev"
# teclado Bluetooth doble: dos instancias HID (teclas → hidraw0, táctil → hidraw1)
mkdir -p "$T/hid/0005:0B05:1B2D.0001/hidraw" "$T/hid/0005:0B05:1B2D.0002/hidraw"
printf 'hid:b0005g0001v00000B05p00001B2D' > "$T/hid/0005:0B05:1B2D.0001/modalias"
printf 'hid:b0005g0004v00000B05p00001B2D' > "$T/hid/0005:0B05:1B2D.0002/modalias"
: > "$T/hid/0005:0B05:1B2D.0001/hidraw/hidraw0"
: > "$T/hid/0005:0B05:1B2D.0002/hidraw/hidraw1"
# el mismo teclado con el orden cambiado: el táctil primero (pasa entre conexiones)
mkdir -p "$T/hid2/0005:0B05:1B2D.0001/hidraw" "$T/hid2/0005:0B05:1B2D.0002/hidraw"
printf 'hid:b0005g0004v00000B05p00001B2D' > "$T/hid2/0005:0B05:1B2D.0001/modalias"
printf 'hid:b0005g0001v00000B05p00001B2D' > "$T/hid2/0005:0B05:1B2D.0002/modalias"
: > "$T/hid2/0005:0B05:1B2D.0001/hidraw/hidraw1"
: > "$T/hid2/0005:0B05:1B2D.0002/hidraw/hidraw0"

# usb doble: el teclado nunca está por USB → bk.py va por Bluetooth
printf '%s\n' 'class USBError(Exception):' '    pass' '' 'def find(idVendor=None, idProduct=None, **kw):' '    return None' > "$T/py/usb/core.py"
: > "$T/py/usb/__init__.py"

# dbus doble: obedece a ZB_FAKE_DBUS y deja rastro de cada escritura
cat > "$T/py/dbus.py" <<'STUB'
import os


class DBusException(Exception):
    def __init__(self, name="", msg=""):
        super().__init__(f"{name}: {msg}")
        self._n, self._m = name, msg

    def get_dbus_name(self):
        return self._n

    def get_dbus_message(self):
        return self._m


class Array(list):
    def __init__(self, items, signature=None):
        super().__init__(items)


class Dictionary(dict):
    def __init__(self, mapping=None, signature=None):
        super().__init__(mapping or {})


class _Obj:
    def __init__(self, path):
        self.path = path


class _Bus:
    def get_object(self, service, path):
        return _Obj(path)


class _Char:
    def __init__(self, path):
        self.path = path
        self.n = 0

    def WriteValue(self, data, opts):
        self.n += 1
        with open(os.environ["ZB_T"] + "/dbus-calls.txt", "a") as f:
            f.write(f"{self.path} {list(data)} {dict(opts)}\n")
        mode = os.environ.get("ZB_FAKE_DBUS", "ok")
        if mode == "nosuch":
            raise DBusException("org.freedesktop.DBus.Error.UnknownObject",
                                "No such interface 'org.bluez.GattCharacteristic1'")
        if mode == "fail":
            raise DBusException("org.bluez.Error.Failed", "Operation failed")
        if mode == "notauth":
            raise DBusException("org.bluez.Error.NotAuthorized", "Operation Not Authorized")
        if mode == "norequest" and self.n == 1:
            raise DBusException("org.bluez.Error.NotSupported", "Write-Request not supported")


def SystemBus():
    return _Bus()


def Interface(obj, iface):
    return _Char(obj.path)
STUB
# variante «este equipo no tiene python-dbus»
printf 'raise ImportError("simulado: sin python-dbus")\n' > "$T/py-nodbus/dbus.py"

# bluetoothctl doble: devices → el teclado emparejado; info → conectado salvo $T/bt_desconectado
cat > "$T/bin/bluetoothctl" <<'STUB'
#!/bin/bash
echo "bluetoothctl $*" >> "$ZB_T/bt-calls.txt"
case "$1" in
    devices) [ -e "$ZB_T/bt_sin_teclado" ] || echo "Device F6:4A:CA:F5:10:75 ASUS Zenbook Duo Keyboard" ;;
    info)    if [ -e "$ZB_T/bt_desconectado" ]; then echo "Connected: no"; else echo "Connected: yes"; fi ;;
    *)       exit "${ZB_BTCTL_RC:-0}" ;;
esac
exit 0
STUB
chmod +x "$T/bin/bluetoothctl"

# arrancador del camino del núcleo: carga bk.py y sustituye os.open (solo bajo
# $T/dev) y fcntl.ioctl por un teclado doble que obedece a ZB_FAKE_HID y deja
# rastro de cada orden en hid-calls.txt. fcntl es un módulo integrado de Python
# (no se puede sustituir por PYTHONPATH), por eso se parchea desde aquí.
cat > "$T/driver.py" <<'STUB'
import fcntl
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location("bk", os.environ["ZB_BK"])
bk = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bk)

T = os.environ["ZB_T"]
MODO = os.environ.get("ZB_FAKE_HID", "ok")
VIEJO = bytes([0x5A, 0xBA, 0xC5, 0xC1, 0x00] + [0] * 11)   # lo que trae el teclado
nodos = {}                                                  # fd → nodo
real_open = os.open
fd_falso = real_open(os.devnull, os.O_RDWR)


def fake_open(path, flags, *rest, **kw):
    if not path.startswith(os.environ["ZB_DEV_DIR"] + "/"):
        return real_open(path, flags, *rest, **kw)
    if MODO == "noperm" and path.endswith("hidraw0"):
        raise PermissionError(13, "Permission denied", path)
    fd = os.dup(fd_falso)         # un descriptor nuevo por cada apertura, como en la vida real
    nodos[fd] = path
    return fd


almacen = {}                     # nodo → último informe escrito
def fake_ioctl(fd, req, buf, *rest):
    nodo = nodos.get(fd, "?")
    nr, size = req & 0xFF, (req >> 16) & 0x3FFF
    with open(os.path.join(T, "hid-calls.txt"), "a") as f:
        f.write(f"{os.path.basename(nodo)} 0x{req:08x} {bytes(buf).hex()}\n")
    if nr == 0x06:               # escribir el informe (feature)
        if MODO == "rechaza" or nodo.endswith("hidraw1"):
            raise OSError(134, "Not supported")   # el táctil no tiene el informe 0x5A
        almacen[nodo] = bytes(buf)[:size]
        return bytes(buf)
    if nr == 0x07:               # leer el informe (feature)
        dato = bytes(almacen.get(nodo, VIEJO))
        if MODO == "noconfirma":
            dato = VIEJO         # el teclado contesta pero no guardó nada
        b = bytearray(dato[:size])
        b.extend(bytes(size - len(b)))
        return b
    raise OSError(22, "Invalid argument")


os.open = fake_open
fcntl.ioctl = fake_ioctl
sys.argv = ["bk.py"] + sys.argv[1:]
bk.main()
STUB

MAC=F6:4A:CA:F5:10:75
RUTA="/org/bluez/hci0/dev_F6_4A_CA_F5_10_75/service001b/char003b"
nuevo() {
    rm -rf "$T/run"; mkdir -p "$T/run"
    rm -f "$T"/dbus-calls.txt "$T"/bt-calls.txt "$T"/out "$T"/rc "$T"/bt_desconectado "$T"/bt_sin_teclado "$T"/hid-calls.txt
}
# sin HID del núcleo: ZB_BT_HID_PREFIX apunta a una carpeta que no existe (así,
# aunque el banco se pase con el teclado suelto, nunca se toca el hidraw real)
corre() {    # corre <nivel> [VAR=valor…] → salida en $T/out, código en $T/rc
    local nivel="$1"; shift
    env -u XDG_RUNTIME_DIR PATH="$T/bin:/usr/bin:/bin" PYTHONPATH="$T/py" ZB_T="$T" \
        ZB_BT_HID_PREFIX="$T/sin-hid" ZB_DEV_DIR="$T/dev" \
        XDG_RUNTIME_DIR="$T/run" "$@" python3 "$SCRIPT" "$nivel" > "$T/out" 2>&1
    echo $? > "$T/rc"
    [ "${ZB_TEST_DEBUG:-0}" = 1 ] && { echo "--- salida de «bk.py $nivel» (rc $(cat "$T/rc")):"; cat "$T/out"; }
}
# con el teclado Bluetooth también como HID del núcleo (camino de hidraw)
hid() {      # hid <nivel> [VAR=valor…]
    local nivel="$1"; shift
    env -u XDG_RUNTIME_DIR PATH="$T/bin:/usr/bin:/bin" PYTHONPATH="$T/py" ZB_T="$T" ZB_BK="$SCRIPT" \
        ZB_BT_HID_PREFIX="$T/hid/0005:0B05:1B2D." ZB_DEV_DIR="$T/dev" \
        XDG_RUNTIME_DIR="$T/run" "$@" python3 "$T/driver.py" "$nivel" > "$T/out" 2>&1
    echo $? > "$T/rc"
    [ "${ZB_TEST_DEBUG:-0}" = 1 ] && { echo "--- salida de «bk.py $nivel» por hidraw (rc $(cat "$T/rc")):"; cat "$T/out"; }
}
cuenta() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }

# --- 1: por Bluetooth, BlueZ acepta la orden ----------------------------------------------
nuevo; corre 2
check "1 código 0" "0" "$(cat "$T/rc")"
check "1 lo anuncia como puesto" "sí" "$(grep -q 'set to level 2 (Bluetooth)' "$T/out" && echo sí || echo no)"
check "1 escribe en el atributo correcto, con los bytes mágicos y el nivel" "1" \
    "$(grep -c -x "$RUTA \[186, 197, 196, 2\] {'type': 'request'}" "$T/dbus-calls.txt")"

# --- 2: el atributo no existe (teclado sin conexión Bluetooth / servicios renumerados) ----
nuevo; corre 2 ZB_FAKE_DBUS=nosuch
check "2 código 1 (antes: 0, «puesto»)" "1" "$(cat "$T/rc")"
check "2 dice que FALLÓ" "sí" "$(grep -q 'GATT write FAILED' "$T/out" && echo sí || echo no)"
check "2 no dice nunca «set to level»" "no" "$(grep -q 'set to level' "$T/out" && echo yes || echo no)"
check "2 explica la causa probable" "sí" "$(grep -q 'no está conectado por Bluetooth' "$T/out" && echo sí || echo no)"

# --- 3: el atributo no admite escritura con respuesta → reintenta sin respuesta ------------
nuevo; corre 1 ZB_FAKE_DBUS=norequest
check "3 acepta por el segundo camino" "0" "$(cat "$T/rc")"
check "3 probó request y después command" "2" "$(grep -c "'type': '" "$T/dbus-calls.txt")"
check "3 el último intento fue «command»" "command" "$(sed -n "s/.*'type': '\([a-z]*\)'.*/\1/p" "$T/dbus-calls.txt" | tail -1)"

# --- 4: BlueZ rechaza la orden ------------------------------------------------------------
nuevo; corre 3 ZB_FAKE_DBUS=fail
check "4 código 1" "1" "$(cat "$T/rc")"
check "4 muestra el motivo de BlueZ" "sí" "$(grep -q 'org.bluez.Error.Failed: Operation failed' "$T/out" && echo sí || echo no)"

# --- 5: teclado emparejado pero sin conexión Bluetooth ------------------------------------
nuevo; : > "$T/bt_desconectado"; corre 2
check "5 sin teclado: código 1" "1" "$(cat "$T/rc")"
check "5 sin teclado: no escribe nada" "0" "$(cuenta . "$T/dbus-calls.txt")"

# --- 6: teclado ni emparejado -------------------------------------------------------------
nuevo; : > "$T/bt_sin_teclado"; corre 2
check "6 sin emparejar: código 1 y lo dice" "sí" "$(grep -q 'No keyboard connected' "$T/out" && [ "$(cat "$T/rc")" = 1 ] && echo sí || echo no)"

# --- 7: sin python-dbus: camino antiguo, y lo dice (no confirma lo que no sabe) -----------
# (el usb doble sigue delante en PYTHONPATH: el teclado USB real no se toca)
nuevo; env -u XDG_RUNTIME_DIR PATH="$T/bin:/usr/bin:/bin" PYTHONPATH="$T/py-nodbus:$T/py" ZB_T="$T" \
    ZB_BT_HID_PREFIX="$T/sin-hid" ZB_DEV_DIR="$T/dev" \
    XDG_RUNTIME_DIR="$T/run" ZB_BTCTL_RC=0 python3 "$SCRIPT" 2 > "$T/out" 2>&1; echo $? > "$T/rc"
[ "${ZB_TEST_DEBUG:-0}" = 1 ] && cat "$T/out"
check "7 sin python-dbus, bluetoothctl sale 0: código 0" "0" "$(cat "$T/rc")"
check "7 …pero avisa de que NO se puede confirmar" "sí" "$(grep -q 'SENT.*no se puede confirmar' "$T/out" && echo sí || echo no)"
check "7 no dice «set to level»" "no" "$(grep -q 'set to level' "$T/out" && echo yes || echo no)"
nuevo; env -u XDG_RUNTIME_DIR PATH="$T/bin:/usr/bin:/bin" PYTHONPATH="$T/py-nodbus:$T/py" ZB_T="$T" \
    ZB_BT_HID_PREFIX="$T/sin-hid" ZB_DEV_DIR="$T/dev" \
    XDG_RUNTIME_DIR="$T/run" ZB_BTCTL_RC=1 python3 "$SCRIPT" 2 > "$T/out" 2>&1; echo $? > "$T/rc"
check "7 sin python-dbus, bluetoothctl falla: código 1" "1" "$(cat "$T/rc")"

# --- 8: la caché de la dirección Bluetooth ------------------------------------------------
nuevo; corre 2
check "8 se guarda en la carpeta del usuario" "sí" "$([ -f "$T/run/zenbook-bt-mac" ] && echo sí || echo no)"
check "8 legible solo por el dueño (600)" "600" "$(stat -c '%a' "$T/run/zenbook-bt-mac")"
n=$(cuenta '^bluetoothctl devices' "$T/bt-calls.txt")
corre 2
check "8 en la segunda vez ya no consulta bluetoothctl devices" "$n" "$(cuenta '^bluetoothctl devices' "$T/bt-calls.txt")"
chmod 644 "$T/run/zenbook-bt-mac"
corre 2
check "8 una caché que otros pueden leer no se acepta: vuelve a consultar" "$((n + 1))" "$(cuenta '^bluetoothctl devices' "$T/bt-calls.txt")"
check "8 …y queda otra vez en 600" "600" "$(stat -c '%a' "$T/run/zenbook-bt-mac")"

# --- 9: nivel imposible ------------------------------------------------------------------
nuevo; corre 7
check "9 nivel 7: código 1, sin tocar nada" "0" "$(cuenta . "$T/dbus-calls.txt")"
check "9 nivel 7: lo explica" "sí" "$(grep -q 'Invalid level' "$T/out" && [ "$(cat "$T/rc")" = 1 ] && echo sí || echo no)"

# --- 10: teclado suelto: la orden va por el núcleo y el teclado la acepta ------------------
# (regresión del 21-dic: por D-Bus BlueZ contestaba «NotAuthorized» y la luz no
# se encendía nunca; el tamaño va dentro del número de la orden)
nuevo; hid 2
check "10 por el núcleo: código 0" "0" "$(cat "$T/rc")"
check "10 lo anuncia como puesto, con el nodo" "sí" "$(grep -q 'set to level 2 (Bluetooth, hidraw0)' "$T/out" && echo sí || echo no)"
check "10 una sola orden de escritura, a la instancia de teclas" "hidraw0" "$(awk '$2 == "0xc0104806" {print $1}' "$T/hid-calls.txt" | tr '\n' ' ' | sed 's/ $//')"
check "10 la orden lleva el tamaño dentro (16 bytes → 0xc0104806)" "1" "$(grep -c ' 0xc0104806 5abac5c4020000000000000000000000$' "$T/hid-calls.txt")"
check "10 y se lee de vuelta para confirmar (0xc0104807)" "1" "$(grep -c ' 0xc0104807 ' "$T/hid-calls.txt")"
check "10 no toca la instancia del táctil" "0" "$(cuenta '^hidraw1 ' "$T/hid-calls.txt")"
check "10 no pasa por D-Bus" "0" "$(cuenta . "$T/dbus-calls.txt")"

# --- 11: el teclado «acepta» pero no guarda el nivel → no se da por bueno -------------------
nuevo; hid 1 ZB_FAKE_HID=noconfirma ZB_FAKE_DBUS=fail
check "11 sin confirmación: código 1" "1" "$(cat "$T/rc")"
check "11 no dice «set to level»" "no" "$(grep -q 'set to level' "$T/out" && echo yes || echo no)"
check "11 explica que el teclado no devolvió el nivel" "sí" "$(grep -q 'no devolvió el nivel pedido' "$T/out" && echo sí || echo no)"

# --- 12: la instancia de teclas no acepta → se dice, y se intenta el último recurso --------
# (al táctil no se le envía: no tiene el informe y solo añadiría un error al diario)
nuevo; hid 1 ZB_FAKE_HID=rechaza ZB_FAKE_DBUS=fail
check "12 teclas rechaza: código 1" "1" "$(cat "$T/rc")"
check "12 explica el fallo del núcleo" "sí" "$(grep -q 'Bluetooth hidraw no usable' "$T/out" && echo sí || echo no)"
check "12 probó solo la instancia de teclas" "1" "$(grep -c ' 0xc0104806 ' "$T/hid-calls.txt")"
check "12 y después el camino D-Bus" "sí" "$(grep -q 'GATT write FAILED: org.bluez.Error.Failed' "$T/out" && echo sí || echo no)"

# --- 13: el teclado suelto sin la regla de permisos (lo que vio el dueño el 21-dic) --------
nuevo; hid 1 ZB_FAKE_HID=noperm ZB_FAKE_DBUS=notauth
check "13 sin permiso: código 1" "1" "$(cat "$T/rc")"
check "13 dice que falta la regla udev o el grupo" "sí" "$(grep -q 'falta la regla udev' "$T/out" && echo sí || echo no)"
check "13 explica el «NotAuthorized» de BlueZ" "sí" "$(grep -q 'NotAuthorized' "$T/out" && grep -q 'BlueZ reserva el servicio de teclado' "$T/out" && echo sí || echo no)"
check "13 no dice «set to level»" "no" "$(grep -q 'set to level' "$T/out" && echo yes || echo no)"

# --- 14: el táctil aparece ANTES que las teclas (el orden cambia entre conexiones) ---------
# Se elige la instancia por su grupo (g0001), no por la que venga primera: si no,
# cada orden probaba primero el táctil y BlueZ apuntaba un error por intento.
nuevo; hid 3 ZB_BT_HID_PREFIX="$T/hid2/0005:0B05:1B2D."
check "14 con el táctil primero: código 0" "0" "$(cat "$T/rc")"
check "14 usó la de teclas" "sí" "$(grep -q 'set to level 3 (Bluetooth, hidraw0)' "$T/out" && echo sí || echo no)"
check "14 y al táctil no se le envió nada" "0" "$(cuenta '^hidraw1 ' "$T/hid-calls.txt")"
check "14 una orden, con el tamaño dentro" "1" "$(grep -c '^hidraw0 0xc0104806 5abac5c4030000000000000000000000$' "$T/hid-calls.txt")"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
