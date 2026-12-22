#!/bin/bash
# ============================================================================
# test-nightlight-session.sh — ¿a qué sesión aplica la luz nocturna? (ronda 12, B1)
#
# Bug: al arrancar, la primera sesión de asiento es la pantalla de login
# (gdm-greeter) y el servicio configuraba esa en vez de la del dueño.
# Stubs por PATH: loginctl (sesiones), sudo (ejecuta tal cual), gsettings,
# pgrep, sleep. Nada toca GNOME real.
# Uso: ./test-nightlight-session.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/nightlight.sh"
ME=$(id -un)
MYUID=$(id -u)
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
mkdir -p "$T/bin"
export T

# loginctl: sesiones desde $T/sessions; tipo y nombre desde $T/type.<id> y
# $T/name.<id>. Con $T/tarde, la sesión del dueño solo aparece a partir del
# segundo sondeo (como cuando entra un poco después del arranque).
cat > "$T/bin/loginctl" <<'STUB'
#!/bin/bash
if [ "$1" = list-sessions ]; then
    if [ -e "$T/tarde" ]; then
        echo 9 >> "$T/sondeos"; rm -f "$T/tarde"; grep -v "^1 " "$T/sessions"
    else
        cat "$T/sessions"
    fi
    exit 0
fi
case "$*" in
    *" -p Type "*) cat "$T/type.$2" ;;
    *" -p Name "*) cat "$T/name.$2" ;;
esac
STUB
# sudo simulado: quita "-u usuario", aplica las VAR=valor que preceden al comando
# (como hace sudo real) y ejecuta el resto. Nunca ejecuta nada con privilegios.
printf '#!/bin/bash\n[ "$1" = -u ] && shift 2\nwhile [[ "$1" == *=* ]]; do export "$1"; shift; done\nexec "$@"\n' > "$T/bin/sudo"
# gsettings: deja rastro de a qué sesión fue (runtime del usuario) y de la orden
printf '#!/bin/bash\necho "gsettings: $XDG_RUNTIME_DIR $*" >> %s/gs.log\n' "$T" > "$T/bin/gsettings"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"          # sin redshift en marcha
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
chmod +x "$T/bin/"*

sessions() {   # sessions saludo|usuario|ambos
    : > "$T/sessions"
    rm -f "$T"/type.* "$T"/name.* "$T"/gs.log "$T"/sondeos "$T"/tarde "$T"/out
    if [ "$1" = saludo ] || [ "$1" = ambos ]; then
        echo "7 129 gdm seat0" >> "$T/sessions"; echo wayland > "$T/type.7"; echo gdm > "$T/name.7"
    fi
    if [ "$1" = usuario ] || [ "$1" = ambos ]; then
        echo "1 $MYUID $ME seat0" >> "$T/sessions"; echo wayland > "$T/type.1"; echo "$ME" > "$T/name.1"
    fi
}
run() {   # run [VAR=valor…] → código de salida del script en modo $MODE
    env -u XDG_SESSION_TYPE PATH="$T/bin:/usr/bin:/bin" "$@" bash "$SCRIPT" "${MODE:-auto}" > "$T/out" 2>&1
    echo "$?"
}
gs() { grep -c -- "$1" "$T/gs.log" 2>/dev/null || true; }
gsn() { if [ -e "$T/gs.log" ]; then grep -c -- "$1" "$T/gs.log"; else echo 0; fi; }

# --- 1: solo hay pantalla de login → nada que hacer, sin error y sin tocar a gdm -------
sessions saludo; MODE=auto rc=$(run)
check "1 solo saludo: código 0" "0" "$rc"
check "1 solo saludo: lo dice" "yes" "$(grep -q 'Sin sesión gráfica' "$T/out" && echo yes || echo no)"
check "1 solo saludo: no toca gsettings" "0" "$(gsn .)"

# --- 2: saludo y dueño a la vez → aplica en la sesión del dueño, no en la del saludo ----
sessions ambos; MODE=auto rc=$(run)
check "2 código 0" "0" "$rc"
check "2 enciende la luz nocturna" "1" "$(gsn 'night-light-enabled true')"
check "2 con la temperatura" "yes" "$(grep -q 'night-light-temperature' "$T/gs.log" && echo yes || echo no)"
check "2 aplica en la sesión del dueño" "yes" "$(grep -q "gsettings: /run/user/$MYUID " "$T/gs.log" && echo yes || echo no)"
check "2 no aplica en la del saludo" "0" "$(gsn 'gsettings: /run/user/129 ')"

# --- 3: al arrancar con NL_WAIT: el dueño entra al poco → espera y aplica ------------------
sessions saludo
echo "1 $MYUID $ME seat0" >> "$T/sessions"; echo wayland > "$T/type.1"; echo "$ME" > "$T/name.1"; : > "$T/tarde"
MODE=auto rc=$(run NL_WAIT=9)
check "3 espera al dueño y aplica" "1" "$(gsn 'night-light-enabled true')"
check "3 código 0" "0" "$rc"

# --- 4: con NL_WAIT pero el dueño nunca entra → se rinde sin error -------------------------
sessions saludo; MODE=auto rc=$(run NL_WAIT=6)
check "4 nadie entra: código 0" "0" "$rc"
check "4 nadie entra: no toca a nadie" "0" "$(gsn .)"
check "4 nadie entra: lo dice" "yes" "$(grep -q 'Sin sesión gráfica' "$T/out" && echo yes || echo no)"

# --- 5: toggle (tecla F11, lo lanza el mapper como el dueño) sigue funcionando --------------
# gsettings responde "true" al get → el toggle apaga
printf '#!/bin/bash\necho "gsettings: $XDG_RUNTIME_DIR $*" >> %s/gs.log\ncase "$*" in *" night-light-enabled") echo true ;; esac\n' "$T" > "$T/bin/gsettings"
chmod +x "$T/bin/gsettings"
sessions usuario; MODE=toggle rc=$(run)
check "5 toggle consulta el estado" "1" "$(gsn 'night-light-enabled$')"
check "5 toggle con estado true apaga" "1" "$(gsn 'night-light-enabled false')"
check "5 toggle código 0" "0" "$rc"
sessions usuario; MODE=status rc=$(run)
check "5 status lee el estado" "yes" "$(grep -q 'Night light: true' "$T/out" && echo yes || echo no)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
