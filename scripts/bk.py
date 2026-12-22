#!/usr/bin/env python3
"""
Zenbook Duo Keyboard Backlight Control
Soporta el teclado por USB y por Bluetooth

La orden de la luz es siempre el mismo informe HID: id 0x5A y 15 bytes de datos
(BA C5 C4 + nivel). Por USB va por el cable. Por Bluetooth ese informe vive
dentro del servicio HID del teclado, que BlueZ reserva para su perfil de
teclado y exporta de solo lectura: escribirlo por D-Bus da
«org.bluez.Error.NotAuthorized» sin que la orden salga del equipo. El camino
que llega es escribirlo en el hidraw del teclado: el núcleo se lo entrega a
BlueZ y BlueZ al teclado (ronda 12, N20; visto con btmon: el teclado contesta
«Write Response» y la luz se enciende).
"""

import sys
import subprocess
import os
import stat
import fcntl
import glob

# USB HID constants
USB_VENDOR_ID = 0x0b05
USB_PRODUCT_ID = 0x1b2c
USB_REPORT_ID = 0x5A
USB_WVALUE = 0x035A
USB_WINDEX = 4
USB_WLENGTH = 16

# Bluetooth constants
# ronda 12 (B4): /tmp es escribible por todos; la caché de la MAC va al
# XDG_RUNTIME_DIR del usuario y, si no está definido, a /tmp con el uid en el
# nombre.
if "XDG_RUNTIME_DIR" in os.environ:
    BT_MAC_FILE = os.path.join(os.environ["XDG_RUNTIME_DIR"], "zenbook-bt-mac")
else:
    # Respaldo para quien no tenga carpeta de sesión (root en un servicio del
    # sistema): nombre propio por usuario y, abajo, escritura con 0600,
    # comprobación de dueño y O_NOFOLLOW. Nadie más puede leerla ni colarnos
    # un enlace con este nombre.
    BT_MAC_FILE = "/tmp/zenbook-bt-mac." + str(os.getuid())  # nosec B108
# Camino antiguo por D-Bus (ronda 12, B4). Con la configuración por defecto de
# BlueZ no puede funcionar (servicio reservado: solo lectura) y los números de
# service/char dependen del orden de descubrimiento. Se conserva como último
# recurso para un BlueZ con «ExportClaimedServices=read-write».
BT_GATT_SERVICE = "service001b"
BT_GATT_CHAR = "char003b"
BT_ADAPTER = os.environ.get("ZB_BT_ADAPTER", "hci0")
BT_MAGIC = bytes([0xBA, 0xC5, 0xC4])
# Teclado por Bluetooth como dispositivo HID del núcleo: dos instancias (la de
# teclas, grupo g0001, y la del táctil). Solo el hidraw de la de teclas acepta el
# informe 0x5A. Las dos rutas siguientes se sustituyen solo en el banco (test-bk.sh).
BT_HID_PREFIX = os.environ.get("ZB_BT_HID_PREFIX", "/sys/bus/hid/devices/0005:0B05:1B2D.")
DEV_DIR = os.environ.get("ZB_DEV_DIR", "/dev")
BT_HID_KEYBOARD_GROUP = "g0001"   # la instancia de teclas (g0004 es el táctil)


def _cached_mac_usable(path):
    """ronda 12 (B4): aceptar la caché solo si es archivo regular, del usuario
    actual y sin permisos de grupo/otros (evita plantar una MAC en /tmp)."""
    try:
        st = os.stat(path)
    except OSError:
        return False
    if not stat.S_ISREG(st.st_mode):
        return False
    if st.st_uid != os.getuid():
        return False
    if st.st_mode & 0o077:
        return False
    return True

def is_usb_connected():
    """Check if keyboard is connected via USB"""
    try:
        import usb.core
        dev = usb.core.find(idVendor=USB_VENDOR_ID, idProduct=USB_PRODUCT_ID)
        return dev is not None
    except Exception:
        return False

