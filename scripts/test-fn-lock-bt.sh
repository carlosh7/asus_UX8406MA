#!/bin/bash
# ============================================================================
# test-fn-lock-bt.sh — banco del bloqueo de Fn por Bluetooth (ronda 12, N20)
#
# fn-lock.py manda el informe 0x5A por el núcleo (hidraw) cuando el teclado va
# suelto. Dos defectos:
#   - enviaba la orden a las DOS instancias HID del teclado (teclas y táctil):
#     a la del táctil le sobra ese informe, y BlueZ apuntaba un error por cada
#     intento (uno por minuto mientras el traductor reinicia la fila);
#   - la orden HIDIOCSFEATURE lleva el TAMAÑO del dato dentro de su número.
# Simulación: se carga fn-lock.py como módulo y se sustituyen os.open (solo bajo
# una carpeta temporal) y fcntl.ioctl por un teclado doble. Nada llega al hardware.
# Uso: ./test-fn-lock-bt.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
# teclado doble: instancia de teclas (hidraw0) y del táctil (hidraw1), cada una
# con su modalias (g0001 = teclas, g0004 = táctil), como en el equipo
mkdir -p "$T/hid/0005:0B05:1B2D.0001/hidraw" "$T/hid/0005:0B05:1B2D.0002/hidraw" "$T/dev"
printf 'hid:b0005g0001v00000B05p00001B2D' > "$T/hid/0005:0B05:1B2D.0001/modalias"
printf 'hid:b0005g0004v00000B05p00001B2D' > "$T/hid/0005:0B05:1B2D.0002/modalias"
: > "$T/hid/0005:0B05:1B2D.0001/hidraw/hidraw0"
: > "$T/hid/0005:0B05:1B2D.0002/hidraw/hidraw1"
# el mismo teclado con el orden cambiado: el táctil primero (pasa entre conexiones)
mkdir -p "$T/hid2/0005:0B05:1B2D.0001/hidraw" "$T/hid2/0005:0B05:1B2D.0002/hidraw"
printf 'hid:b0005g0004v00000B05p00001B2D' > "$T/hid2/0005:0B05:1B2D.0001/modalias"
printf 'hid:b0005g0001v00000B05p00001B2D' > "$T/hid2/0005:0B05:1B2D.0002/modalias"
: > "$T/hid2/0005:0B05:1B2D.0001/hidraw/hidraw1"      # el táctil es ahora la .0001
: > "$T/hid2/0005:0B05:1B2D.0002/hidraw/hidraw0"
: > "$T/dev/hidraw0"
: > "$T/dev/hidraw1"

ZB_T="$T" python3 - "$(pwd)/fn-lock.py" <<'PY'
import fcntl
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location("fn_lock", sys.argv[1])
fl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fl)

T = os.environ["ZB_T"]
fl.BT_PREFIX = T + "/hid/0005:0B05:1B2D."      # el teclado doble, no el real
fl.DEV_DIR = T + "/dev"                        # y sus nodos, no los de verdad
real_open, real_ioctl = os.open, fcntl.ioctl
abiertos_reales = []
modo = {"hidraw0": "ok", "hidraw1": "rechaza", "nodos": ["hidraw0", "hidraw1"]}   # teclas / táctil
llamadas = []


def fake_open(path, flags, *rest, **kw):
    if not path.startswith(T + "/dev/"):
        abiertos_reales.append(path)           # nada del banco debe abrir fuera de la carpeta
        raise AssertionError(f"fn-lock.py quiso abrir {path}: no es el teclado doble")
    nombre = os.path.basename(path)
    if nombre not in modo["nodos"]:
        raise FileNotFoundError(2, "No such file or directory", path)
    if modo[nombre] == "noperm":
        raise PermissionError(13, "Permission denied", path)
    return real_open(path, flags | os.O_NONBLOCK, *rest, **kw)


def fake_ioctl(fd, req, buf, *rest):
    nombre = os.path.basename(os.readlink(f"/proc/self/fd/{fd}"))
    llamadas.append((nombre, req, bytes(buf)))
    if modo[nombre] == "rechaza":
        raise OSError(134, "Not supported")     # el táctil no tiene el informe 0x5A
    return bytes(buf)


