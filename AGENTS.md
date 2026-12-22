# asus_UX8406MA — Guía para agentes

Soporte completo de hardware para el **ASUS Zenbook Duo 2024 (UX8406MA) en Linux**:
gestión de doble pantalla, mapeo táctil, retroiluminación de teclado, brillo adaptativo,
control térmico, audio, protección de batería e instalador único auto-verificante.
Optimizado para **GNOME (X11/Wayland)** en Ubuntu/Debian/Arch; kernel recomendado ≥ 6.8.

## Estructura

- `install/` — instalador (`install.sh`, auto-verificante, un solo comando)
- `daemon/` — daemon de hardware (teclas, backlight, sensores; incluye `zenbook-sendkey`)
- `config/` · `systemd/` — configuraciones y unidades de servicio
- `scripts/` — utilidades de mantenimiento y verificación
- `docs/` — documentación técnica; `SPEC.md` (especificación), `STRUCTURE.md` (mapa del repo)

## Comandos y notas

- Instalación: ver `INSTALL.md` (dependencias por distro + proceso manual detallado).
- Uso post-instalación: `USAGE.md`.
- **Pruebas**: `./scripts/test-all.sh` pasa los 27 bancos (`scripts/test-*.sh`) en ~2 min,
  como usuario normal; son herméticos (sysfs, systemd, Bluetooth y PipeWire simulados con
  dobles) y no tocan el hardware. Todo cambio de código lleva su banco. Reglas de los
  bancos: nunca `kill 0` (mata el grupo entero); un proceso lanzado en segundo plano se
  mata por el PID del propio proceso (`env … &` directo, no envuelto en una función) y se
  limpia con `trap`; un doble nunca ejecuta un binario real con privilegios; en un doble
  escrito con `<<EOF` sin comillas, cada `$` de tiempo de ejecución va escapado (`\$i`):
  con `set -u`, uno sin escapar deja el doble vacío y el banco llama al comando real
  sin avisar; ninguna función que actualiza variables del guión se llama con `$(…)`
  (va en un subshell y no cambia nada: la media del revisor térmico quedó sin efecto
  hasta que su banco lo cazó); ningún banco lee estado real del equipo (rutas de
  estado y de `/dev` con override `ZB_*`): un banco leía la marca de ciclo manual del
  dueño y fallaba 5 min después de cada F4.
- `STRUCTURE.md` es un documento generado: al mover, añadir o retirar archivos,
  `python3 scripts/gen-structure.py`.
- **Lección de auditoría** (commits `b11cfef`/`0d32607`): las hotkeys muertas tenían
  como causa raíz los *node names reciclados* por udev + `evtest` obsoleto — el mapper debe
  trackear la identidad del dispositivo a través de reconexiones, no confiar en el nombre del
  nodo (desde la ronda 12 además lee `/dev/input/eventN` directo, sin `evtest`).
- **Rutas de sysfs se resuelven en cada uso, nunca una sola vez al arrancar** (ronda 12,
  AUDIT §17): el kernel renombra y renumera (`intel_backlight` → `card1-eDP-1-backlight`,
  zonas térmicas, nodos de PipeWire). Y si falta algo, se dice en el diario.
- Los servicios systemd NO deben depender de `DBUS_SESSION_BUS_ADDRESS` del root (rompe el
  contexto de sesión de usuario).
- **Teclado por Bluetooth** (ronda 12, AUDIT §17.4 N20): sus órdenes (luz, bloqueo de Fn) son
  informes HID que se escriben en su `hidraw` a través del núcleo. Por D-Bus BlueZ responde
  `NotAuthorized` sin enviar nada: reserva el servicio HID. La orden `HIDIOCSFEATURE(len)`
  lleva el tamaño dentro del número, y solo se da por buena si el teclado la devuelve al
  leerla. Los accesos a `/dev` y a sysfs van con ruta sustituible (`ZB_DEV_DIR`,
  `ZB_BT_HID_PREFIX`) para que los bancos no toquen el hardware.
- **Perfil térmico** (ronda 12, AUDIT §17.4 N22): lo escribe SOLO `zenbook-thermal` (TLP
  no lo toca) y decide sobre la MEDIA de 15 s, nunca sobre una lectura: la temperatura salta
  62 ↔ 96 °C entre lecturas y, lectura a lectura, el perfil cambiaba cada 30–40 s. Otra
  lección de esa ronda: lo que decide a partir de mediciones se prueba con una traza real
  grabada del equipo, no solo con valores inventados.
- **Alcance** (orden del dueño, 2026-12-21): este repo es SOLO para que el hardware del
  UX8406MA funcione en Ubuntu. Lo que un barrido encuentre de otros proyectos (servicios,
  unidades, procesos) no se registra en `AUDIT_REPORT.md` ni en `ACTION_PLAN.md` y no se
  toca desde aquí: se reporta al dueño en el chat y se arregla en su propio repo.

## Auditoría 2026-08
- `AUDIT_REPORT.md`: estado real, vulnerabilidades y bugs conocidos del proyecto.
- `ACTION_PLAN.md`: plan priorizado P0→P3 pendiente de ejecutar.

Al trabajar en este repo, consulta estos archivos antes de proponer cambios y actualízalos al cerrar hallazgos.
