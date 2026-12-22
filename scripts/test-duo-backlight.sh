#!/bin/bash
# ============================================================================
# test-duo-backlight.sh — brillo de las dos pantallas en `duo` (ronda 12, M6 + mejora 6)
#
# Dos defectos:
#   - la pantalla principal era una ruta fija (intel_backlight): si el kernel la
#     renombra, como ya hizo con la de abajo (card1-eDP-2-backlight), la
#     sincronización se rompía en silencio;
#   - el vigilante (watch-backlight) terminaba "bien" cuando inotifywait fallaba,
#     así que systemd no lo reiniciaba nunca.
# Sysfs simulado: ZB_BACKLIGHT_DIR apunta a una carpeta temporal y `sudo` es un
# doble que solo sabe hacer `tee` DENTRO de esa carpeta. Nada toca el brillo real.
# Uso: ./test-duo-backlight.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

DUO="$(pwd)/duo"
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
export T
mkdir -p "$T/bin" "$T/bl"

# sudo simulado: solo `tee <ruta dentro de $T>`; cualquier otra cosa es error.
cat > "$T/bin/sudo" <<'STUB'
#!/bin/bash
echo "sudo $*" >> "$T/sudo.log"
if [ "$1" != tee ] || [ "$#" -ne 2 ] || [ "${2#"$T"/}" = "$2" ]; then exit 9; fi
cat > "$2"
STUB
# lsusb: dice que hay teclado solo si existe $T/teclado
printf '#!/bin/sh\n[ -e "$T/teclado" ] && echo "Bus 001 Device 004: ID 0b05:1b2c ASUS"\nexit 0\n' > "$T/bin/lsusb"
# inotifywait según $T/iw.mode: falla | eventos | renombra
cat > "$T/bin/inotifywait" <<'STUB'
#!/bin/bash
echo "inotifywait $*" >> "$T/iw.log"
case "$(cat "$T/iw.mode" 2>/dev/null)" in
    eventos)      # entrega 3 cambios, uno detrás de otro, y después se cae. Antes de cada uno
                  # espera a que el bucle haya sincronizado el anterior (mirando la pantalla
                  # de abajo simulada): así no depende de la carga de la máquina.
        for v in 110 120 130; do
            echo "$v" > "$T/bl/intel_backlight/brightness"
            echo "$T/bl/intel_backlight/brightness MODIFY Modify"
            n=0
            while [ "$(cat "$T/bl/card1-eDP-2-backlight/brightness" 2>/dev/null)" != "$v" ] && [ "$n" -lt 250 ]; do
                /bin/sleep 0.02; n=$((n + 1))
            done
        done
        exit 1 ;;
    renombra)     # la 1.ª vez: la pantalla cambia de nombre justo al empezar a vigilarla
        n=$(cat "$T/iw.n" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$T/iw.n"
        if [ "$n" -eq 1 ]; then
            rm -rf "$T/bl/intel_backlight"
            mkdir -p "$T/bl/card0-eDP-1-backlight"
            echo 77 > "$T/bl/card0-eDP-1-backlight/brightness"
        fi
        exit 1 ;;
esac
exit 1
STUB
# sleep: a la N-ésima llamada (ZB_TEST_SLEEP_KILL) termina al script, como haría systemd al pararlo
cat > "$T/bin/sleep" <<'STUB'
#!/bin/bash
echo "sleep $*" >> "$T/sleep.log"
n=$(wc -l < "$T/sleep.log")
[ "$n" -ge "${ZB_TEST_SLEEP_KILL:-2}" ] && kill -TERM "$PPID"
exit 0
STUB
chmod +x "$T/bin/"*

pantalla() { mkdir -p "$T/bl/$1"; echo "$2" > "$T/bl/$1/brightness"; echo 400 > "$T/bl/$1/max_brightness"; }
hoy() {       # escenario de hoy: pantalla de abajo con nombre nuevo, principal aún intel_backlight
    rm -rf "$T/bl" "$T/conf" "$T/teclado" "$T"/{sudo,iw,sleep}.log "$T"/iw.mode "$T"/iw.n "$T/out"
    mkdir -p "$T/bl"
    pantalla asus_screenpad 300
    pantalla card1-eDP-2-backlight 51
    pantalla intel_backlight 200
}
abajo() { cat "$T/bl/card1-eDP-2-backlight/brightness" 2>/dev/null || echo "?"; }
lineas() { if [ -e "$2" ]; then wc -l < "$2"; else echo 0; fi; }
run() {       # run → código de salida de `duo <orden>` (orden en $MODO)
    ( env -u XDG_SESSION_TYPE -u DISPLAY PATH="$T/bin:/usr/bin:/bin" \
        ZB_BACKLIGHT_DIR="$T/bl" ZB_DUO_CONF="$T/conf" "$DUO" "$MODO" > "$T/out" 2>&1 ) 2>/dev/null
    echo $?
}
# resolutor: carga de `duo` solo la función que busca la pantalla principal y la ejecuta
resolutor() {
    ( export ZB_BACKLIGHT_DIR="$T/bl" ZB_DUO_CONF="$T/conf"
      eval "$(sed -n -e '/^BACKLIGHT_DIR=/p' -e '/^DUO_CONF=/p' -e '/^function main-backlight-path/,/^}/p' "$DUO")"
      main-backlight-path )
}

REAL_ANTES=$(cat /sys/class/backlight/*/brightness 2>/dev/null | tr '\n' ' ')

# --- A: la pantalla principal se busca por nombre, nunca «la primera de la lista» ---------
hoy
check "A1 hoy: intel_backlight" "$T/bl/intel_backlight/brightness" "$(resolutor)"
rm -rf "$T/bl/intel_backlight"; pantalla card0-eDP-1-backlight 90
check "A2 kernel renombrado: eDP-1 con nombre nuevo" "$T/bl/card0-eDP-1-backlight/brightness" "$(resolutor)"
hoy
printf 'battery_limit=80\nbrightness_main=%s   # nota del dueño\n' "$T/bl/intel_backlight/brightness" > "$T/conf"
check "A3 la config del demonio manda (con espacios y nota)" "$T/bl/intel_backlight/brightness" "$(resolutor)"
rm -rf "$T/bl/intel_backlight"; pantalla card0-eDP-1-backlight 90
check "A4 config vieja (ruta ya inexistente): cae al nombre nuevo" "$T/bl/card0-eDP-1-backlight/brightness" "$(resolutor)"
hoy; rm -rf "$T/bl/intel_backlight"
resolutor > "$T/out" 2>&1; rc=$?
check "A5 sin pantalla principal: fracasa" "1" "$rc"
check "A5 …y no elige la de abajo ni asus_screenpad" "" "$(cat "$T/out")"
check "A6 duo y brillo adaptativo usan la MISMA regla de búsqueda" "igual" \
    "$(diff <(sed -n '/^function main-backlight-path/,/^}/p' "$DUO") <(sed -n '/^function main-backlight-path/,/^}/p' "$(dirname "$DUO")/adaptive-brightness.sh") > /dev/null && echo igual || echo distinto)"

# --- B: sync-backlight copia el brillo de arriba en la de abajo ------------------------------
hoy; MODO=sync-backlight
check "B1 copia el brillo de arriba" "0" "$(run)"
check "B1 la de abajo queda igual (200)" "200" "$(abajo)"
check "B1 escrito en la carpeta simulada" "1" "$(grep -c "^sudo tee $T/bl/card1-eDP-2-backlight/brightness$" "$T/sudo.log")"
run > /dev/null
check "B2 mismo valor: no reescribe" "1" "$(lineas sudo "$T/sudo.log")"
: > "$T/teclado"
run > /dev/null
check "B3 con teclado físico: la de abajo a 0" "0" "$(abajo)"
rm -f "$T/teclado"
hoy; rm -rf "$T/bl/intel_backlight"
check "B4 sin pantalla principal: error" "1" "$(run)"
check "B4 …sin tocar la de abajo (antes la apagaba)" "51" "$(abajo)"
hoy; rm -f "$T/bl/intel_backlight/brightness"
check "B5 brillo de arriba ilegible: error" "1" "$(run)"
check "B5 …sin tocar la de abajo" "51" "$(abajo)"
hoy; rm -rf "$T/bl/intel_backlight"; pantalla card0-eDP-1-backlight 90
run > /dev/null
check "B6 kernel renombrado: sigue copiando" "90" "$(abajo)"

# --- C: watch-backlight ya no muere "con éxito" -----------------------------------------------
hoy; echo falla > "$T/iw.mode"; MODO=watch-backlight
ZB_TEST_SLEEP_KILL=2 run > "$T/rc"
check "C1 inotifywait falla: el bucle sigue reintentando" "2" "$(lineas iw "$T/iw.log")"
check "C1 avisa una vez, no en cada intento" "1" "$(grep -c 'ERROR (1): sin vigilar' "$T/out")"
check "C1 vigila la ruta de la carpeta simulada" "2" "$(grep -c "^inotifywait -q -m -e modify $T/bl/intel_backlight/brightness$" "$T/iw.log")"
check "C1 reintentos cada 5 s" "2" "$(grep -c '^sleep 5$' "$T/sleep.log")"
check "C1 sincronizó antes de vigilar" "200" "$(abajo)"

hoy; echo eventos > "$T/iw.mode"
ZB_TEST_SLEEP_KILL=1 run > "$T/rc"
check "C2 cada cambio recibido se sincroniza (inicial + 3 cambios = 4 escrituras)" "4" "$(lineas sudo "$T/sudo.log")"
check "C2 la de abajo termina con el último valor" "130" "$(abajo)"

hoy; echo renombra > "$T/iw.mode"
ZB_TEST_SLEEP_KILL=2 run > "$T/rc"
check "C3 1.ª vez vigila el nombre de hoy" "$T/bl/intel_backlight/brightness" "$(sed -n '1s/^inotifywait -q -m -e modify //p' "$T/iw.log")"
check "C3 tras el cambio de nombre vigila el nuevo" "$T/bl/card0-eDP-1-backlight/brightness" "$(sed -n '2s/^inotifywait -q -m -e modify //p' "$T/iw.log")"
check "C3 y sincroniza con la pantalla renombrada" "77" "$(abajo)"

hoy; echo falla > "$T/iw.mode"
ZB_TEST_SLEEP_KILL=61 run > "$T/rc"
check "C4 aviso repetido solo cada 5 min (1.º y 60.º intento)" "2" "$(grep -c 'ERROR ([0-9]*): sin vigilar' "$T/out")"

# --- D: el brillo real del equipo no se tocó en ningún momento --------------------------------
check "D brillo real intacto" "$REAL_ANTES" "$(cat /sys/class/backlight/*/brightness 2>/dev/null | tr '\n' ' ')"
check "D ninguna escritura fuera de la carpeta simulada" "0" "$(grep -c -v "^sudo tee $T/" "$T/sudo.log" 2>/dev/null || true)"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
