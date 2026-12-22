#!/bin/bash
# Weekly Maintenance Script - ASUS Zenbook Duo UX8406MA
# Runs every Sunday at 3:00 AM via cron
# Logs to /var/log/weekly-maintenance.log
#
# ronda 12 (B3):
# - sin snapd el script moría en el primer paso (set -e); ahora se comprueba
#   `command -v snap` y un fallo del paso no aborta el resto
# - el patrón solo entendía "desactivado"; ahora también "disabled" (inglés)
# - el kernel de respaldo se conserva: antes de «apt-get autoremove» se simula
#   y, si el kernel en uso o el de respaldo fueran a salir, no se retira nada
# - --dry-run: muestra lo que haría sin ejecutar nada

set -euo pipefail
LOG="${WEEKLY_MAINTENANCE_LOG:-/var/log/weekly-maintenance.log}"
DATE=$(date '+%Y-%m-%d %H:%M:%S')
DRY_RUN=0
if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=1
    LOG="/dev/stdout"   # en simulación el "log" sale por pantalla
fi

log() { echo "[$DATE] $1" >> "$LOG"; }

# ronda 12: ejecuta (o solo muestra en dry-run); el fallo se registra y NO
# aborta el mantenimiento.
run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        log "DRY-RUN: $*"
        return 0
    fi
    if "$@" >> "$LOG" 2>&1; then
        return 0
    fi
    log "fallo: $* (se continúa)"
    return 1
}

# Kernels instalados (imágenes), del más viejo al más nuevo, sin el sufijo
# (-generic / -lowlatency) para poder compararlos con «uname -r»
kernels_instalados() {
    dpkg-query -W -f='${Package} ${Status}\n' 'linux-image-[0-9]*' 2>/dev/null \
        | awk '$3=="ok" && $4=="installed"{print $1}' \
        | sed -E 's/^linux-image-//; s/-(generic|lowlatency)$//' \
        | sort -V | awk '!v[$0]++'
}

# apt ya protege por sí solo el kernel en uso y los dos más recientes
# (APT::VersionedKernelPackages), así que un autoremove normal no retira el
# respaldo. Para que esa garantía no dependa de la configuración de apt, se
# simula primero: si el kernel en uso o el de respaldo van a salir, no se toca.
# (El primer arreglo de esta ronda filtraba la lista a mano, pero
# «autoremove <lista>» sigue barriendo TODO lo automático —comprobado con
# «apt-get -s autoremove <paquete>» el 21-dic—, así que no protegía nada.)
autoremove_seguro() {
    local sim remv vers running fallback k v
    if ! sim=$(apt-get -s autoremove 2>/dev/null) || [ -z "$sim" ]; then
        log "autoremove omitido: no se pudo simular (¿apt ocupado o sin permiso?)"
        return 0
    fi
    remv=$(printf '%s\n' "$sim" | awk '/^Remv /{print $2}')
    if [ -z "$remv" ]; then
        log "autoremove: nada que retirar"
        return 0
    fi
    running=$(uname -r)
    running=${running%-generic}; running=${running%-lowlatency}
    vers=$(kernels_instalados)
    fallback=$(printf '%s\n' "$vers" | grep -v -x -F -- "$running" | tail -n 1)
    for k in $(printf '%s\n' "$remv" | awk '/^linux-image-[0-9]/'); do
        v=${k#linux-image-}; v=${v%-generic}; v=${v%-lowlatency}
        if [ "$v" = "$running" ] || { [ -n "$fallback" ] && [ "$v" = "$fallback" ]; }; then
            log "autoremove OMITIDO: la simulación retira «$k», que es el kernel en uso ($running) o el de respaldo (${fallback:-?})"
            return 0
        fi
    done
    run apt-get autoremove -y
}

log "=== Weekly Maintenance Start ==="

# 1. Snap cleanup (remove disabled revisions)
log "--- Snap Cleanup ---"
if command -v snap >/dev/null 2>&1; then
    REMOVED_SNAPS=0
    while read -r snapname revision; do
        [ -n "${snapname:-}" ] || continue
        if run snap remove "$snapname" --revision="$revision"; then
            log "Removed snap: $snapname $revision"
            REMOVED_SNAPS=$((REMOVED_SNAPS + 1))
        fi
    done < <(snap list --all 2>/dev/null | awk '/disabled|desactivado/{print $1, $3}' || true)
    log "snaps desactivados retirados: $REMOVED_SNAPS"
else
    log "snap no disponible: se omite la limpieza de revisiones desactivadas"
fi

# 2. Journal cleanup
log "--- Journal Cleanup ---"
if command -v journalctl >/dev/null 2>&1; then
    run journalctl --vacuum-size=100M || :
else
    log "journalctl no disponible: se omite"
fi

# 3. Temp files cleanup
log "--- Temp Cleanup ---"
run find /tmp -type f -atime +7 -delete || :
run find /var/tmp -type f -atime +7 -delete || :

# 4. APT cache cleanup
log "--- APT Cleanup ---"
autoremove_seguro
run apt-get clean || :

# 5. Report disk usage
log "--- Disk Usage ---"
df -h / /home 2>/dev/null >> "$LOG" || true

# 6. Check disk space and alert if > 85%
USAGE=$(df / --output=pcent 2>/dev/null | tail -1 | tr -d '% ' || echo "0")
case "$USAGE" in ''|*[!0-9]*) USAGE=0 ;; esac     # df ilegible no rompe el final
if [ "$USAGE" -gt 85 ]; then
    log "⚠️ ALERT: Root partition at ${USAGE}% - cleanup needed!"
fi

log "=== Weekly Maintenance Complete ==="
log ""
