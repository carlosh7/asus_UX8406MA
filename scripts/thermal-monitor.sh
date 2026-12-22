#!/bin/bash
# ============================================================================
# Zenbook Duo Linux - Thermal Monitor v5 (Calibrated)
# Calibrated with real stress test data for Intel Core Ultra 9 185H
# ============================================================================
#
# STRESS TEST RESULTS (30s @ 100% CPU, 22 cores):
# ┌──────────┬───────────┬──────────────┬──────────────┐
# │ Profile  │ Idle Temp │ Stress Temp  │ Fan Range    │
# ├──────────┼───────────┼──────────────┼──────────────┤
# │ quiet    │ 64-91°C   │ 95-97°C      │ 2900-4900    │
# │ balanced │ 65-76°C   │ 95-97°C      │ 3400-5100    │
# │ perform. │ 63-65°C   │ 99-101°C*    │ 3600-7900    │
# └──────────┴───────────┴──────────────┴──────────────┘
# * = thermal throttling
#
# CALIBRATION TARGETS:
# - quiet:     Keep below 70°C idle, below 80°C light load
# - balanced:  Keep below 85°C moderate load
# - performance: Maximum cooling (allow up to 95°C before throttle)
#
# SE DECIDE SOBRE LA MEDIA, NO SOBRE LA LECTURA DEL INSTANTE (ronda 12, N22):
# con carga ligera a rachas la temperatura salta 20-30°C entre una lectura y la
# siguiente (62 ↔ 96°C en 3 s) y los umbrales de abajo caen en medio de ese salto.
# Decidiendo lectura a lectura, el perfil cambiaba cada 30-40 s mientras había
# rachas (274 cambios en un día; 105 en los 74 primeros minutos tras un reinicio)
# y el ventilador iba de 3.700 a 6.000 rpm y otra vez abajo. Ahora se decide
# sobre la media de las últimas SAMPLES lecturas, un cambio exige que la media se
# mantenga fuera de banda unos ciclos y hay un tiempo mínimo entre cambios.
#
# ============================================================================

# Rutas sobre-escribibles por entorno (ZB_*) para testear con sysfs simulado.
LOG_FILE="${ZB_THERMAL_LOG:-/var/log/zenbook-thermal.log}"
CHECK_INTERVAL="${ZB_THERMAL_INTERVAL:-3}"
MAX_LOG_LINES=2000

# --- Calibrated Thresholds (based on real stress tests) ----------------------
#
# TRANSITION UP (heating):
PERF_TEMP=82000     # 82°C → performance (before throttle at ~100°C)
BAL_TEMP=68000      # 68°C → balanced (moderate load begins)
#
# TRANSITION DOWN (cooling with hysteresis):
# Must drop below threshold MINUS hysteresis to transition down
# La media también se mueve varios grados con carga moderada (76 ↔ 84°C): con los
# 5°C de antes volvía a cruzar arriba y abajo (ronda 12, N22)
HYSTERESIS=10000     # 10°C hysteresis
#
# --- Suavizado y permanencia (ronda 12, N22) -----------------------------------
# La decisión se toma sobre la MEDIA de las últimas SAMPLES lecturas (15 s a 3 s
# por ciclo), nunca sobre una lectura aislada.
SAMPLES="${ZB_THERMAL_SAMPLES:-5}"
case "$SAMPLES" in ''|*[!0-9]*) SAMPLES=5 ;; esac     # una media sin lecturas no existe
[ "$SAMPLES" -ge 1 ] || SAMPLES=1
# Un cambio solo se aplica si la media lleva N ciclos seguidos pidiéndolo; una
# lectura que devuelva la media a la banda reinicia la cuenta. Subir no puede
# esperar (carga pesada) y bajar sí (un vaivén no).
UP_HOLD="${ZB_THERMAL_UP_HOLD:-3}"           # 3 ciclos = 9 s para subir de perfil
DOWN_HOLD="${ZB_THERMAL_DOWN_HOLD:-20}"      # 20 ciclos = 60 s para bajar
#
# MINIMUM TIME BETWEEN CHANGES
MIN_CHANGE_INTERVAL="${ZB_THERMAL_MIN_CHANGE:-60}"  # 60 seconds

# --- State -------------------------------------------------------------------

