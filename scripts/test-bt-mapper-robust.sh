#!/bin/bash
# ============================================================================
# test-bt-mapper-robust.sh — robustez del mapper (ronda 12, AUDIT §17)
#
# A1:  si falta o se cuelga fn-lock.py, el mapper sigue vivo (antes la excepción
#      lo mataba y systemd lo relanzaba cada 5 s con las teclas muertas).
# M1:  las acciones de sesión van directo cuando ya se es el usuario, con
#      `sudo -u` como root y con `sudo -n` en cualquier otro caso; y los fallos
#      dejan rastro.
# Mejora 1: lectura directa de /dev/input/eventN (24 bytes por evento).
# Mejora 3: el rastro de tecla ignorada dice qué tecla era.
# Mejora 7: la retroiluminación superior se resuelve sin nombre fijo.
#
# Hermético: nada toca el sistema. Uso: ./test-bt-mapper-robust.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

OUT=$(ZB_TEST_TMP="$TMP" python3 - <<'PY'
import importlib.util, os, struct, types

spec = importlib.util.spec_from_file_location("mapper", "bt-keyboard-mapper.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

logs, calls, ran, sent = [], [], [], []
m.log = lambda s: logs.append(s)
m.execute = lambda a: calls.append(a)
m.send_fkey = lambda c: sent.append(c)
m.lid_closed = lambda: False
node = "/dev/input/event9"
m.ZENBOOK_NODES.add(node)


def out(name, ok):
    print(f"{name}=" + ("yes" if ok else "no"))


# --- A1: ayudante de la fila F ausente / colgado --------------------------------
def raising(exc):
    def run(*a, **k):
        raise exc
    return run

m.subprocess.run = raising(FileNotFoundError(2, "No such file or directory", "/usr/local/bin/fn-lock.py"))
m._row_init_fail = 0; logs.clear()
try:
    m.init_row_on_connect(); vivo = True
except Exception:
    vivo = False
out("fnlock_ausente_no_mata", vivo)
out("fnlock_ausente_deja_rastro", any("ERROR fila no reiniciada" in l and "No such file" in l for l in logs))

m.subprocess.run = raising(m.subprocess.TimeoutExpired(cmd="fn-lock.py", timeout=15))
m._row_init_fail = 0; logs.clear()
try:
    m.init_row_on_connect(); vivo = True
except Exception:
    vivo = False
out("fnlock_colgado_no_mata", vivo and any("no respondió en 15 s" in l for l in logs))

logs.clear(); m._row_init_fail = 2
for _ in range(12):                                # fallos acumulados 3..14: solo el 10 deja rastro
    m.init_row_on_connect()
n = sum("ERROR fila no reiniciada" in l for l in logs)
out("fnlock_rastro_moderado", n == 1 and any("10×" in l for l in logs))

m.subprocess.run = lambda *a, **k: types.SimpleNamespace(returncode=0, stdout="ok", stderr="")
logs.clear(); m.init_row_on_connect()
out("fnlock_bien_reinicia_contador", m._row_init_fail == 0 and any("fila=multimedia rc=0" in l for l in logs))


# --- M1: acciones como el usuario de sesión ------------------------------------
def fake_run(argv, **k):
    ran.append(argv)
    return types.SimpleNamespace(returncode=RC[0], stdout="", stderr="fallo simulado")

m.subprocess.run = fake_run
m.find_session_user = lambda: "tester"
m._uid_of = lambda u: 1000
RC = [0]
real_euid = os.geteuid

os.geteuid = lambda: 1000; ran.clear(); logs.clear()
r = m.run_as_session_user("true")
out("mismo_usuario_sin_sudo", ran and ran[0][0] == "bash" and r.returncode == 0 and not any("ERROR" in l for l in logs))
os.geteuid = lambda: 0; ran.clear()
m.run_as_session_user("true")
out("root_usa_sudo_u", ran and ran[0][:3] == ["sudo", "-u", "tester"] and "env" in ran[0])
os.geteuid = lambda: 4242; ran.clear()
m.run_as_session_user("true")
out("otro_usa_sudo_n", ran and ran[0][:4] == ["sudo", "-n", "-u", "tester"])
RC[0] = 1; logs.clear()
r = m.run_as_session_user("cmd-que-falla")
out("fallo_deja_rastro", r is not None and any("ERROR acción de usuario rc=1" in l for l in logs))
os.geteuid = real_euid
m.find_session_user = lambda: ""
out("sin_sesion_devuelve_none", m.run_as_session_user("true") is None)


# --- Mejora 3: rastro con la tecla ---------------------------------------------
now = [1000.0]
m.time.monotonic = lambda: now[0]
m.time.clock_gettime = lambda clk: now[0]
m._grace_until = 0.0; m._suspend_total = None; m._lid_was_closed = None
m.note_environment()
slept = 120.0
m.time.clock_gettime = lambda clk: now[0] + slept
m.note_environment()                               # despertar → ventana de gracia
calls.clear(); logs.clear()
m.handle_event(m.EV_KEY, 68, 1, node)              # F10 fantasma
out("ignorada_no_ejecuta", not calls)
out("ignorada_dice_tecla", any("IGNORADA" in l and "EV_KEY 68 KEY_F10" in l for l in logs))
calls.clear(); logs.clear()
m.handle_event(m.EV_ABS, m.ABS_MISC, 199, 0)                # suelta de tecla multimedia: nada
out("abs_suelta_no_hace_nada", not calls and not logs)


# --- Decisión única: handle_event ------------------------------------------------
now[0] += m.RESUME_GRACE + 1                       # ventana vencida
calls.clear(); logs.clear()
m.handle_event(m.EV_KEY, 68, 1, node)
out("handle_f10_ejecuta", calls == ["bt_toggle"])
calls.clear()
m.handle_event(m.EV_KEY, 68, 2, node)              # autorepetición: nada
out("autorepeticion_no_ejecuta", not calls)
calls.clear(); logs.clear()
m.handle_event(m.EV_KEY, 68, 0, node)
out("suelta_deja_rastro", not calls and any("EV_KEY 68 soltada" in l for l in logs))
m._super_down = False
m.handle_event(m.EV_KEY, 125, 1, node)             # Super abajo
m.handle_event(m.EV_ABS, m.ABS_MISC, 16, node)              # br_down con Super → KEY_F5 real
out("super_abs_traduce", sent == [63] and not calls)
m.handle_event(m.EV_KEY, 125, 0, node)             # Super arriba
out("super_soltado", m._super_down is False)
m.handle_event(m.EV_KEY, 65, 1, node)
out("f7_normal_ejecuta", calls == ["display_toggle"])
calls.clear()
m.handle_event(m.EV_KEY, 68, 1, "/dev/input/event40")   # teclado que no es el Zenbook
out("otro_teclado_ignorado", not calls)

# --- Mejora 1: lectura directa de /dev/input/eventN ----------------------------
tmp = os.environ["ZB_TEST_TMP"]
evfile = os.path.join(tmp, "event9")
with open(evfile, "wb") as f:
    f.write(m._EVENT.pack(0, 0, m.EV_SYN, 0, 0))
    f.write(m._EVENT.pack(0, 0, m.EV_KEY, 68, 1))
    f.write(m._EVENT.pack(0, 0, m.EV_SYN, 0, 0))
    f.write(m._EVENT.pack(0, 0, m.EV_KEY, 68, 0))
    f.write(b"\x01\x02\x03")                       # resto parcial: se ignora
src = m.EvdevSource(evfile)
calls.clear(); logs.clear()
for etype, code, value in src.read():
    m.handle_event(etype, code, value, node)
out("evdev_lee_y_despacha", calls == ["bt_toggle"] and any("EV_KEY 68 soltada" in l for l in logs))
out("evdev_no_bloquea_vacio", src.read() == [])
src.close()
out("evdev_cerrado_esta_muerto", src.dead() and src.read() == [])

# --- Adaptador antiguo (evtest) da lo mismo --------------------------------------
calls.clear()
m.parse_line("Event: time 1797881584.413025, type 1 (EV_KEY), code 68 (KEY_F10), value 1", node)
out("evtest_adapter_equivalente", calls == ["bt_toggle"])
calls.clear()
m.parse_line("Input driver version is 1.0.1", node)
out("evtest_basura_ignorada", not calls)

# --- Mejora 7: retroiluminación sin nombre fijo ----------------------------------
import tempfile
base = os.path.join(tmp, "backlight")
def mk(name):
    d = os.path.join(base, name); os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "brightness"), "w").close()
    return d
