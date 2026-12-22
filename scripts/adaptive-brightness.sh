#!/bin/bash
# ============================================================================
# Zenbook Duo - Adaptive Brightness Controller v3
# Custom brightness adaptation based on ALS sensor calibration
#
# v3 (2026-08-28): el ajuste MANUAL del usuario MANDA.
#   - v2 reiniciaba el contador de estabilidad cuando el brillo dejaba de
#     cambiar → el auto-ajuste sobreescribía el valor del usuario en el
#     ciclo siguiente (~5s). Además MAX_PAUSE_SEC=180 limitaba la pausa.
#   - Ahora: un cambio externo de brillo se adopta como preferencia (sesgo
#     respecto a la curva de calibración) y no se escribe de nuevo hasta que
#     la luz ambiental cambie de verdad (≥RESUME_PCT relativo o ≥RESUME_ABS_MIN)
#     o pase MANUAL_HOLD_SEC (reanudación conservando el sesgo del usuario).
#   - Modo activo con histéresis + EMA: solo re-aplica si ΔALS ≥ ADAPT_PCT
#     (relativo) y pasaron ADAPT_MIN_SEC → sin oscilación por ruido del sensor.
#
# Rutas sobre-escribibles por entorno (ZB_*) para testear con sysfs simulado.
# ============================================================================

BACKLIGHT_DIR="${ZB_BACKLIGHT_DIR:-/sys/class/backlight}"
DUO_CONF="${ZB_DUO_CONF:-/etc/zenbook-duo/zenbook-duo.conf}"
IIO_DIR="${ZB_IIO_DIR:-/sys/bus/iio/devices}"

# Ronda 12 (mejora 6): la pantalla principal se busca por nombre, con el mismo
# orden que duo y el demonio: lo que diga la config del demonio (brightness_main),
# si existe; si no, el panel eDP-1 con el nombre nuevo del kernel; si no,
# intel_backlight. Nunca «la primera de la lista»: ahí vive asus_screenpad.
function main-backlight-path {     # → ruta de …/brightness de la pantalla principal
    local p="" f
    if [ -r "$DUO_CONF" ]; then
        p=$(sed -n 's#^brightness_main=\([^[:space:]]*\).*#\1#p' "$DUO_CONF" | head -1)
        if [ -n "$p" ] && [ -r "$p" ]; then echo "$p"; return 0; fi
    fi
    for f in "$BACKLIGHT_DIR"/*-eDP-1-backlight "$BACKLIGHT_DIR/intel_backlight"; do
        if [ -e "$f/brightness" ]; then echo "$f/brightness"; return 0; fi
    done
    return 1
}

# Sensor de luz: el primer dispositivo iio que exponga in_illuminance_raw
function find-als {
    local f
    for f in "$IIO_DIR"/iio:device*/in_illuminance_raw; do
        if [ -r "$f" ]; then echo "$f"; return 0; fi
    done
    return 1
}

# Rutas fijas solo si las impone el entorno (tests); si no, se buscan al arrancar
# y se vuelven a buscar en cuanto falten (M8: antes se resolvían una sola vez y,
# si el controlador tardaba en publicarlas, el servicio quedaba mudo todo el
# arranque, sin una línea de diario).
ALS_PATH="${ZB_ALS_PATH:-}"
BRIGHTNESS_PATH="${ZB_BRIGHTNESS_PATH:-}"
MAX_BRIGHTNESS="${ZB_MAX_BRIGHTNESS:-}"
STATE_FILE="/tmp/zenbook-adaptive-brightness.state"
LOG_FILE="${ZB_LOG_FILE:-/var/log/zenbook-adaptive-brightness.log}"

CHECK_INTERVAL="${ZB_CHECK_INTERVAL:-5}"
STABLE_READS="${ZB_STABLE_READS:-3}"        # ciclos con el brillo externo estable para fijar el ajuste
MANUAL_HOLD_SEC="${ZB_MANUAL_HOLD_SEC:-3600}"  # el ajuste manual manda al menos 1h
RESUME_PCT="${ZB_RESUME_PCT:-50}"           # re-adaptar con ΔALS ≥ 50% relativo a la captura
RESUME_ABS_MIN="${ZB_RESUME_ABS_MIN:-40000}"   # ...o ≥ ~40 lux absolutos (lo que sea mayor)
ADAPT_PCT="${ZB_ADAPT_PCT:-25}"             # modo activo: re-aplicar solo con ΔALS ≥ 25% relativo
ADAPT_ABS_MIN="${ZB_ADAPT_ABS_MIN:-20000}"  # ...o ≥ ~20 lux absolutos
ADAPT_MIN_SEC="${ZB_ADAPT_MIN_SEC:-60}"     # ...y con ≥60s desde la última aplicación
EMA_DEN="${ZB_EMA_DEN:-4}"                  # suavizado: smooth=(smooth*(N-1)+als)/N