def get_bt_mac():
    """Get Bluetooth MAC address of the keyboard"""
    # Check cached MAC (ronda 12: solo si el archivo es seguro)
    if _cached_mac_usable(BT_MAC_FILE):
        try:
            with open(BT_MAC_FILE, 'r') as f:
                mac = f.read().strip()
                if mac:
                    return mac
        except OSError:
            pass

    # Find keyboard via bluetoothctl
    try:
        result = subprocess.run(['bluetoothctl', 'devices'],
                                capture_output=True, text=True)
        for line in result.stdout.split('\n'):
            if 'ASUS Zenbook Duo Keyboard' in line:
                mac = line.split(' ')[1]
                # Cache the MAC. Con permisos 0600: la caché solo se acepta si
                # es del dueño y no la pueden leer otros (ver _cached_mac_usable),
                # así que hay que escribirla así desde el principio. O_NOFOLLOW:
                # en /tmp nadie puede colarnos un enlace simbólico con este nombre
                # para que escribamos donde no toca; fchmod arregla una caché
                # vieja que existiera con permisos abiertos.
                try:
                    fd = os.open(BT_MAC_FILE,
                                 os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0),
                                 0o600)
                    with os.fdopen(fd, 'w') as f:
                        os.fchmod(f.fileno(), 0o600)
                        f.write(mac)
                except OSError as e:
                    print(f"No se pudo guardar la caché de la MAC ({e}); sigo sin ella")
                return mac
    except Exception:
        pass

    return None

def is_bt_connected():
    """Check if keyboard is connected via Bluetooth"""
    mac = get_bt_mac()
    if not mac:
        return False

    try:
        result = subprocess.run(['bluetoothctl', 'info', mac],
                                capture_output=True, text=True)
        return 'Connected: yes' in result.stdout
    except Exception:
        return False

def set_backlight_usb(level):
    """Set keyboard backlight via USB HID"""
    try:
        import usb.core
        import usb.util

        dev = usb.core.find(idVendor=USB_VENDOR_ID, idProduct=USB_PRODUCT_ID)
        if dev is None:
            print("USB device not found")
            return False

        if dev.is_kernel_driver_active(USB_WINDEX):
            try:
                dev.detach_kernel_driver(USB_WINDEX)
            except usb.core.USBError as e:
                print(f"Could not detach kernel driver: {e}")
                return False

        data = [0] * USB_WLENGTH
        data[0] = USB_REPORT_ID
        data[1] = 0xBA
        data[2] = 0xC5
        data[3] = 0xC4
        data[4] = level

        bmRequestType = 0x21
        bRequest = 0x09
        wValue = USB_WVALUE
        wIndex = USB_WINDEX

        ret = dev.ctrl_transfer(bmRequestType, bRequest, wValue, wIndex,
                                data, timeout=1000)
        if ret != USB_WLENGTH:
            print(f"Warning: Only {ret} bytes sent out of {USB_WLENGTH}.")

        usb.util.release_interface(dev, USB_WINDEX)
        try:
            dev.attach_kernel_driver(USB_WINDEX)
        except Exception:
            pass

        print(f"Keyboard backlight set to level {level} (USB)")
        return True
    except Exception as e:
        print(f"USB error: {e}")
        return False

def bt_attribute_path(mac):
    """Ruta D-Bus (BlueZ) del atributo GATT de la luz del teclado"""
    return f"/org/bluez/{BT_ADAPTER}/dev_{mac.replace(':', '_')}/{BT_GATT_SERVICE}/{BT_GATT_CHAR}"


