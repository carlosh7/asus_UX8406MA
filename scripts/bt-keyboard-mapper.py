#!/usr/bin/env python3
"""
Zenbook Duo - Keyboard Hotkey Mapper v3
Monitorea ABS_MISC del teclado ASUS en TODOS sus nodos de evento
(USB y Bluetooth), con re-enumeración periódica para hotplug.

Corrección ago-2026 (v2): la v1 solo monitoreaba el PRIMER nodo que
encontraba al arrancar; por Bluetooth los eventos llegan por otro nodo
y además los nodos cambian de número en cada reconexión → hotkeys muertas.

Ronda 12 (2026-12-21, v3): lee /dev/input/eventN directamente (sin evtest),
una red de seguridad impide que cualquier fallo de una vuelta mate el
servicio, y las acciones de sesión funcionen corriendo como root o como
el propio usuario.
"""

import subprocess
import glob
import os
import time
import select
import pwd
import re
import struct
import traceback

DEVICE_NAME = "ASUS Zenbook Duo Keyboard"
BUILTIN_KEYBOARD_NAME = "AT Translated Set 2 keyboard"   # teclado integrado laptop
RESCAN_EVERY = 10          # segundos entre re-escaneos si hay nodos vivos
IDLE_RESCAN = 2            # segundos si no hay nodos vivos
RESUME_GRACE = 12          # s ignorando teclas del Zenbook tras despertar
LID_GRACE = 10             # s ignorando teclas del Zenbook tras abrir la tapa

# --- Lectura de eventos (ronda 12) --------------------------------------------
# Por defecto se lee /dev/input/eventN a pelo — 24 bytes por evento — sin
# depender del binario evtest ni de parsear su texto. ZB_MAPPER_INPUT=evtest
# conserva el camino antiguo como respaldo.
EVENT_SIZE = 24
_EVENT = struct.Struct("<qqHHi")   # struct input_event (64 bits): sec, usec, type, code, value
EV_SYN, EV_KEY, EV_ABS = 0, 1, 3          # linux/input-event-codes.h
ABS_MISC = 0x28                           # 40 — NO es 4 (ese es EV_MSC)
KEY_LEFTMETA, KEY_RIGHTMETA = 125, 126    # teclas Super
_EVENT_LINE = re.compile(r"type (\d+) \([^)]*\), code (\d+) \([^)]*\), value (-?\d+)")
INPUT_MODE = os.environ.get("ZB_MAPPER_INPUT", "evdev")

# Estado global para combo Super+Esc (alternar personalidad de la fila)
_super_down = False

# Ventana de gracia (ronda 11): 2-3 s después de despertar con la tapa
# abriéndose, el teclado suelta una F10 fantasma (2-nov 16:04:24 y 21-dic
# 14:13:04 en el journal → "Lid opened" + "suspend exit" → EV_KEY 68 →
# Bluetooth apagado). El filtro de tapa cerrada (ronda 8c) no la pilla porque
# llega con la tapa YA abierta.
_grace_until = 0.0         # time.monotonic() hasta el que se ignoran
_lid_was_closed = None
_suspend_total = None      # BOOTTIME − MONOTONIC: crece en cada suspensión

# ABS_MISC value -> función (teclas multimedia por enlace USB)
KEYCODE_MAP = {
    199: "kbd_light",
    16:  "br_down",
    32:  "br_up",
    124: "mic_mute",
}