# Config opcional: /etc/zenbook-duo/adaptive-brightness.conf
[ -f /etc/zenbook-duo/adaptive-brightness.conf ] && \
    . /etc/zenbook-duo/adaptive-brightness.conf

# Calibration points (ALS raw -> brightness %)
CALIBRATION=(
    "272:6"        # Oscuro: 0.3 lux -> 6%
    "109545:39"    # Artificial: 109 lux -> 39%
    "122822:62"    # Escritorio: 122 lux -> 62%
    "540319:100"   # Ventana: 540 lux -> 100%
)

# State
EXPECTED_BR=0        # último valor escrito por nosotros (o adoptado del usuario)
LAST_APPLY_ALS=0     # ALS al aplicar por última vez (referencia de histéresis)
LAST_APPLY_TS=0
SMOOTH_ALS=0
BIAS=0               # brillo_usuario - curva(als_captura); se conserva en reanudación por timeout

MODE="auto"          # auto | manual
CAPTURED_BR=0        # valor externo en observación
CAPTURE_HITS=0
OVERRIDE_ALS=0
OVERRIDE_TS=0

log_msg() {
    echo "[$(date '+%H:%M:%S')] $*" >> "$LOG_FILE"
}

# Un fallo que se repite cada ciclo no puede llenar el diario: se avisa la
# primera vez y luego cada 120 veces (≈10 min a 5 s por ciclo)
throttled() {
    [ "$1" -eq 1 ] || [ $(( $1 % 120 )) -eq 0 ]
}

warn() {     # al diario del script y también al diario del sistema
    log_msg "ERROR: $*"
    echo "adaptive-brightness: ERROR: $*" >&2
}

resolve_als() {          # 0 = hay sensor ahora (lo re-busca si el que había faltaba)
    local p
    if [ -n "$ALS_PATH" ] && [ -r "$ALS_PATH" ]; then return 0; fi
    [ -n "${ZB_ALS_PATH:-}" ] && return 1          # ruta impuesta: no se inventa otra
    p=$(find-als) || p=""
    [ -n "$p" ] || return 1
    ALS_PATH="$p"
    log_msg "sensor de luz: $p"
    return 0
}

resolve_brightness() {   # 0 = hay retroiluminación ahora (ídem)
    local p
    if [ -n "$BRIGHTNESS_PATH" ] && [ -e "$BRIGHTNESS_PATH" ]; then return 0; fi
    [ -n "${ZB_BRIGHTNESS_PATH:-}" ] && return 1
    p=$(main-backlight-path) || p=""
    [ -n "$p" ] || return 1
    BRIGHTNESS_PATH="$p"
    log_msg "retroiluminación principal: $p"
    return 0
}

ALS_MISSES=0
BR_MISSES=0
ALS_VALUE=""            # última lectura del sensor (vacía = sin sensor ahora)

# Lee el sensor en el proceso principal (no en un subshell «$(…)»: ahí los
# contadores de avisos se perderían en cada lectura). 0 = hay lectura.
read_als() {
    resolve_als || { ALS_VALUE=""; return 1; }
    ALS_VALUE=$(cat "$ALS_PATH" 2>/dev/null) || ALS_VALUE=""
    [ -n "$ALS_VALUE" ]
}

get_ambient_light() {    # lectura directa, sin buscar ni avisar (compatibilidad)
    if [ -n "$ALS_PATH" ] && [ -r "$ALS_PATH" ]; then cat "$ALS_PATH" 2>/dev/null || echo ""; else echo ""; fi
}

get_max_brightness() {
    cat "${MAX_BRIGHTNESS:-${BRIGHTNESS_PATH%/*}/max_brightness}" 2>/dev/null || echo "400"
}

get_current_brightness() {
    cat "$BRIGHTNESS_PATH" 2>/dev/null || echo "0"
}

