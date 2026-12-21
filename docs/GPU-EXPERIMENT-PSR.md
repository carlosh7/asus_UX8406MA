# Experimento GPU: estabilidad del doble OLED (PSR en i915)

**Ronda 10c (2026-10-30)** · Pendiente P1 (ACTION_PLAN rondas 9-10)

## Contexto

- El driver enlazado a la GPU es **i915** (no `xe`): `config/modprobe/xe-gpu-optimize.conf`
  es inerte hasta que se decida (ver AUDIT §14.3 N1).
- Inestabilidad crónica medida (kernel 7.0.0-42, GNOME 50.1, oct-2026):

| Arranque | Atomic update failure (pipe A) | Cursor update failed |
|----------|-------------------------------|----------------------|
| -4 (22-24 oct) | 14 | 1 |
| -3 (24-26 oct) | 3 | 28 |
| -2 (26-29 oct) | 31 | 22 |
| -1 (29 oct, **pantalla muerta**) | 6 | 23 |

- Sospechoso principal: **PSR** (Panel Self Refresh — la pantalla se autorefrecha
  para dejar al chip dormido; en doble OLED + i915/MTL es un mecanismo conocido
  por atascos al despertar — el caso extremo fue el panel que nunca revivió).
- GPU: Intel Meteor Lake-P Arc Graphics `8086:7d55`. Sin parámetros GPU en el
  arranque hoy (`/proc/cmdline` limpio).

## Plan (de lo barato/reversible a lo invasivo)

### Paso 0 — Confirmar sospechoso (1 min, sin reinicio)
```bash
sudo sh -c 'cat /sys/kernel/debug/dri/*/i915_edp_psr_status 2>/dev/null | head -20'
```
Si reporta PSR habilitado/activo → sospechoso confirmado, seguir.

### Paso 1 — Apagar PSR (2 min + reinicio)
```bash
sudo sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="\([^"]*\)"/GRUB_CMDLINE_LINUX_DEFAULT="\1 i915.enable_psr=0"/' /etc/default/grub
sudo update-grub
sudo reboot
```
Verificar tras reiniciar: `cat /proc/cmdline | grep -o enable_psr=0`

### Paso 2 — Convivir 1-2 semanas y comparar contra la línea base
```bash
journalctl -k -b 0 --no-pager | grep -c "Atomic update failure"   # base: 3-31
journalctl -b 0 --no-pager | grep -c "Cursor update failed"        # base: 1-28
```
**Éxito** = cifras ≈ 0 y ningún evento de panel muerto.

### Paso 3 — Decisión
- **Si se arregla**: dejar permanente. Coste: el panel refresca siempre en vez de
  autorefrecharse → algo más de consumo en reposo (con los núcleos ya durmiendo
  desde la ronda 10b, el impacto es menor). Documentar en SPEC/USAGE.
- **Si NO se arregla**: revertir (borrar `i915.enable_psr=0` de
  `/etc/default/grub` + `sudo update-grub` + reboot) y evaluar:
  1. `i915.enable_fbc=0` (otra optimización, sospecha menor) o DC states.
  2. **Plan B (cirugía mayor)**: forzar el driver `xe`
     (`i915.force_probe=!7d55` + carga temprana de xe en initramfs) — ahí sí
     aplican los parámetros de `xe-gpu-optimize.conf`. Riesgo de pantalla negra
     al arranque: hacerlo con consola de recuperación a mano y un arranque de
     prueba, nunca en día de tormenta.

## Registro del experimento

| Fecha | Cambio | Atomic/cursor tras N días | Resultado |
|-------|--------|---------------------------|-----------|
| 2026-10-30 | **Paso 0**: PSR2 + selective fetch ACTIVOS en ambos paneles (sospechoso confirmado). **Paso 1**: `i915.enable_psr=0` aplicado y verificado en `/etc/default/grub` (update-grub OK) | pendiente (observación 1-2 semanas desde el reinicio) | en curso |
| **2026-11-23** | **VEREDICTO: ÉXITO.** 24 días de observación, 9 tomas diarias, **0 errores Atomic en todas** sobre 5 arranques (base: 3-31/arranque); cursor mejor tasa que la base (≈0.07/h vs 0.62/h peor caso). 0 pantallas muertas. El parámetro vive en `/etc/default/grub` → sobrevive actualizaciones de kernel | ver CSV: `gpu-experiment-psr-data.csv` | ✅ cerrado — PSR queda OFF permanente. Conteo automatizado se auto-apaga el ~29-11 |
| **2026-11-28** | **CIERRE DE VENTANA (14/14 tomas).** 29 días totales, 6 arranques, **atomic=0 en TODAS las tomas**; cursor acumulativo máx 30 en un boot de 118 h (tasa 0.25/h vs 0.62/h del peor caso base). Serie completa en `gpu-experiment-psr-data.csv` | 14 tomas, 14 ceros | ✅ **ÉXITO CONFIRMADO — PSR OFF permanente**. Conteo automatizado completado (14/14) |