os.open, fcntl.ioctl = fake_open, fake_ioctl

PASS = FAIL = 0


def check(nombre, esperado, obtenido):
    global PASS, FAIL
    if esperado == obtenido:
        PASS += 1
        print(f"PASS: {nombre}")
    else:
        FAIL += 1
        print(f"FAIL: {nombre} (esperado={esperado!r} obtenido={obtenido!r})")


# --- 1: el informe es el del bloqueo de Fn, no el de la luz -----------------------------
check("1 modo 0: BA C5 C1 + 00", "5abac5c1" + "00" * 12, fl.build_payload(0).hex())
check("1 modo 1: BA C5 C1 + 01", "5abac5c101" + "00" * 11, fl.build_payload(1).hex())
check("1 el de la luz (C4) no se cuela", False, fl.build_payload(1)[3] == 0xC4)

# --- 2: la orden HIDIOCSFEATURE(16) es 0xc0104806 (el tamaño va dentro) ------------------
esperada = 0xC0000000 | (16 << 16) | (ord("H") << 8) | 0x06
llamadas.clear()
ok = fl.set_bt(0)
check("2 la instancia de teclas acepta", True, ok)
check("2 número de la orden correcto", [esperada], [c[1] for c in llamadas])

# --- 3: basta con la instancia que acepta: al táctil ya no se le envía -------------------
check("3 una sola orden (antes: dos)", ["hidraw0"], [c[0] for c in llamadas])

# --- 4: la instancia de teclas no sirve → no se insiste con el táctil ------------------------
# (el táctil no tiene el informe 0x5A: mandárselo solo añade un error al diario)
modo.update({"hidraw0": "rechaza", "hidraw1": "ok"}); llamadas.clear(); fl.last_err = None
check("4 si la de teclas rechaza: False, sin ensuciar el diario", False, fl.set_bt(1))
check("4 solo probó la de teclas", ["hidraw0"], [c[0] for c in llamadas])

# --- 5: ninguna acepta → False, con el último error ---------------------------------------
modo.update({"hidraw0": "rechaza", "hidraw1": "rechaza"}); llamadas.clear(); fl.last_err = None
check("5 ninguna acepta: False", False, fl.set_bt(0))
check("5 deja el último error para el mensaje", "Not supported", fl.last_err.strerror if fl.last_err else None)

# --- 6: sin permiso en la de teclas (falta la regla udev) → prueba la otra ----------------
modo.update({"hidraw0": "noperm", "hidraw1": "rechaza"}); llamadas.clear(); fl.last_err = None
check("6 sin permiso y el táctil rechaza: False", False, fl.set_bt(1))
check("6 el error que se enseña es el de permiso… o el del táctil", True, fl.last_err is not None)

# --- 7: el teclado no está como HID del núcleo ---------------------------------------------
modo["nodos"] = []; llamadas.clear()
check("7 sin nodos: False y sin órdenes", (False, 0), (fl.set_bt(0), len(llamadas)))

# --- 8: nada salió de la carpeta simulada ---------------------------------------------------
check("8 nunca intentó abrir un /dev de verdad", [], abiertos_reales)

# --- 9: el táctil aparece ANTES que las teclas (pasa entre conexiones) ----------------------
# Antes de elegir por grupo, cada orden probaba primero el táctil y BlueZ apuntaba
# un error por intento. El segundo teclado doble es el mismo con el orden cambiado.
modo.update({"hidraw0": "ok", "hidraw1": "rechaza", "nodos": ["hidraw0", "hidraw1"]})
fl.BT_PREFIX = T + "/hid2/0005:0B05:1B2D."; llamadas.clear()
check("9 elige la de teclas por su grupo, aunque venga después", True, fl.set_bt(0))
check("9 y al táctil ya no se le envía nada", ["hidraw0"], [c[0] for c in llamadas])
check("9 sin grupo (modalias ilegible) no se pierde: devuelve todas", ["hidraw0", "hidraw1"],
      sorted(os.path.basename(n) for n in fl.bt_hidraw_nodes(grupo=None)))

print(f"RESULTADO: {PASS} PASS, {FAIL} FAIL")
sys.exit(0 if FAIL == 0 else 1)
PY
