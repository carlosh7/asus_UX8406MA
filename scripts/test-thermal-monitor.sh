#!/bin/bash
# ============================================================================
# test-thermal-monitor.sh — el vigilante térmico cuando su sensor no está (ronda 12, M8)
#                             y cuando la temperatura va a saltos (ronda 12, N22)
#
# Antes buscaba la zona de temperatura y el perfil de la plataforma UNA vez, al
# arrancar. Si el controlador tardaba en aparecer, el servicio daba vueltas
# mudas: sin leer temperatura y sin una sola línea de diario.
# Y decidía sobre la lectura del instante: con carga ligera a rachas (62 ↔ 96 °C
# entre una lectura y la siguiente) el perfil cambiaba cada 30-40 s. Ahora decide
# sobre la media de 5 lecturas y exige que se sostenga (casos 6 a 9).
# Sysfs simulado (ZB_THERMAL_DIR, ZB_HWMON_DIR, ZB_PLATFORM_DIR) y un sudo
# doble que solo sabe hacer «tee» DENTRO de la carpeta temporal.
# Uso: ./test-thermal-monitor.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/thermal-monitor.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

T="$(mktemp -d)"
PID=0
FEED=0        # el alimentador de lecturas a rachas del caso 6
export T
parar() {     # nunca «kill 0»: mataría al grupo entero
    [ "$PID" -gt 0 ] && kill "$PID" 2>/dev/null; wait "$PID" 2>/dev/null; PID=0
    [ "$FEED" -gt 0 ] && kill "$FEED" 2>/dev/null; wait "$FEED" 2>/dev/null; FEED=0
}
trap 'parar; rm -rf "$T"' EXIT

mkdir -p "$T/bin" "$T/thermal" "$T/hwmon" "$T/platform/asus-nb-wmi/platform-profile"
cat > "$T/bin/sudo" <<'STUB'
#!/bin/bash
echo "sudo $*" >> "$T/sudo.log"
[ -e "$T/sudo.falla" ] && exit 1
if [ "$1" != -n ] || [ "$2" != tee ] || [ "${3#"$T"/}" = "$3" ]; then exit 9; fi
cat > "$3"
STUB
chmod +x "$T/bin/sudo"

PERFIL="$T/platform/asus-nb-wmi/platform-profile/platform-profile-balanced/profile"
sensor() { mkdir -p "$T/thermal/thermal_zone3"; echo x86_pkg_temp > "$T/thermal/thermal_zone3/type"; echo "$1" > "$T/thermal/thermal_zone3/temp"; }
perfil() { mkdir -p "$(dirname "$PERFIL")"; echo "$1" > "$PERFIL"; }
nuevo() {       # todo ausente, como un arranque en que los controladores aún no aparecen
    parar
    rm -rf "$T/thermal" "$T/hwmon" "$T/platform" "$T/log" "$T/out" "$T"/sudo.*
    mkdir -p "$T/thermal" "$T/hwmon" "$T/platform/asus-nb-wmi/platform-profile"
}
arranca() {
    env PATH="$T/bin:/usr/bin:/bin" ZB_THERMAL_DIR="$T/thermal" ZB_HWMON_DIR="$T/hwmon" \
        ZB_PLATFORM_DIR="$T/platform/asus-nb-wmi" ZB_THERMAL_LOG="$T/log" \
        ZB_THERMAL_INTERVAL=0.05 ZB_THERMAL_MIN_CHANGE=1 "$@" bash "$SCRIPT" > "$T/out" 2>&1 &
    PID=$!
}
espera() {      # espera <patrón> <archivo> [segundos] → sí/no
    local i
    for i in $(seq 1 $((${3:-6} * 20))); do
        [ -e "$2" ] && grep -q -- "$1" "$2" && { echo sí; return; }
        sleep 0.05
    done
    echo no
}
cuenta() { if [ -e "$2" ]; then grep -c -- "$1" "$2"; else echo 0; fi; }
vivo() { kill -0 "$PID" 2>/dev/null && echo sí || echo no; }

# --- 1: caso normal — caliente → performance; luego enfriando baja escalón a escalón -------
nuevo; perfil balanced; sensor 85000
arranca
check "1 caliente: pasa a performance" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"
check "1 el perfil queda escrito en sysfs" "performance" "$(cat "$PERFIL")"
check "1 arrancó sin errores" "0" "$(cuenta 'ERROR' "$T/log")"
sleep 1.1; sensor 40000
check "1 tibio: baja a balanced" "sí" "$(espera 'Profile: performance -> balanced' "$T/log")"
sleep 1.1; sensor 36000
check "1 fresco: baja a quiet" "sí" "$(espera 'Profile: balanced -> quiet' "$T/log")"

# --- 2: el sensor de temperatura aparece tarde -------------------------------------------------
nuevo; perfil balanced
arranca
check "2 arranca sin morir" "sí" "$(espera 'Thermal Monitor v5' "$T/out")"
check "2 el rótulo dice que el sensor no está" "sí" "$(grep -q 'CPU zone: (no encontrado aún)' "$T/out" && echo sí || echo no)"
check "2 avisa en el diario (antes: ni una línea)" "sí" "$(espera 'ERROR: sensor de temperatura no encontrado' "$T/log")"
sleep 0.6
check "2 el aviso no se repite cada ciclo" "1" "$(cuenta 'sensor de temperatura no encontrado' "$T/log")"
sensor 85000
check "2 al aparecer el sensor se pone a trabajar" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"

# --- 3: el perfil de la plataforma aparece tarde -----------------------------------------------
nuevo; sensor 85000
arranca
check "3 avisa de que no puede fijar el perfil" "sí" "$(espera 'ERROR: no se puede fijar el perfil térmico (balanced -> performance)' "$T/log")"
sleep 0.6
check "3 el aviso no se repite cada ciclo" "1" "$(cuenta 'no se puede fijar el perfil' "$T/log")"
perfil balanced
check "3 al aparecer el perfil, lo cambia" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"