# Curva de calibración: ALS raw -> brillo absoluto (unidades del controlador)
cal_brightness() {
    local als="$1"
    local max_br
    max_br=$(get_max_brightness)

    local prev_als=0 prev_br=0 next_als=0 next_br=0
    for cal in "${CALIBRATION[@]}"; do
        local cal_als="${cal%%:*}"
        local cal_br="${cal##*:}"
        if [ "$als" -ge "$cal_als" ] 2>/dev/null; then
            prev_als=$cal_als
            prev_br=$cal_br
        elif [ "$next_als" -eq 0 ]; then
            next_als=$cal_als
            next_br=$cal_br
        fi
    done

    local pct
    if [ "$next_als" -gt 0 ] && [ "$prev_als" -gt 0 ]; then
        local range=$((next_als - prev_als))
        local pos=$((als - prev_als))
        local br_range=$((next_br - prev_br))
        if [ "$range" -gt 0 ]; then
            pct=$((prev_br + (pos * br_range / range)))
        else
            pct=$prev_br
        fi
    elif [ "$prev_als" -gt 0 ]; then
        pct=$prev_br
    else
        pct=$next_br
    fi
    echo $((pct * max_br / 100))
}

clamp_target() {
    local target="$1"
    local max
    max=$(get_max_brightness)
    if [ "$target" -lt 1 ] 2>/dev/null; then
        target=1
    elif [ "$target" -gt "$max" ] 2>/dev/null; then
        target=$max
    fi
    echo "$target"
}

set_brightness() {
    local target="$1"
    local current
    current=$(get_current_brightness)
    local max
    max=$(get_max_brightness)

    if [ "$target" -lt 1 ]; then
        target=1
    elif [ "$target" -gt "$max" ]; then
        target=$max
    fi

    local diff=$((target - current))
    if [ "$diff" -gt 5 ] || [ "$diff" -lt -5 ]; then
        # Si la escritura falla no se anota como hecha (antes quedaba "esperado"
        # un valor que nunca llegó y el ciclo siguiente lo daba por ajuste del usuario)
        if ! echo "$target" > "$BRIGHTNESS_PATH" 2>/dev/null; then
            BR_WRITE_FAILS=$((BR_WRITE_FAILS + 1))
            if throttled "$BR_WRITE_FAILS"; then
                warn "no se pudo escribir el brillo ($target) en $BRIGHTNESS_PATH"
            fi
            return 1
        fi
        BR_WRITE_FAILS=0
        EXPECTED_BR=$target
        log_msg "Brightness: $current -> $target (ALS: ${ALS_VALUE:-?})"
    else
        EXPECTED_BR=$current
    fi
}

abs_diff() {
    local d=$(($1 - $2))
    [ "$d" -lt 0 ] && d=$((d * -1))
    echo "$d"
}

# Umbral de cambio significativo respecto a una referencia ALS
sig_threshold() {
    local rel=$(( $1 * ADAPT_PCT / 100 ))
    [ "$rel" -lt "$ADAPT_ABS_MIN" ] && rel=$ADAPT_ABS_MIN
    echo "$rel"
}

# Ronda 12 (M8): si al arrancar todavía no existe la retroiluminación (el
# servicio corre antes de que el controlador la publique), se espera en vez de
# morir: systemd lo reiniciaría cada 10 s y llenaría el diario. Aviso la 1.ª vez
# y luego cada hora.
BR_WRITE_FAILS=0
waits=0
until resolve_brightness; do
    waits=$((waits + 1))
    if [ "$waits" -eq 1 ] || [ $((waits % 120)) -eq 0 ]; then
        warn "retroiluminación principal no encontrada en $BACKLIGHT_DIR; espero a que aparezca (intento $waits)"
    fi
    sleep "${ZB_BACKLIGHT_WAIT:-30}"
done

# Inicializar
EXPECTED_BR=$(get_current_brightness)
read_als || true
SMOOTH_ALS=${ALS_VALUE:-0}
LAST_APPLY_ALS=$SMOOTH_ALS
LAST_APPLY_TS=$(date +%s)

log_msg "Adaptive brightness v3 started (initial: ALS=$SMOOTH_ALS, BR=$EXPECTED_BR, sensor=${ALS_PATH:-ausente}, pantalla=$BRIGHTNESS_PATH)"
echo "Adaptive brightness controller v3 started"

