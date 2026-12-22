#!/bin/bash
# ============================================================================
# test-bt-mapper-ghost.sh — ventana de gracia del mapper contra la F10 fantasma
#
# Bug (ronda 11): 2-3 s después de despertar con la tapa abriéndose, el teclado
# del Zenbook suelta una F10 fantasma y el mapper apagaba el Bluetooth (journal:
# 2026-11-02 16:04:24 y 2026-12-21 14:13:04, ambos "Lid opened"+"suspend exit"
# → "EV_KEY 68 -> bt_toggle" → "block set for type bluetooth"). El filtro de
# tapa cerrada (ronda 8c) no la pilla: llega con la tapa YA abierta.
#
# Fix: ventana de gracia tras despertar (BOOTTIME−MONOTONIC salta) y tras abrir
# la tapa (transición cerrada→abierta); durante ella las teclas del Zenbook se
# ignoran y queda rastro. Además bt_toggle lee "estado=..." del script y manda
# el aviso como el usuario de sesión.
#
# Doble del reloj: nada duerme de verdad. Uso: ./test-bt-mapper-ghost.sh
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

OUT=$(python3 - <<'PY'
import importlib.util

spec = importlib.util.spec_from_file_location("mapper", "bt-keyboard-mapper.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

# --- dobles: nada toca el sistema, nada espera de verdad -----------------------
calls, logs, cmds, ran = [], [], [], []
now, slept = [1000.0], [0.0]
lid = {"closed": False}
m.execute = lambda a: calls.append(a)
m.log = lambda s: logs.append(s)
m.lid_closed = lambda: lid["closed"]
m.time.monotonic = lambda: now[0]
m.time.clock_gettime = lambda clk: now[0] + slept[0]
m.run_as_session_user = lambda c: cmds.append(c)

PRESS_F10 = "Event: time 1797881584.413025, type 1 (EV_KEY), code 68 (KEY_F10), value 1"
REL_F10 = "Event: time 1797881584.520113, type 1 (EV_KEY), code 68 (KEY_F10), value 0"
PRESS_F7 = "Event: time 1797881584.413025, type 1 (EV_KEY), code 65 (KEY_F7), value 1"
PRESS_KBD = "Event: time 1797881584.413025, type 3 (EV_ABS), code 40 (ABS_MISC), value 199"   # ABS_MISC = 0x28
node = "/dev/input/event9"
m.ZENBOOK_NODES.add(node)


def reset():
    calls.clear(); logs.clear(); cmds.clear(); ran.clear()
    m._grace_until = 0.0; m._lid_was_closed = None; m._suspend_total = None
    lid["closed"] = False; slept[0] = 0.0


def ghost_ignored():
    return any("IGNORADA" in l for l in logs)


reset(); m.note_environment()
m.parse_line(PRESS_F10, node)
print("normal_f10_ejecuta=" + ("yes" if calls == ["bt_toggle"] else "no"))
print("normal_f10_sin_rastro_fantasma=" + ("yes" if ghost_ignored() else "no"))   # se espera 'no'

reset(); m.note_environment()
slept[0] = 392.0; now[0] += 392.0          # el equipo durmió 6 min 32 s (como hoy)
m.note_environment()
m.parse_line(PRESS_F10, node)              # la F10 llega 3 s después de despertar
print("tras_despertar_f10_ignorada=" + ("yes" if not calls else "no"))
print("tras_despertar_deja_rastro=" + ("yes" if ghost_ignored() else "no"))
print("tras_despertar_log_dormido=" + ("yes" if any("392s dormido" in l for l in logs) else "no"))
now[0] += m.RESUME_GRACE + 0.5
m.parse_line(PRESS_F10, node)              # pasada la ventana, la tecla real sí vale
print("tras_ventana_f10_ejecuta=" + ("yes" if calls == ["bt_toggle"] else "no"))

reset(); m.note_environment()
slept[0] += 0.3                            # jitter de reloj: NO es un despertar
m.note_environment()
m.parse_line(PRESS_F10, node)
print("jitter_no_es_despertar=" + ("yes" if calls == ["bt_toggle"] else "no"))

reset(); lid["closed"] = True; m.note_environment()
m.parse_line(PRESS_F7, node)
print("tapa_cerrada_f7_ignorada=" + ("yes" if not calls else "no"))
print("tapa_cerrada_sin_rastro_fantasma=" + ("yes" if ghost_ignored() else "no"))   # se espera 'no'
lid["closed"] = False; m.note_environment()   # se abre la tapa (sin suspensión)
m.parse_line(PRESS_F7, node); m.parse_line(PRESS_KBD, node)
print("al_abrir_f7_ignorada=" + ("yes" if not calls else "no"))
print("al_abrir_kbd_light_ignorada=" + ("yes" if not calls else "no"))
now[0] += m.LID_GRACE + 0.5
m.parse_line(PRESS_KBD, node)
print("tras_ventana_tapa_kbd_light_ejecuta=" + ("yes" if calls == ["kbd_light"] else "no"))

reset()
m.parse_line(REL_F10, node)
print("suelta_deja_rastro=" + ("yes" if any("EV_KEY 68 soltada" in l for l in logs) else "no"))
print("suelta_no_ejecuta=" + ("yes" if not calls else "no"))

# --- bt_toggle: lee estado del script y avisa como el usuario de sesión ----------
def fake_run(cmd, capture_output=True, text=True):
    ran.append(cmd)
    return types.SimpleNamespace(stdout=STATE[0], stderr="", returncode=0)
import types
m.subprocess.run = fake_run
for st, icon, txt in (("estado=off\n", "bluetooth-offline", "Desactivado"),
                      ("estado=on\n", "bluetooth-active", "Activado"),
                      ("estado=ignorada\n", "", "")):
    STATE = [st]; logs.clear(); cmds.clear()
    m.bt_toggle()
    print(f"bt_toggle_{st.strip()[7:]}_log=" + ("yes" if f"  bluetooth: {st.strip()}" in logs else "no"))
    if icon:
        ok = len(cmds) == 1 and icon in cmds[0] and txt in cmds[0]
        print(f"bt_toggle_{st.strip()[7:]}_aviso=" + ("yes" if ok else "no"))
    else:
        print("bt_toggle_ignorada_sin_aviso=" + ("yes" if not cmds else "no"))
PY
)

want() { check "$1" "yes" "$(printf '%s\n' "$OUT" | sed -n "s/^$1=//p")"; }
want_no() { check "$1" "no" "$(printf '%s\n' "$OUT" | sed -n "s/^$1=//p")"; }

want     "normal_f10_ejecuta"
want_no  "normal_f10_sin_rastro_fantasma"
want     "tras_despertar_f10_ignorada"
want     "tras_despertar_deja_rastro"
want     "tras_despertar_log_dormido"
want     "tras_ventana_f10_ejecuta"
want     "jitter_no_es_despertar"
want     "tapa_cerrada_f7_ignorada"
want_no  "tapa_cerrada_sin_rastro_fantasma"
want     "al_abrir_f7_ignorada"
want     "al_abrir_kbd_light_ignorada"
want     "tras_ventana_tapa_kbd_light_ejecuta"
want     "suelta_deja_rastro"
want     "suelta_no_ejecuta"
want     "bt_toggle_off_log"
want     "bt_toggle_off_aviso"
want     "bt_toggle_on_log"
want     "bt_toggle_on_aviso"
want     "bt_toggle_ignorada_log"
want     "bt_toggle_ignorada_sin_aviso"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