CURRENT_PROFILE="balanced"
LAST_PROFILE_CHANGE=0
MISSES=0             # ciclos seguidos sin sensor de temperatura
PROFILE_FAILS=0      # intentos seguidos sin poder fijar el perfil
HISTORIAL=""         # últimas lecturas (la más vieja primero): la media móvil
SUMA=0               # suma de esas lecturas
N_HIST=0             # cuántas hay (como máximo SAMPLES)
CANDIDATO=""         # perfil al que la media lleva CAND_CICLOS ciclos apuntando
CAND_CICLOS=0
MEDIA=0              # la media de este ciclo: es la que decide

# --- Dynamic Path Resolution ------------------------------------------------
# Ronda 12 (M8): antes estas rutas se buscaban UNA vez, al arrancar. Si el
# controlador térmico tardaba en aparecer, el servicio se pasaba todo el
# arranque sin leer temperatura y sin escribir una sola línea de diario. Ahora
# se vuelven a buscar en cuanto falte (resolve_paths, en cada ciclo).

THERMAL_DIR="${ZB_THERMAL_DIR:-/sys/class/thermal}"
HWMON_DIR="${ZB_HWMON_DIR:-/sys/class/hwmon}"
PLATFORM_DIR="${ZB_PLATFORM_DIR:-/sys/devices/platform/asus-nb-wmi}"

warn() {     # un fallo va al diario del script y también al diario del sistema
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: $*" >> "$LOG_FILE"
    echo "thermal-monitor: ERROR: $*" >&2
}

# Un fallo que se repite cada ciclo no puede llenar el diario: se avisa la
# primera vez y luego cada 600 veces (≈30 min a 3 s por ciclo)
throttled() {
    [ "$1" -eq 1 ] || [ $(( $1 % 600 )) -eq 0 ]
}

resolve_cpu_zone() {
    for zone in "$THERMAL_DIR"/thermal_zone*/type; do
        if [ "$(cat "$zone" 2>/dev/null)" = "x86_pkg_temp" ]; then
            echo "$(dirname "$zone")/temp"
            return
        fi
    done
    for zone in "$THERMAL_DIR"/thermal_zone*/type; do
        if [ "$(cat "$zone" 2>/dev/null)" = "TCPU" ]; then
            echo "$(dirname "$zone")/temp"
            return
        fi
    done
    echo ""
}

resolve_fan_path() {
    for hwmon in "$HWMON_DIR"/hwmon*/name; do
        if [ "$(cat "$hwmon" 2>/dev/null)" = "asus" ]; then
            local dir; dir=$(dirname "$hwmon")
            if [ -f "$dir/fan1_input" ]; then
                echo "$dir/fan1_input"
                return
            fi
        fi
    done
    echo ""
}

resolve_platform_profile() {
    for path in "$PLATFORM_DIR"/platform-profile/platform-profile-*/profile; do
        if [ -f "$path" ]; then
            echo "$path"
            return
        fi
    done
    echo ""
}

resolve_paths() {      # re-busca solo lo que falte (o haya desaparecido)
    if [ -z "$CPU_ZONE" ] || [ ! -f "$CPU_ZONE" ]; then CPU_ZONE=$(resolve_cpu_zone); fi
    if [ -z "$FAN_SPEED" ] || [ ! -f "$FAN_SPEED" ]; then FAN_SPEED=$(resolve_fan_path); fi
    if [ -z "$PLATFORM_PROFILE" ] || [ ! -f "$PLATFORM_PROFILE" ]; then PLATFORM_PROFILE=$(resolve_platform_profile); fi
}

CPU_ZONE=$(resolve_cpu_zone)
FAN_SPEED=$(resolve_fan_path)
PLATFORM_PROFILE=$(resolve_platform_profile)

# --- Functions ---------------------------------------------------------------

get_cpu_temp() {
    if [ -n "$CPU_ZONE" ] && [ -f "$CPU_ZONE" ]; then
        cat "$CPU_ZONE" 2>/dev/null || echo "0"
    else
        echo "0"
    fi
}

get_fan_speed() {
    if [ -n "$FAN_SPEED" ] && [ -f "$FAN_SPEED" ]; then
        cat "$FAN_SPEED" 2>/dev/null || echo "0"
    else
        echo "0"
    fi
}

get_current_profile() {
    if [ -n "$PLATFORM_PROFILE" ] && [ -f "$PLATFORM_PROFILE" ]; then
        cat "$PLATFORM_PROFILE" 2>/dev/null || echo "balanced"
    else
        echo "balanced"
    fi
}