# EV_KEY code -> función (fila F7/F10/F11; llegan como teclas estándar)
# Solo se procesa en value=1 (pulsación)
EVKEY_MAP = {
    65: "display_toggle",   # KEY_F7  : alternar pantallas
    68: "bt_toggle",        # KEY_F10 : bluetooth
    87: "nightlight",       # KEY_F11 : luz nocturna
}
# Super + posición de fila -> F-tecla REAL vía zenbook-sendkey (uinput)
SUPER_TRANSLATE_EVKEY = {
    121: 59,   # F1 (mute)      -> KEY_F1
    114: 60,   # F2 (vol-)      -> KEY_F2
    115: 61,   # F3 (vol+)      -> KEY_F3
}
SUPER_TRANSLATE_ABS = {
    199: 62,   # F4 (luz kbd)   -> KEY_F4
    16:  63,   # F5 (br-)       -> KEY_F5
    32:  64,   # F6 (br+)       -> KEY_F6
    124: 67,   # F9 (mic)       -> KEY_F9
}
SENDKEY_BIN = "/usr/local/bin/zenbook-sendkey"

ZENBOOK_NODES = set()    # nodos event del teclado desacoplable
FNLOCK_INIT_FILE = "/etc/zenbook-duo/fnlock-mode"   # inicialización de fila (0=multimedia)

FNLOCK_BIN = "/usr/local/bin/fn-lock.py"
_row_init_fail = 0        # fallos seguidos del ayudante (para no llenar el diario)


def init_row_on_connect():
    """Envía el reporte fn-lock para despertar la fila superior.
    Sin esta inicialización, tras apagado completo las teclas F no emiten nada.
    Ronda 12 (A1): un ayudante ausente o colgado se registra y se sigue — antes
    la excepción mataba el mapper entero."""
    global _row_init_fail
    try:
        mode = open(FNLOCK_INIT_FILE).read().strip()
        if mode not in ("0", "1"):
            mode = "0"
    except OSError:
        mode = "0"
    try:
        r = subprocess.run([FNLOCK_BIN, mode],
                           capture_output=True, text=True, timeout=15)
    except subprocess.TimeoutExpired:
        _row_init_fail += 1
        _row_fail_log(f"{FNLOCK_BIN} no respondió en 15 s")
        return
    except OSError as e:          # ausente (FileNotFoundError) o sin permiso
        _row_init_fail += 1
        _row_fail_log(f"no se pudo lanzar {FNLOCK_BIN}: {e.strerror or e}")
        return
    _row_init_fail = 0
    out = (r.stdout.strip() + " " + r.stderr.strip()).strip()
    log(f"  fila={'F1-F12' if mode=='1' else 'multimedia'} rc={r.returncode} :: {out[:120]}")


def _row_fail_log(msg):
    """Primer fallo y luego uno de cada 10 (el reintento es cada 60 s)."""
    if _row_init_fail == 1 or _row_init_fail % 10 == 0:
        log(f"  ERROR fila no reiniciada ({_row_init_fail}×): {msg}")


BACKLIGHT_DEFAULT = "/sys/class/backlight/intel_backlight"
BACKLIGHT_DIR = "/sys/class/backlight"
DAEMON_CONF = "/etc/zenbook-duo/zenbook-duo.conf"


def resolve_backlight():
    """Retroiluminación de la pantalla superior sin nombre fijo (ronda 12):
    manda `brightness_main` del conf del demonio; si no existe, el backlight
    del conector eDP-1; y si no, intel_backlight. Se resuelve en cada uso, así
    que sobrevive a que el kernel renumere tras una actualización."""
    conf = ""
    try:
        with open(DAEMON_CONF) as f:
            for line in f:
                if line.startswith("brightness_main="):
                    conf = os.path.dirname(line.split("=", 1)[1].strip())
    except OSError:
        pass
    for cand in (conf,
                 *glob.glob(f"{BACKLIGHT_DIR}/*-eDP-1-backlight"),
                 BACKLIGHT_DEFAULT):
        if cand and os.path.exists(os.path.join(cand, "brightness")):
            return cand
    return BACKLIGHT_DEFAULT


def log(msg):
    print(msg, flush=True)