m.BACKLIGHT_DIR = base
m.BACKLIGHT_DEFAULT = mk("intel_backlight")
conf = os.path.join(tmp, "conf")
m.DAEMON_CONF = conf
out("backlight_por_defecto", m.resolve_backlight() == m.BACKLIGHT_DEFAULT)
edp = mk("card7-eDP-1-backlight")
out("backlight_por_conector", m.resolve_backlight() == edp)
open(conf, "w").write("battery_limit=80\nbrightness_main=/no/existe/brightness\n")
out("backlight_conf_inexistente_cae", m.resolve_backlight() == edp)
mine = mk("otro_nombre")
open(conf, "w").write("battery_limit=80\nbrightness_main=" + os.path.join(mine, "brightness") + "\n")
out("backlight_del_conf_manda", m.resolve_backlight() == mine)

# --- Red de seguridad del bucle principal ------------------------------------------
def boom():
    raise ValueError("boom")
m.note_environment = boom
def stop_sleep(s):
    raise SystemExit(0)
m.time.sleep = stop_sleep
logs.clear()
try:
    m.main()
except SystemExit:
    pass
out("bucle_supervive_excepcion", any("ERROR inesperado en el bucle" in l and "ValueError: boom" in l for l in logs))
PY
)

want() { check "$1" "yes" "$(printf '%s\n' "$OUT" | sed -n "s/^$1=//p")"; }

want "fnlock_ausente_no_mata"
want "fnlock_ausente_deja_rastro"
want "fnlock_colgado_no_mata"
want "fnlock_rastro_moderado"
want "fnlock_bien_reinicia_contador"
want "mismo_usuario_sin_sudo"
want "root_usa_sudo_u"
want "otro_usa_sudo_n"
want "fallo_deja_rastro"
want "sin_sesion_devuelve_none"
want "ignorada_no_ejecuta"
want "ignorada_dice_tecla"
want "abs_suelta_no_hace_nada"
want "handle_f10_ejecuta"
want "autorepeticion_no_ejecuta"
want "suelta_deja_rastro"
want "super_abs_traduce"
want "super_soltado"
want "f7_normal_ejecuta"
want "otro_teclado_ignorado"
want "evdev_lee_y_despacha"
want "evdev_no_bloquea_vacio"
want "evdev_cerrado_esta_muerto"
want "evtest_adapter_equivalente"
want "evtest_basura_ignorada"
want "backlight_por_defecto"
want "backlight_por_conector"
want "backlight_conf_inexistente_cae"
want "backlight_del_conf_manda"
want "bucle_supervive_excepcion"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