get_target_profile() {
    local temp="$1"
    local current="$2"

    case "$current" in
        quiet)
            # PERF primero: con BAL antes, quiet→performance (82>68) era
            # inalcanzable y el enfriado máximo se retrasaba 30s (ronda 6)
            if [ "$temp" -ge "$PERF_TEMP" ]; then
                echo "performance"
            elif [ "$temp" -ge "$BAL_TEMP" ]; then
                echo "balanced"
            else
                echo "quiet"
            fi
            ;;
        balanced)
            if [ "$temp" -ge "$PERF_TEMP" ]; then
                echo "performance"
            elif [ "$temp" -lt "$((BAL_TEMP - HYSTERESIS))" ]; then
                echo "quiet"
            else
                echo "balanced"
            fi
            ;;
        performance)
            if [ "$temp" -lt "$((PERF_TEMP - HYSTERESIS))" ]; then
                echo "balanced"
            else
                echo "performance"
            fi
            ;;
        *)
            echo "balanced"
            ;;
    esac
}

registrar_temp() {     # apunta la lectura y deja en MEDIA la media de las últimas SAMPLES
                       # (sin «echo» ni «$()»: eso iría en un subshell y el historial no crecería)
    local viejo
    HISTORIAL="${HISTORIAL:+$HISTORIAL }$1"
    SUMA=$((SUMA + $1)); N_HIST=$((N_HIST + 1))
    if [ "$N_HIST" -gt "$SAMPLES" ]; then
        viejo="${HISTORIAL%% *}"
        HISTORIAL="${HISTORIAL#* }"
        SUMA=$((SUMA - viejo)); N_HIST=$((N_HIST - 1))
    fi
    MEDIA=$((SUMA / N_HIST))
}

rango() {              # ordena los perfiles: 0 el más ahorrador, 2 el más potente
    case "$1" in
        quiet) echo 0 ;;
        balanced) echo 1 ;;
        *) echo 2 ;;
    esac
}

set_profile() {
    local new_profile="$1"
    local now; now=$(date +%s)

    local elapsed=$((now - LAST_PROFILE_CHANGE))
    if [ "$elapsed" -lt "$MIN_CHANGE_INTERVAL" ]; then
        return 1      # demasiado pronto: el bucle lo deja pendiente y reintenta
    fi

    if [ "$new_profile" != "$CURRENT_PROFILE" ]; then
        # El perfil puede aparecer más tarde que el arranque: se vuelve a buscar
        if [ -z "$PLATFORM_PROFILE" ] || [ ! -f "$PLATFORM_PROFILE" ]; then
            resolve_paths
        fi
        if [ -z "$PLATFORM_PROFILE" ] || [ ! -f "$PLATFORM_PROFILE" ]; then
            PROFILE_FAILS=$((PROFILE_FAILS + 1))
            if [ "$PROFILE_FAILS" -eq 1 ] || [ $((PROFILE_FAILS % 20)) -eq 0 ]; then
                warn "no se puede fijar el perfil térmico ($CURRENT_PROFILE -> $new_profile): nada en $PLATFORM_DIR/platform-profile"
            fi
            return 1
        fi
        if echo "$new_profile" | sudo -n tee "$PLATFORM_PROFILE" >/dev/null 2>&1; then
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Profile: $CURRENT_PROFILE -> $new_profile (media $(($MEDIA/1000))°C, lectura $(($TEMP/1000))°C)" >> "$LOG_FILE"
            CURRENT_PROFILE="$new_profile"
            LAST_PROFILE_CHANGE=$now
            PROFILE_FAILS=0
        else
            PROFILE_FAILS=$((PROFILE_FAILS + 1))
            if [ "$PROFILE_FAILS" -eq 1 ] || [ $((PROFILE_FAILS % 20)) -eq 0 ]; then
                warn "no se pudo escribir el perfil $new_profile en $PLATFORM_PROFILE (sin sudo sin contraseña o archivo rechazado)"
            fi
            return 1
        fi
    fi
}

rotate_log() {
    if [ -f "$LOG_FILE" ]; then
        local lines; lines=$(wc -l < "$LOG_FILE")
        if [ "$lines" -gt "$MAX_LOG_LINES" ]; then
            tail -n $((MAX_LOG_LINES / 2)) "$LOG_FILE" > "${LOG_FILE}.tmp"
            mv "${LOG_FILE}.tmp" "$LOG_FILE"
            echo "[$(date '+%Y-%m-%d %H:%M:%S')] Log rotated ($lines -> $((MAX_LOG_LINES / 2)) lines)" >> "$LOG_FILE"
        fi
    fi
}