while true; do
    sleep "$CHECK_INTERVAL"

    # Si la retroiluminación desapareció (controlador recargado), volver a buscarla
    if ! resolve_brightness; then
        BR_MISSES=$((BR_MISSES + 1))
        if throttled "$BR_MISSES"; then
            warn "retroiluminación principal desaparecida ($BRIGHTNESS_PATH); buscando en $BACKLIGHT_DIR"
        fi
        continue
    fi

    if ! read_als; then
        # Sin sensor este ciclo: no se decide nada con un "0" falso
        ALS_MISSES=$((ALS_MISSES + 1))
        if throttled "$ALS_MISSES"; then
            warn "sensor de luz (in_illuminance_raw) no encontrado en $IIO_DIR; sin él el brillo no se adapta. Sigo buscando en cada ciclo"
        fi
        continue
    fi
    als=$ALS_VALUE
    case "$als" in ''|*[!0-9]*) continue ;; esac

    # Suavizado EMA del sensor (rechaza jitter de lectura)
    SMOOTH_ALS=$(( (SMOOTH_ALS * (EMA_DEN - 1) + als) / EMA_DEN ))
    current_br=$(get_current_brightness)

    # --- Cambio externo en curso: brillo distinto a lo que escribimos -------
    if [ "$current_br" -ne "$EXPECTED_BR" ]; then
        if [ "$current_br" -eq "$CAPTURED_BR" ]; then
            CAPTURE_HITS=$((CAPTURE_HITS + 1))
        else
            CAPTURED_BR=$current_br
            CAPTURE_HITS=1
        fi
        # Valor estable tras STABLE_READS ciclos = decisión del usuario
        if [ "$CAPTURE_HITS" -ge "$STABLE_READS" ]; then
            cal_now=$(cal_brightness "$SMOOTH_ALS")
            BIAS=$(( CAPTURED_BR - cal_now ))
            OVERRIDE_ALS=$SMOOTH_ALS
            OVERRIDE_TS=$(date +%s)
            EXPECTED_BR=$CAPTURED_BR
            MODE="manual"
            CAPTURE_HITS=0
            log_msg "MANUAL: adoptado BR=$EXPECTED_BR (sesgo $BIAS vs curva $cal_now, ALS=$OVERRIDE_ALS)"
        fi
        continue
    fi
    CAPTURE_HITS=0

    # --- Modo manual: respetar al usuario hasta cambio real de luz ----------
    if [ "$MODE" = "manual" ]; then
        now=$(date +%s)
        elapsed=$((now - OVERRIDE_TS))
        d_als=$(abs_diff "$SMOOTH_ALS" "$OVERRIDE_ALS")
        rel=$(( OVERRIDE_ALS * RESUME_PCT / 100 ))
        [ "$rel" -lt "$RESUME_ABS_MIN" ] && rel=$RESUME_ABS_MIN
        if [ "$d_als" -ge "$rel" ]; then
            # Cambio real de contexto lumínico → re-adaptar desde la curva
            log_msg "RESUMED (ΔALS=$d_als ≥ $rel tras ${elapsed}s; sesgo descartado)"
            MODE="auto"
            BIAS=0
            LAST_APPLY_ALS=$SMOOTH_ALS
            LAST_APPLY_TS=$now
            set_brightness "$(clamp_target "$(cal_brightness "$SMOOTH_ALS")")"
        elif [ "$elapsed" -ge "$MANUAL_HOLD_SEC" ]; then
            # Reanudación conservadora: adapta alrededor de la preferencia del usuario
            log_msg "RESUMED (timeout ${elapsed}s; se conserva sesgo $BIAS)"
            MODE="auto"
            LAST_APPLY_ALS=$SMOOTH_ALS
            LAST_APPLY_TS=$now
            set_brightness "$(clamp_target "$(( $(cal_brightness "$SMOOTH_ALS") + BIAS ))")"
        fi
        continue
    fi

    # --- Modo auto: aplicar solo con cambio ambiental significativo ---------
    now=$(date +%s)
    d_apply=$(abs_diff "$SMOOTH_ALS" "$LAST_APPLY_ALS")
    thr=$(sig_threshold "$LAST_APPLY_ALS")
    if [ "$d_apply" -ge "$thr" ] && [ $((now - LAST_APPLY_TS)) -ge "$ADAPT_MIN_SEC" ]; then
        target=$(clamp_target "$(( $(cal_brightness "$SMOOTH_ALS") + BIAS ))")
        set_brightness "$target"
        LAST_APPLY_ALS=$SMOOTH_ALS
        LAST_APPLY_TS=$now
    fi
done
