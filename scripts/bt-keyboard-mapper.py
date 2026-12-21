#!/usr/bin/env python3
"""
Zenbook Duo - Keyboard Hotkey Mapper v2
Monitorea ABS_MISC del teclado ASUS en TODOS sus nodos de evento
(USB y Bluetooth), con re-enumeración periódica para hotplug.

Corrección ago-2026 (v2): la v1 solo monitoreaba el PRIMER nodo que
encontraba al arrancar; por Bluetooth los eventos llegan por otro nodo
y además los nodos cambian de número en cada reconexión → hotkeys muertas.
"""

import subprocess
import glob
import os
import time
import select
import pwd

DEVICE_NAME = "ASUS Zenbook Duo Keyboard"
BUILTIN_KEYBOARD_NAME = "AT Translated Set 2 keyboard"   # teclado integrado laptop
RESCAN_EVERY = 10          # segundos entre re-escaneos si hay nodos vivos
IDLE_RESCAN = 2            # segundos si no hay nodos vivos
RESUME_GRACE = 12          # s ignorando teclas del Zenbook tras despertar
LID_GRACE = 10             # s ignorando teclas del Zenbook tras abrir la tapa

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

def init_row_on_connect():
    """Envía el reporte fn-lock para despertar la fila superior.
    Sin esta inicialización, tras apagado completo las teclas F no emiten nada."""
    try:
        mode = open(FNLOCK_INIT_FILE).read().strip()
        if mode not in ("0", "1"):
            mode = "0"
    except OSError:
        mode = "0"
    r = subprocess.run(["/usr/local/bin/fn-lock.py", mode],
                       capture_output=True, text=True, timeout=15)
    out = (r.stdout.strip() + " " + r.stderr.strip()).strip()
    log(f"  fila={'F1-F12' if mode=='1' else 'multimedia'} rc={r.returncode} :: {out[:120]}")

BACKLIGHT = "/sys/class/backlight/intel_backlight"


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
            sid, uid = parts[0], parts[1]
            stype = subprocess.run(["loginctl", "show-session", sid, "-p", "Type", "--value"],
                                   capture_output=True, text=True).stdout.strip()
            if stype in ("wayland", "x11"):
                cand = _resolve_user(parts[2]) or _resolve_user(parts[1])
                if cand:
                    return cand
    except Exception:
        pass
    return ""


def _session_env(user):
    """Entorno D-Bus del usuario de sesión (uid vía pwd, sin hardcodes)."""
    try:
        uid = pwd.getpwnam(user).pw_uid
    except KeyError:
        uid = pwd.getpwuid(int(user)).pw_uid  # defensivo: UID numérico
    return {
        **os.environ,
        "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{uid}/bus",
        "XDG_RUNTIME_DIR": f"/run/user/{uid}",
    }