# --- Main Loop ---------------------------------------------------------------

presente() { if [ -n "$1" ]; then echo "$1"; else echo "(no encontrado aún)"; fi; }
echo "Zenbook Duo Thermal Monitor v5 (Calibrated)"
echo "  CPU zone: $(presente "$CPU_ZONE")"
echo "  Fan: $(presente "$FAN_SPEED")"
echo "  Platform profile: $(presente "$PLATFORM_PROFILE")"
echo "  Thresholds: quiet<$(($BAL_TEMP/1000))°C balanced<$(($PERF_TEMP/1000))°C performance>=$(($PERF_TEMP/1000))°C"
echo "  Hysteresis: $(($HYSTERESIS/1000))°C"
case "$CHECK_INTERVAL" in [0-9]*) VENTANA=" ($((SAMPLES * CHECK_INTERVAL)) s)" ;; *) VENTANA="" ;; esac
echo "  Decisión sobre la media de $SAMPLES lecturas$VENTANA · permanencia: subir $UP_HOLD ciclos, bajar $DOWN_HOLD ciclos · mínimo entre cambios: ${MIN_CHANGE_INTERVAL} s"
echo ""

CURRENT_PROFILE=$(get_current_profile)
COUNTER=0

while true; do
    resolve_paths          # lo que falte (o aparezca tarde) se vuelve a buscar
    TEMP=$(get_cpu_temp)
    FAN=$(get_fan_speed)

    # Ronda 12 (M8): sin sensor no se decide nada — y ahora sí se deja dicho,
    # en vez de pasar el arranque entero mudo
    case "$TEMP" in ''|*[!0-9]*) TEMP=0 ;; esac
    if [ "$TEMP" -eq 0 ]; then
        MISSES=$((MISSES + 1))
        if throttled "$MISSES"; then
            warn "sensor de temperatura no encontrado en $THERMAL_DIR (sigo buscando en cada ciclo)"
        fi
        sleep "$CHECK_INTERVAL"
        continue
    fi
    MISSES=0

    registrar_temp "$TEMP"
    if [ "$N_HIST" -lt "$SAMPLES" ]; then
        # ventana incompleta (arranque o reinicio): con 2 o 3 lecturas no hay media
        # y un arranque en caliente subiría el perfil sin haberlo decidido
        sleep "$CHECK_INTERVAL"
        continue
    fi
    TARGET=$(get_target_profile "$MEDIA" "$CURRENT_PROFILE")

    if [ "$TARGET" = "$CURRENT_PROFILE" ]; then
        CANDIDATO=""; CAND_CICLOS=0      # la media ya no pide ningún cambio
    else
        if [ "$TARGET" = "$CANDIDATO" ]; then
            CAND_CICLOS=$((CAND_CICLOS + 1))
        else
            CANDIDATO="$TARGET"; CAND_CICLOS=1
        fi
        if [ "$(rango "$TARGET")" -gt "$(rango "$CURRENT_PROFILE")" ]; then
            HOLD="$UP_HOLD"
        else
            HOLD="$DOWN_HOLD"
        fi
        # Solo se aplica cuando la media lleva HOLD ciclos seguidos pidiéndolo. Un
        # cambio que no se pudo aplicar (todavía es pronto, el perfil no ha
        # aparecido o no dejó escribir) se reintenta en cada ciclo mientras la
        # media siga pidiéndolo. Antes se daba por intentado y, con la
        # temperatura quieta, no volvía a probarse nunca.
        if [ "$CAND_CICLOS" -ge "$HOLD" ]; then
            if set_profile "$TARGET"; then
                CANDIDATO=""; CAND_CICLOS=0
            fi
        fi
    fi

    COUNTER=$((COUNTER + 1))
    if [ $((COUNTER % 10)) -eq 0 ]; then
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] Temp: $(($TEMP/1000))°C | Media: $(($MEDIA/1000))°C | Fan: ${FAN} RPM | Profile: $(get_current_profile)" >> "$LOG_FILE"
        rotate_log
    fi

    sleep "$CHECK_INTERVAL"
done