def gatt_write_dbus(attr, data):
    """Escribe en un atributo GATT llamando a BlueZ por D-Bus.
    Devuelve (True, "") si BlueZ aceptó la escritura; si no, (False, motivo).
    A diferencia de la salida de bluetoothctl, el resultado es real: BlueZ
    responde con un error o no responde nada.

    Prueba primero con respuesta («request», lo mismo que «gatt.write» de
    bluetoothctl) y, si el atributo no lo admite, sin respuesta («command»)."""
    import dbus
    bus = dbus.SystemBus()
    ch = dbus.Interface(bus.get_object("org.bluez", attr),
                        "org.bluez.GattCharacteristic1")
    ultimo = ""
    for tipo in ("request", "command"):
        opciones = dbus.Dictionary({}, signature="sv")
        opciones["type"] = tipo
        try:
            ch.WriteValue(dbus.Array(data, signature="y"), opciones)
            return True, ""
        except dbus.DBusException as e:
            ultimo = f"{e.get_dbus_name()}: {e.get_dbus_message()}"
            if tipo == "request" and "NotSupported" in e.get_dbus_name():
                continue
            return False, ultimo
    return False, ultimo


def gatt_write_bluetoothctl(attr, data):
    """Camino antiguo (sin python-dbus): bluetoothctl por tubería.
    bluetoothctl sale 0 aunque la escritura falle y no hay texto fiable que
    lo confirme (BlueZ 5.85 no dice nada ante un atributo inexistente), así
    que aquí solo se puede decir «enviado, NO confirmado»."""
    texto = " ".join(f"0x{b:02x}" for b in data)
    cmd = (f"bluetoothctl << EOF\n"
           f"gatt.select-attribute {attr}\n"
           f"gatt.write \"{texto}\"\n"
           "EOF")
    r = subprocess.run(['bash', '-c', cmd], capture_output=True, text=True, timeout=5)
    return r.returncode == 0


def _hid_ioctl(nbytes, nr):
    """Número de la orden HIDIOCSFEATURE (nr=6) o HIDIOCGFEATURE (nr=7). El
    tamaño del dato va DENTRO del número (_IOWR('H', nr, nbytes)): con otro
    tamaño, la orden no es la que se cree."""
    return 0xC0000000 | (nbytes << 16) | (ord('H') << 8) | nr


def bt_hidraw_nodes(grupo=None):
    """Nodos hidraw del teclado Bluetooth. Con `grupo`, solo los de esa instancia
    HID (g0001 = teclas, g0004 = táctil), según el modalias del HID. El táctil no
    tiene el informe 0x5A: si se le envía, BlueZ apunta un error en el diario. El
    orden en que las dos instancias aparecen cambia entre conexiones, así que no
    vale con «la primera que acepte»: se elige por el grupo. Si ningún nodo se
    puede identificar, se devuelven todos (y manda la lectura de vuelta)."""
    todos, del_grupo = [], []
    for hdir in sorted(glob.glob(BT_HID_PREFIX + "*")):
        try:
            with open(os.path.join(hdir, "modalias")) as f:
                modalias = f.read()
        except OSError:
            modalias = ""
        for hr in sorted(glob.glob(os.path.join(hdir, "hidraw", "hidraw*"))):
            nodo = os.path.join(DEV_DIR, os.path.basename(hr))
            todos.append(nodo)
            if grupo and grupo in modalias:
                del_grupo.append(nodo)
    return del_grupo if grupo and del_grupo else todos