def _resolve_user(cand):
    """Normaliza un candidato a nombre de usuario real.

    v3 (ronda 10): utmp puede anotar el campo USER con el UID numérico
    (observado 2026-10-29: `who` => "1000 seat0 …"). getpwnam('1000')
    falla siempre (busca un usuario *llamado* 1000) y mataba el
    notify-send del OSD de brillo (28 errores en una noche).
    """
    if not cand:
        return ""
    try:
        return pwd.getpwnam(cand).pw_name
    except KeyError:
        if cand.isdigit():
            try:
                return pwd.getpwuid(int(cand)).pw_name
            except KeyError:
                pass
    return ""


def find_session_user():
    """Usuario con sesión gráfica activa (para wpctl/notify-send)."""
    u = os.environ.get("SUDO_USER", "")
    if u:
        r = _resolve_user(u)
        if r:
            return r
    try:
        out = subprocess.run(["who"], capture_output=True, text=True).stdout
        for line in out.splitlines():
            if "(:" in line or "seat0" in line:
                cand = _resolve_user(line.split()[0])
                if cand:
                    return cand
    except Exception:
        pass
    # Fallback robusto: loginctl (Wayland no siempre aparece en `who`)
    try:
        out = subprocess.run(["loginctl", "list-sessions", "--no-legend"],
                             capture_output=True, text=True).stdout
        for line in out.splitlines():
            parts = line.split()
            if len(parts) < 3:
                continue
            sid = parts[0]
            stype = subprocess.run(["loginctl", "show-session", sid, "-p", "Type", "--value"],
                                   capture_output=True, text=True).stdout.strip()
            if stype in ("wayland", "x11"):
                cand = _resolve_user(parts[2]) or _resolve_user(parts[1])
                if cand:
                    return cand
    except Exception:
        pass
    return ""


def _uid_of(user):
    try:
        return pwd.getpwnam(user).pw_uid
    except KeyError:
        return pwd.getpwuid(int(user)).pw_uid  # defensivo: UID numérico


def _session_env(user):
    """Entorno D-Bus del usuario de sesión (uid vía pwd, sin hardcodes)."""
    uid = _uid_of(user)
    return {
        **os.environ,
        "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus",
        "XDG_RUNTIME_DIR": f"/run/user/{uid}",
    }


def run_as_user(user, argv, timeout=None):
    """Ejecuta argv como el usuario de sesión (ronda 12, M1): si ya somos ese
    usuario, directo; si somos root, `sudo -u`; en cualquier otro caso `sudo -n`
    (sin contraseña) para no quedarse colgado esperándola. El que llama decide
    qué hacer con el código de salida."""
    env = _session_env(user)
    if os.geteuid() == _uid_of(user):
        return subprocess.run(argv, capture_output=True, text=True, env=env, timeout=timeout)
    sudo_cmd = ["sudo", "-u", user] if os.geteuid() == 0 else ["sudo", "-n", "-u", user]
    return subprocess.run(sudo_cmd + ["env",
                                      f"DBUS_SESSION_BUS_ADDRESS={env['DBUS_SESSION_BUS_ADDRESS']}",
                                      f"XDG_RUNTIME_DIR={env['XDG_RUNTIME_DIR']}"] + argv,
                          capture_output=True, text=True, timeout=timeout)


def run_as_session_user(cmd):
    """Comando de shell como el usuario de sesión. Devuelve el resultado (o None
    si no hay sesión) y deja rastro si falla: antes el fallo era mudo."""
    user = find_session_user()
    if not user:
        log("  ERROR: sin sesión gráfica para ejecutar acción de usuario")
        return None
    r = run_as_user(user, ["bash", "-c", cmd])
    if r.returncode != 0:
        log(f"  ERROR acción de usuario rc={r.returncode}: {cmd[:48]} :: {r.stderr.strip()[:120]}")
    return r