# --- 3b: dos cambios seguidos → el 2.º espera el tiempo mínimo y entonces se aplica solo --------
nuevo; perfil balanced; sensor 85000
arranca ZB_THERMAL_MIN_CHANGE=2
check "3b primer cambio: inmediato" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"
sensor 70000          # quiere bajar a balanced, pero acaba de cambiar hace un instante
check "3b segundo cambio: respeta el tiempo mínimo" "no" "$(espera 'Profile: performance -> balanced' "$T/log" 1)"
check "3b …y lo aplica al cumplirse, sin esperar otro cambio de temperatura (antes nunca)" "sí" "$(espera 'Profile: performance -> balanced' "$T/log" 6)"

# --- 4: el sistema no deja escribir el perfil --------------------------------------------------
nuevo; perfil balanced; sensor 85000; : > "$T/sudo.falla"
arranca
check "4 avisa de la escritura fallida" "sí" "$(espera 'ERROR: no se pudo escribir el perfil performance' "$T/log")"
sleep 0.6
check "4 el aviso no se repite cada ciclo" "1" "$(cuenta 'no se pudo escribir el perfil' "$T/log")"
check "4 no anota un cambio que no ocurrió" "0" "$(cuenta 'Profile: balanced -> performance' "$T/log")"
check "4 y sigue vivo" "sí" "$(vivo)"

# --- 5: zona de temperatura con el otro nombre que también vale (TCPU) -------------------------
nuevo; perfil balanced
mkdir -p "$T/thermal/thermal_zone0"; echo TCPU > "$T/thermal/thermal_zone0/type"; echo 90000 > "$T/thermal/thermal_zone0/temp"
arranca
check "5 TCPU también sirve" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"

# --- 6: carga a rachas — la lectura salta por encima y por debajo del umbral, el perfil ni se inmuta ----
# Es lo que hace la máquina con carga ligera (62 ↔ 96 °C entre una lectura y la
# siguiente). Decidiendo lectura a lectura, cada lectura alta la subía a
# performance y cada baja la devolvía: 10 cambios entre las 19:16 y las 19:23 del
# 21-dic (105 en los 74 primeros minutos tras el reinicio).
nuevo; perfil balanced; sensor 60000
cat > "$T/racha.sh" <<'RACHA'
#!/bin/bash
# alterna la lectura entre 60 y 86 °C más rápido de lo que el monitor lee
n=0
while :; do
    echo 86000 > "$T/thermal/thermal_zone3/temp"; n=$((n + 1)); echo "$n" > "$T/rachas"; sleep 0.037
    echo 60000 > "$T/thermal/thermal_zone3/temp"; n=$((n + 1)); echo "$n" > "$T/rachas"; sleep 0.037
done
RACHA
bash "$T/racha.sh" &
FEED=$!
arranca
sleep 3
check "6 la lectura estuvo saltando de verdad (≥ 40 saltos)" "sí" "$([ "$(cat "$T/rachas" 2>/dev/null || echo 0)" -ge 40 ] && echo sí || echo no)"
check "6 lectura a rachas: el perfil no cambia nunca" "0" "$(cuenta 'Profile: .* -> ' "$T/log")"
check "6 y el perfil sigue donde estaba" "balanced" "$(cat "$PERFIL")"
check "6 sin errores" "0" "$(cuenta 'ERROR' "$T/log")"

# --- 7: un pico corto no sube; el calor sostenido sí ------------------------------------------
# (ciclo de 0,2 s: la media de 5 lecturas abarca 1 s, cómodo de contar)
nuevo; perfil balanced; sensor 70000
arranca ZB_THERMAL_INTERVAL=0.2
sleep 1.2                       # la ventana ya es todo 70 °C
sensor 84000; sleep 0.5; sensor 70000     # 84 °C durante 2 o 3 lecturas: no llega a la media
sleep 1
check "7 pico de 84 °C de unas pocas lecturas: no sube" "0" "$(cuenta 'Profile: .* -> ' "$T/log")"
sensor 92000
check "7 calor sostenido: sube a performance" "sí" "$(espera 'Profile: balanced -> performance' "$T/log")"
check "7 y anota la media con la que decidió" "sí" "$(grep -q 'media 9[0-9]°C, lectura 92°C' "$T/log" && echo sí || echo no)"

# --- 8: tras subir, una pausa corta no lo baja; el frío sostenido sí ---------------------------
nuevo; perfil performance; sensor 90000
arranca
sleep 0.8
sensor 68000; sleep 0.7; sensor 90000      # 68 °C unas 10 lecturas: pide bajar, pero no 60 s
sleep 0.8
check "8 pausa corta (menos de la permanencia): sigue en performance" "0" "$(cuenta 'Profile: .* -> ' "$T/log")"
sensor 68000
check "8 frío sostenido: baja a balanced" "sí" "$(espera 'Profile: performance -> balanced' "$T/log")"

# --- 9: histéresis — en performance no es «frío» hasta caer 10 °C bajo el umbral ---------------
# (con 5 °C volvía a cruzar arriba y abajo con carga moderada, 76 ↔ 84 °C)
nuevo; perfil performance; sensor 75000
arranca
sleep 1.2
check "9 a 75 °C sigue en performance" "0" "$(cuenta 'Profile: .* -> ' "$T/log")"
sensor 71000
sleep 1.0
check "9 a 71 °C tampoco se baja enseguida (exige sostenerse)" "0" "$(cuenta 'Profile: .* -> ' "$T/log")"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