def set_backlight_bt_hidraw(level):
    """Escribe el informe 0x5A en el hidraw del teclado Bluetooth y lo lee de
    vuelta. Devuelve (True, nodo) SOLO si el teclado devuelve el nivel pedido;
    si no, (False, motivo)."""
    payload = bytes([USB_REPORT_ID, 0xBA, 0xC5, 0xC4, level]
                    + [0] * (USB_WLENGTH - 5))
    nodes = bt_hidraw_nodes(BT_HID_KEYBOARD_GROUP)
    if not nodes:
        return False, "sin-hidraw"
    motivos = []                 # el de cada instancia, para no perder el primero
    for node in nodes:
        try:
            fd = os.open(node, os.O_RDWR | os.O_NONBLOCK)
        except OSError as e:
            motivos.append(f"{node}: {e.strerror}")
            continue
        try:
            fcntl.ioctl(fd, _hid_ioctl(len(payload), 0x06), payload)
            rd = bytearray(payload)
            leido = bytes(fcntl.ioctl(fd, _hid_ioctl(len(rd), 0x07), rd))
            if leido[1:5] == payload[1:5]:
                return True, node
            motivos.append(f"{node}: el teclado no devolvió el nivel pedido ({leido.hex()})")
        except OSError as e:
            motivos.append(f"{node}: {e.strerror}")
        finally:
            try:
                os.close(fd)
            except OSError:
                pass            # un fallo al cerrar no tapa el resultado
    return False, "; ".join(motivos) or "sin hidraw accesible"


def set_backlight_bt(level):
    """Set keyboard backlight via Bluetooth: primero el camino del núcleo
    (hidraw), que es el que llega al teclado; si no sirve, el antiguo por D-Bus."""
    mac = get_bt_mac()
    if not mac:
        print("Bluetooth keyboard not found")
        return False

    ok, dato = set_backlight_bt_hidraw(level)
    if ok:
        print(f"Keyboard backlight set to level {level} "
              f"(Bluetooth, {os.path.basename(dato)})")
        return True
    if dato != "sin-hidraw":
        print(f"Bluetooth hidraw no usable: {dato}")
        if "Permission denied" in dato:
            print("  (el teclado Bluetooth solo lo puede abrir root: falta la regla "
                  "udev del proyecto, o el usuario no está en el grupo «input»)")

    attr = bt_attribute_path(mac)
    data = BT_MAGIC + bytes([level])

    # Ronda 12 (B4): el resultado se pregunta a BlueZ por D-Bus. Antes bastaba
    # que bluetoothctl saliera con 0 —y sale 0 aunque el write falle—, así que
    # un fallo quedaba anotado como «luz puesta».
    try:
        import dbus  # noqa: F401 -- solo se comprueba que exista
    except ImportError:
        ok = gatt_write_bluetoothctl(attr, data)
        if ok:
            print(f"Keyboard backlight SENT to level {level} (Bluetooth; "
                  f"sin python-dbus no se puede confirmar)")
        else:
            print("Bluetooth GATT write FAILED (bluetoothctl)")
        return ok

    try:
        ok, motivo = gatt_write_dbus(attr, data)
    except Exception as e:
        print(f"Bluetooth error: {e}")
        return False
    if ok:
        print(f"Keyboard backlight set to level {level} (Bluetooth)")
        return True
    print(f"Bluetooth GATT write FAILED: {motivo}")
    print(f"  atributo: {attr}")
    if "UnknownObject" in motivo or "UnknownMethod" in motivo:
        print("  (el teclado no está conectado por Bluetooth, o sus servicios GATT "
              "cambiaron de número: service/char)")
    if "NotAuthorized" in motivo:
        print("  (BlueZ reserva el servicio de teclado y no deja escribirlo por D-Bus: "
              "hace falta el camino del núcleo, el de arriba)")
    return False

def set_backlight(level):
    """Set keyboard backlight using best available method"""
    if is_usb_connected():
        return set_backlight_usb(level)
    elif is_bt_connected():
        return set_backlight_bt(level)
    else:
        print("No keyboard connected (USB or Bluetooth)")
        return False

def main():
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <level>")
        print("Levels: 0=Off, 1=Low, 2=Mid, 3=High")
        sys.exit(1)

    try:
        level = int(sys.argv[1])
        if level < 0 or level > 3:
            raise ValueError
    except ValueError:
        print("Invalid level. Must be an integer between 0 and 3.")
        sys.exit(1)

    success = set_backlight(level)
    sys.exit(0 if success else 1)

if __name__ == "__main__":
    main()