def find_event_nodes():
    """[(event_dev, ruta_sysfs_input)] teclado desacoplable + integrado."""
    out = []
    wanted = (DEVICE_NAME, BUILTIN_KEYBOARD_NAME)
    for name_file in glob.glob("/sys/class/input/input*/name"):
        try:
            name = open(name_file).read()
            if not any(w in name for w in wanted):
                continue
            inp_dir = os.path.dirname(name_file)
            for ev in glob.glob(f"{inp_dir}/event*"):
                dev = f"/dev/input/{os.path.basename(ev)}"
                if os.access(dev, os.R_OK):
                    out.append((dev, inp_dir))
        except OSError:
            continue
    return sorted(set(out))


def br_step(direction):
    """Paso de brillo de pantalla vía sysfs (sudoers: tee NOPASSWD) + feedback OSD."""
    bl = resolve_backlight()      # sin nombre fijo (ronda 12): el conf del demonio manda
    try:
        cur = int(open(f"{bl}/brightness").read())
        mx = int(open(f"{bl}/max_brightness").read())
        step = max(mx // 10, 1)
        target = min(mx, max(1, cur + direction * step))
        r = subprocess.run(
            ["sudo", "-n", "tee", f"{bl}/brightness"],
            input=f"{target}\n", capture_output=True, text=True)
        if r.returncode == 0:
            pct = round(target * 100 / mx)
            log(f"  brillo -> {target}/{mx} ({pct}%)")
            # Feedback visual (el OSD nativo de GNOME no aparece al escribir sysfs)
            run_as_session_user(
                f"notify-send -h int:value:{pct} -t 800 "
                f"-a 'Zenbook Duo' -i display-brightness 'Brillo {pct}%'")
        else:
            log(f"  ERROR brillo: {r.stderr.strip()}")
    except Exception as e:
        log(f"  ERROR brillo: {e}")


def mic_mute_toggle():
    # wpctl debe correr como el usuario dueño del servidor PipeWire
    user = find_session_user()
    if not user:
        log("  ERROR: sin sesión gráfica para el micrófono")
        return
    run_as_session_user("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle")
    # Feedback visual: consulta el estado resultante y notifica
    time.sleep(0.3)
    r = run_as_user(user, ["wpctl", "get-volume", "@DEFAULT_AUDIO_SOURCE@"])
    state = "silenciado" if "MUTED" in r.stdout else "activo"
    run_as_session_user(
        f"notify-send -t 1200 -a 'Zenbook Duo' 'Micrófono: {state}'")
    log(f"  mic {state}")


def display_toggle():
    subprocess.Popen(["/usr/local/bin/duo", "toggle"])
    log("  duo toggle")


def bt_toggle():
    r = subprocess.run(["/usr/local/bin/toggle-bluetooth.sh"],
                       capture_output=True, text=True)
    lines = r.stdout.strip().splitlines()
    state = lines[-1].strip() if lines else (r.stderr.strip() or "sin respuesta")
    log(f"  bluetooth: {state}")
    # Aviso visual como el resto de hotkeys. El script corre como root sin bus de
    # sesión (su propio notify-send moría con getpwuid_r), así que lo manda el mapper.
    if state in ("estado=on", "estado=off"):
        on = state == "estado=on"
        run_as_session_user(
            "notify-send -t 1500 -a 'Zenbook Duo' "
            f"-i {'bluetooth-active' if on else 'bluetooth-offline'} "
            f"'Bluetooth: {'Activado' if on else 'Desactivado'}'")


def nightlight():
    run_as_session_user("/usr/local/bin/nightlight.sh toggle")
    log("  night light toggle")


def status_osd():
    try:
        st = subprocess.run(["/usr/local/bin/duo", "status"],
                            capture_output=True, text=True, timeout=10)
        summary = " | ".join(st.stdout.splitlines()[:2]) or "Zenbook Duo"
    except Exception:
        summary = "Zenbook Duo"
    run_as_session_user(
        "notify-send -t 1500 -a 'Zenbook Duo' 'Estado' \"" + summary.replace('"', "'") + "\"")
    log("  status OSD")


def send_fkey(code):
    r = subprocess.run([SENDKEY_BIN, str(code)], capture_output=True, text=True)
    log(f"  Super+fila -> KEY code {code} " + ("ok" if r.returncode == 0 else f"ERROR {r.stderr.strip()}"))


def execute(action):
    if action == "kbd_light":
        subprocess.Popen(["/usr/local/bin/kb-light-cycle.sh"])
        log("  kbd-light cycle")
    elif action == "br_down":
        br_step(-1)
    elif action == "br_up":
        br_step(+1)
    elif action == "mic_mute":
        mic_mute_toggle()
    elif action == "display_toggle":
        display_toggle()
    elif action == "bt_toggle":
        bt_toggle()
    elif action == "nightlight":
        nightlight()
    elif action == "status_osd":
        status_osd()


def lid_closed():
    """Tapa cerrada: al cerrar el Duo, la pantalla pasa POR ENCIMA del teclado
    y el borde llega a presionar físicamente la fila F — el sensor ACPI se
    activa ~2s antes del contacto (ronda 8c: F10 fantasma bloqueaba BT en cada
    tapa cerrada). Con tapa cerrada las teclas del Zenbook se ignoran."""
    try:
        for p in glob.glob("/proc/acpi/button/lid/*/state"):
            if "closed" in open(p).read():
                return True
    except OSError:
        pass
    return False


def _suspend_seconds():
    """Tiempo dormido desde el arranque: BOOTTIME avanza durante la suspensión,
    MONOTONIC no. Su diferencia crece justo al despertar."""
    return time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()


def note_environment():
    """Actualiza la ventana de gracia: se abre la tapa o se acaba de despertar.
    Se llama en cada vuelta del bucle principal (≤1 s de granularidad)."""
    global _grace_until, _lid_was_closed, _suspend_total

    closed = lid_closed()
    if _lid_was_closed is True and not closed:
        _grace_until = max(_grace_until, time.monotonic() + LID_GRACE)
        log(f"  tapa abierta: teclas del Zenbook ignoradas {LID_GRACE}s")
    _lid_was_closed = closed

    total = _suspend_seconds()
    if _suspend_total is not None and total - _suspend_total > 1.0:
        _grace_until = max(_grace_until, time.monotonic() + RESUME_GRACE)
        log(f"  despertar detectado ({total - _suspend_total:.0f}s dormido): "
            f"teclas del Zenbook ignoradas {RESUME_GRACE}s")
    _suspend_total = total


def in_grace():
    return time.monotonic() < _grace_until


_KEYNAMES = {65: "KEY_F7", 68: "KEY_F10", 87: "KEY_F11",
             125: "KEY_LEFTMETA", 126: "KEY_RIGHTMETA"}
_ABSNAMES = {199: "kbd_light", 16: "br_down", 32: "br_up", 124: "mic_mute"}


def zenbook_keys_ignored(kind, code):
    """Teclas del Zenbook que no deben ejecutar nada: con la tapa cerrada
    (ronda 8c) o dentro de la ventana de gracia tras despertar/abrir tapa
    (ronda 11). Deja rastro solo en el segundo caso, que es el fantasma;
    desde la ronda 12 el rastro dice QUÉ tecla era y si era pulsación."""
    if lid_closed():
        return True
    if in_grace():
        if kind == EV_KEY:
            what = f"EV_KEY {code} {_KEYNAMES.get(code, '')}".rstrip()
        else:
            what = f"ABS_MISC {code} {_ABSNAMES.get(code, '')}".rstrip()
        log(f"  tecla del Zenbook IGNORADA: ventana de gracia tras despertar/abrir tapa ({what})")
        return True
    return False


def handle_event(etype, code, value, node):
    """Un evento del teclado (type, code, value) → acción. Único punto de
    decisión: llegue por lectura directa (EvdevSource) o por evtest (parse_line)."""
    global _super_down

    # Tracking de Super (cualquier teclado). value 2 = auto-repetición al
    # mantener: también cuenta como presionada (bug v1: repetición → False)
    if etype == EV_KEY and code in (KEY_LEFTMETA, KEY_RIGHTMETA):
        _super_down = value != 0

    if node not in ZENBOOK_NODES:
        return

    # Teclas multimedia (USB/BT): eventos ABS_MISC del fabricante
    if etype == EV_ABS and code == ABS_MISC:
        if value <= 0 or zenbook_keys_ignored(EV_ABS, value):
            return
        if _super_down and value in SUPER_TRANSLATE_ABS:
            log(f"Super+ABS_MISC {value} -> F{SUPER_TRANSLATE_ABS[value] - 58}")
            send_fkey(SUPER_TRANSLATE_ABS[value])
        elif value in KEYCODE_MAP:
            key = KEYCODE_MAP[value]
            log(f"ABS_MISC {value} -> {key}")
            execute(key)
        return

    # Fila de función: EV_KEY estándar en pulsación (solo teclado desacoplable)
    if etype != EV_KEY or (code not in EVKEY_MAP and code not in SUPER_TRANSLATE_EVKEY):
        return
    if value == 0:
        # Rastro de las sueltas de la fila F: para caracterizar teclas fantasma
        if code in EVKEY_MAP:
            log(f"EV_KEY {code} soltada")
        return
    if value != 1 or zenbook_keys_ignored(EV_KEY, code):
        return
    if _super_down and code in SUPER_TRANSLATE_EVKEY:
        fkey = SUPER_TRANSLATE_EVKEY[code]
        log(f"Super+EV_KEY {code} -> F{fkey - 58}")
        send_fkey(fkey)
        return
    action = EVKEY_MAP.get(code)
    if action:
        log(f"EV_KEY {code} -> {action}")
        execute(action)


def parse_line(line, node):
    """Camino de respaldo: una línea de la salida de evtest → evento → handle_event."""
    m = _EVENT_LINE.search(line)
    if m:
        handle_event(int(m.group(1)), int(m.group(2)), int(m.group(3)), node)


class EvdevSource:
    """Lectura directa de /dev/input/eventN (ronda 12): 24 bytes por evento.
    Sin binario externo ni texto que parsear; el nodo devuelve ENODEV cuando
    el teclado se desconecta y el bucle principal lo re-escanea."""

    def __init__(self, dev):
        self.dev = dev
        self.fd = os.open(dev, os.O_RDONLY | os.O_NONBLOCK)

    def fileno(self):
        return self.fd

    def dead(self):
        return self.fd < 0

    def read(self):
        """[(type, code, value)] disponibles; OSError si el nodo desapareció."""
        if self.fd < 0:
            return []
        try:
            data = os.read(self.fd, EVENT_SIZE * 64)
        except BlockingIOError:
            return []
        out = []
        for i in range(0, len(data) - EVENT_SIZE + 1, EVENT_SIZE):
            _s, _us, etype, code, value = _EVENT.unpack(data[i:i + EVENT_SIZE])
            out.append((etype, code, value))
        return out

    def close(self):
        if self.fd >= 0:
            try:
                os.close(self.fd)
            except OSError:
                pass
            self.fd = -1


class EvtestSource:
    """Camino antiguo (respaldo con ZB_MAPPER_INPUT=evtest): evtest + su texto."""

    def __init__(self, dev):
        self.proc = subprocess.Popen(["stdbuf", "-oL", "evtest", dev],
                                     stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL,
                                     text=True)

    def fileno(self):
        return self.proc.stdout.fileno()

    def dead(self):
        return self.proc.poll() is not None

    def read(self):
        line = self.proc.stdout.readline()
        if not line:
            return []
        m = _EVENT_LINE.search(line)
        return [tuple(int(x) for x in m.groups())] if m else []

    def close(self):
        try:
            self.proc.terminate()
            self.proc.wait(timeout=2)
        except Exception:
            try:
                self.proc.kill()
            except Exception:
                pass


def open_source(dev):
    if INPUT_MODE == "evdev":
        try:
            return EvdevSource(dev)
        except OSError as e:
            log(f"  lectura directa de {dev} no disponible ({e.strerror}); respaldo con evtest")
    return EvtestSource(dev)


def main():
    if os.geteuid() != 0 and not any(os.access(p, os.R_OK) for p in glob.glob("/dev/input/event*")):
        log("AVISO: sin acceso a /dev/input (¿grupo input?)")
    log(f"mapper v3: lectura de teclado por {INPUT_MODE}")

    srcs = {}           # node -> {"src": fuente de eventos, "input": sysfs_dir}
    last_scan = 0.0
    last_row_init = 0.0

    while True:
        try:
            # La fila superior pierde su inicialización cuando el teclado duerme:
            # reenviar el reporte periódicamente la mantiene siempre operativa.
            now = time.time()
            note_environment()
            if now - last_row_init >= 60:
                init_row_on_connect()
                last_row_init = now

            alive_inputs = {info["input"] for info in srcs.values()
                            if not info["src"].dead()}
            if (not srcs) or (not alive_inputs and now - last_scan >= IDLE_RESCAN) \
               or (now - last_scan >= RESCAN_EVERY):
                current = {d: i for d, i in find_event_nodes()}

                # Reconexión: misma ruta de evento con distinta identidad física,
                # o fuente muerta sobre un nodo que sigue existiendo
                reconnected = []
                for d in list(srcs):
                    cur_inp = current.get(d)
                    dead = srcs[d]["src"].dead()
                    if d not in current or dead:
                        srcs[d]["src"].close()
                        srcs.pop(d, None)
                    elif cur_inp and srcs[d]["input"] != cur_inp:
                        reconnected.append(d)
                        srcs[d]["src"].close()
                        del srcs[d]

                # Abrir nodos nuevos o re-enganchados
                fresh = False
                for dev, inp in current.items():
                    if dev in srcs:
                        continue
                    try:
                        s = open_source(dev)
                        name_file = os.path.join(inp, "name")
                        is_zb = DEVICE_NAME in open(name_file).read()
                    except Exception as e:
                        log(f"No se pudo abrir {dev}: {e}")
                        continue
                    srcs[dev] = {"src": s, "input": inp}
                    if is_zb:
                        ZENBOOK_NODES.add(dev)
                    log(f"Monitoring {dev}")
                    fresh = True

                if fresh or reconnected:
                    log("Teclado conectado/reconectado: inicializando fila")
                    init_row_on_connect()

                last_scan = now

            if not srcs:
                time.sleep(IDLE_RESCAN)
                continue

            fds = {}
            for node, info in srcs.items():
                try:
                    if not info["src"].dead():
                        fds[info["src"].fileno()] = node
                except (OSError, ValueError):
                    pass
            if not fds:
                time.sleep(0.5)
                continue
            readable, _, _ = select.select(list(fds.keys()), [], [], 1.0)
            for fd in readable:
                node = fds[fd]
                src = srcs[node]["src"] if node in srcs else None
                if src is None:
                    continue
                try:
                    events = src.read()
                except OSError as e:
                    log(f"Nodo {node} desapareció ({e.strerror}); se re-escanea")
                    src.close()
                    srcs.pop(node, None)
                    continue
                for etype, code, value in events:
                    handle_event(etype, code, value, node)
        except Exception:
            # Red de seguridad (ronda 12, A1): nada de lo que pase en una vuelta
            # puede matar el servicio. Antes cualquier excepción (p. ej. el
            # ayudante fn-lock.py ausente) lo tiraba y systemd lo relanzaba cada
            # 5 s con todas las teclas muertas.
            log("ERROR inesperado en el bucle (se sigue): "
                + traceback.format_exc().strip().splitlines()[-1])
            for info in srcs.values():
                try:
                    info["src"].close()
                except Exception:
                    pass
            srcs.clear()
            time.sleep(2.0)


if __name__ == "__main__":
    main()