def run_as_session_user(cmd):
    user = find_session_user()
    if not user:
        log("  ERROR: sin sesión gráfica para ejecutar acción de usuario")
        return
    env = _session_env(user)
    subprocess.run(["sudo", "-u", user, "env",
                    f"DBUS_SESSION_BUS_ADDRESS={env['DBUS_SESSION_BUS_ADDRESS']}",
                    f"XDG_RUNTIME_DIR={env['XDG_RUNTIME_DIR']}",
                    "bash", "-c", cmd],
                   capture_output=True, text=True)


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
    try:
        cur = int(open(f"{BACKLIGHT}/brightness").read())
        mx = int(open(f"{BACKLIGHT}/max_brightness").read())
        step = max(mx // 10, 1)
        target = min(mx, max(1, cur + direction * step))
        r = subprocess.run(
            ["sudo", "-n", "tee", f"{BACKLIGHT}/brightness"],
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
    r = subprocess.run(
        ["sudo", "-u", user, "wpctl", "get-volume", "@DEFAULT_AUDIO_SOURCE@"],
        capture_output=True, text=True, env=_session_env(user))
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


def zenbook_keys_ignored():
    """Teclas del Zenbook que no deben ejecutar nada: con la tapa cerrada
    (ronda 8c) o dentro de la ventana de gracia tras despertar/abrir tapa
    (ronda 11). Deja rastro solo en el segundo caso, que es el fantasma."""
    if lid_closed():
        return True
    if in_grace():
        log("  tecla del Zenbook IGNORADA: ventana de gracia tras despertar/abrir tapa")
        return True
    return False


def parse_line(line, node):
    global _super_down
    zenbook_node = node in ZENBOOK_NODES

    # Tracking de Super (cualquier teclado). value 2 = auto-repetición al
    # mantener: también cuenta como presionada (bug v1: repetición → False)
    if "EV_KEY" in line and ("code 125 (" in line or "code 126 (" in line):
        _super_down = ("value 0" not in line)

    # Teclas multimedia (USB/BT): eventos ABS_MISC del fabricante
    if zenbook_node and "ABS_MISC" in line and "value" in line:
        if zenbook_keys_ignored():
            return
        try:
            value = int(line.split("value")[1].strip())
        except ValueError:
            return
        if value > 0:
            if _super_down and value in SUPER_TRANSLATE_ABS:
                log(f"Super+ABS_MISC {value} -> F{SUPER_TRANSLATE_ABS[value] - 58}")
                send_fkey(SUPER_TRANSLATE_ABS[value])
                return
            if value in KEYCODE_MAP:
                key = KEYCODE_MAP[value]
                log(f"ABS_MISC {value} -> {key}")
                execute(key)
        return

    # Fila de función: EV_KEY estándar en pulsación (solo teclado desacoplable)
    # Rastro de las sueltas de la fila F: para caracterizar teclas fantasma
    if zenbook_node and "EV_KEY" in line and "value 0" in line:
        for code in EVKEY_MAP:
            if f"code {code} (" in line:
                log(f"EV_KEY {code} soltada")
                return
    if zenbook_node and "EV_KEY" in line and "value 1" in line:
        if zenbook_keys_ignored():
            return
        for tcode, fkey in SUPER_TRANSLATE_EVKEY.items():
            if _super_down and f"code {tcode} (" in line:
                log(f"Super+EV_KEY {tcode} -> F{fkey - 58}")
                send_fkey(fkey)
                return
        for code, action in EVKEY_MAP.items():
            if f"code {code} (" in line:
                log(f"EV_KEY {code} -> {action}")
                execute(action)
                return


def main():
    if os.geteuid() != 0 and not os.access("/dev/input/event0", os.R_OK):
        log("AVISO: sin acceso a /dev/input (¿grupo input?)")

    procs = {}          # node -> {"proc":Popen, "input":sysfs_dir}
    known_inputs = set()
    last_scan = 0.0
    last_row_init = 0.0

    while True:
        # La fila superior pierde su inicialización cuando el teclado duerme:
        # reenviar el reporte periódicamente la mantiene siempre operativa.
        now = time.time()
        note_environment()
        if now - last_row_init >= 60:
            init_row_on_connect()
            last_row_init = now

        alive_inputs = {info["input"] for info in procs.values()
                        if info["proc"].poll() is None}
        if (not procs) or (not alive_inputs and now - last_scan >= IDLE_RESCAN) \
           or (now - last_scan >= RESCAN_EVERY):
            current = {d: i for d, i in find_event_nodes()}

            # Reconexión: misma ruta de evento con distinta identidad física,
            # o evtest muerto sobre un nodo que sigue existiendo
            reconnected = []
            for d in list(procs):
                cur_inp = current.get(d)
                dead = procs[d]["proc"].poll() is not None
                if d not in current or dead:
                    try:
                        procs[d]["proc"].terminate()
                    except Exception:
                        pass
                    procs.pop(d, None)
                elif cur_inp and procs[d]["input"] != cur_inp:
                    reconnected.append(d)
                    try:
                        procs[d]["proc"].terminate()
                    except Exception:
                        pass
                    del procs[d]

            # Lanzar evtest en nodos nuevos o re-enganchados
            fresh = False
            for dev, inp in current.items():
                if dev in procs:
                    continue
                try:
                    p = subprocess.Popen(["stdbuf", "-oL", "evtest", dev],
                                         stdout=subprocess.PIPE,
                                         stderr=subprocess.DEVNULL,
                                         text=True)
                    name_file = os.path.join(inp, "name")
                    is_zb = DEVICE_NAME in open(name_file).read()
                except Exception as e:
                    log(f"No se pudo abrir {dev}: {e}")
                    continue
                procs[dev] = {"proc": p, "input": inp}
                known_inputs.add(inp)
                if is_zb:
                    ZENBOOK_NODES.add(dev)
                log(f"Monitoring {dev}")
                fresh = True

            if fresh or reconnected:
                log("Teclado conectado/reconectado: inicializando fila")
                init_row_on_connect()

            last_scan = now

        if not procs:
            time.sleep(IDLE_RESCAN)
            continue

        fds = {info["proc"].stdout.fileno(): node
               for node, info in procs.items()
               if info["proc"].poll() is None and info["proc"].stdout}
        if not fds:
            time.sleep(0.5)
            continue
        readable, _, _ = select.select(list(fds.keys()), [], [], 1.0)
        for fd in readable:
            node = fds[fd]
            line = procs[node]["proc"].stdout.readline()
            if not line:
                continue
            parse_line(line, node)


if __name__ == "__main__":
    main()
