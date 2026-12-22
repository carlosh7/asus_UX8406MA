#!/usr/bin/env python3
"""
Zenbook Duo - Fn Lock toggle
mode 0 = Multimedia keys | mode 1 = Function keys (F1-F12)

v2 ago-2026: soporte Bluetooth además de USB.
- USB: control transfer pyusb (como v1)
- BT : feature report por hidraw (ioctl HIDIOCSFEATURE) sobre
       /sys/bus/hid/devices/0005:0B05:1B2D.* (el PID cambia a 1B2D en BT)
"""

import sys
import os
import glob
import fcntl

USB_VID, USB_PID = 0x0B05, 0x1B2C          # teclado por USB
BT_PREFIX = "/sys/bus/hid/devices/0005:0B05:1B2D."  # teclado por Bluetooth
# Rutas sustituibles solo para el banco de pruebas (test-fn-lock-bt.sh), que
# simula el teclado en una carpeta temporal sin tocar el /dev de verdad.
BT_PREFIX = os.environ.get("ZB_BT_HID_PREFIX", BT_PREFIX)
DEV_DIR = os.environ.get("ZB_DEV_DIR", "/dev")
BT_KEYBOARD_GROUP = "g0001"   # la instancia de teclas (g0004 es el táctil)
REPORT_ID = 0x5A
WVALUE = 0x035A
WINDEX = 4
WLENGTH = 16


def bt_hidraw_nodes(grupo=BT_KEYBOARD_GROUP):
    """Nodos hidraw del teclado Bluetooth. Con `grupo`, solo los de esa instancia
    HID, según el modalias. El táctil no tiene el informe 0x5A: si se le envía,
    BlueZ apunta un error en el diario, y el orden de las dos instancias cambia
    entre conexiones —no vale con «la primera que acepte»—. Si ninguna se puede
    identificar, se devuelven todos."""
    todos, del_grupo = [], []
    for hdir in sorted(glob.glob(BT_PREFIX + "*")):
        try:
            with open(os.path.join(hdir, "modalias")) as f:
                modalias = f.read()
        except OSError:
            modalias = ""
        for hr_dir in sorted(glob.glob(hdir + "/hidraw/hidraw*")):
            node = os.path.join(DEV_DIR, os.path.basename(hr_dir))
            todos.append(node)
            if grupo and grupo in modalias:
                del_grupo.append(node)
    return del_grupo if grupo and del_grupo else todos


def build_payload(mode):
    data = [0] * WLENGTH
    data[0] = REPORT_ID
    data[1] = 0xBA
    data[2] = 0xC5
    data[3] = 0xC1        # 0xC1 Fn Lock (0xC4 sería Backlight)
    data[4] = mode
    return bytes(data)


def set_usb(mode):
    import usb.core
    dev = usb.core.find(idVendor=USB_VID, idProduct=USB_PID)
    if dev is None:
        return False
    try:
        if dev.is_kernel_driver_active(WINDEX):
            dev.detach_kernel_driver(WINDEX)
    except Exception:
        pass
    ret = dev.ctrl_transfer(0x21, 0x09, WVALUE, WINDEX,
                            list(build_payload(mode)), timeout=1000)
    return ret == WLENGTH


last_err = None  # ronda 12: último error de envío por BT, para el mensaje de fallo


def set_bt(mode):
    """Feature report por el hidraw de la instancia de teclas del teclado BT (la
    del táctil no tiene el informe 0x5A); si no se puede identificar, por todos,
    y basta con que la primera que lo acepta lo guarde.
    Ronda 12 (N20): antes se enviaba a las dos. A la del táctil le sobra el
    informe 0x5A, el núcleo lo rechaza y BlueZ apuntaba un error por intento
    (uno por minuto mientras el traductor reinicia la fila)."""
    global last_err
    payload = build_payload(mode)
    ioctl_code = (3 << 30) | (len(payload) << 16) | (ord('H') << 8) | 6  # HIDIOCSFEATURE
    for node in bt_hidraw_nodes():
        try:
            fd = os.open(node, os.O_WRONLY | os.O_NONBLOCK)
        except OSError as e:
            last_err = e
            continue
        try:
            fcntl.ioctl(fd, ioctl_code, payload)
            return True          # esta instancia lo aceptó: la otra no hace falta
        except OSError as e:
            last_err = e
        finally:
            os.close(fd)
    return False


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("0", "1"):
        print(f"Usage: {sys.argv[0]} <0|1>")
        print("  0: Multimedia keys (default)")
        print("  1: Function keys (F1-F12)")
        sys.exit(1)
    mode = int(sys.argv[1])

    if set_usb(mode):
        via = "USB"
    elif set_bt(mode):
        via = "Bluetooth"
    else:
        print("ERROR: teclado no encontrado ni por USB ni por Bluetooth")
        # ronda 12: el mensaje de fallo incluye el último error real del envío BT
        if last_err is not None:
            print(f"Detalle BT: último error: {last_err}")
        elif last_err_hint():
            print(f"Detalle BT: {last_err_hint()}")
        sys.exit(1)

    mode_str = "Function keys (F1-F12)" if mode == 1 else "Multimedia keys"
    print(f"Keyboard mode set to: {mode_str} ({via})")

    # Persistir: el mapper reaplica este modo en cada reconexión del teclado
    try:
        os.makedirs("/etc/zenbook-duo", exist_ok=True)
        with open("/etc/zenbook-duo/fnlock-mode", "w") as f:
            f.write(str(mode))
    except OSError:
        pass


def last_err_hint():
    for node in bt_hidraw_nodes():
        if not os.access(node, os.W_OK):
            return f"{node} sin permiso de escritura (¿grupo input?)"
    return "sin hidraw accesible"


if __name__ == "__main__":
    main()
