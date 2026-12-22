# Guía de Uso y Comandos

La herramienta principal de este proyecto es el comando `duo`. A continuación, se detallan sus funciones.

## Gestión de Pantallas

Controla el estado de las dos pantallas OLED de tu Zenbook:

- `duo top`: Mantiene encendida solo la pantalla principal (superior).
- `duo bottom`: Enciende solo la pantalla inferior.
- `duo both`: Enciende ambas pantallas (modo extendido).
- `duo toggle`: Cambia rápidamente entre el modo de una pantalla y el de dos.
- `duo status`: Muestra el estado actual de las pantallas.
- `duo status-full`: Muestra información detallada de monitores (incluyendo externos).
- `duo watch-displays`: Inicia el monitoreo automático del teclado USB.
  ⚠️ Solo usar con `auto_display=0` en `/etc/zenbook-duo/zenbook-duo.conf`;
  si el daemon `zenbook-duo.service` está activo, ambos competirían por
  alternar pantallas (duplicación).

## Monitores Externos

Gestiona la posición de monitores externos en Wayland:

- `duo ext-position save`: Guarda las posiciones actuales de monitores externos.
- `duo ext-position restore`: Restaura posiciones guardadas al conectar un monitor.
- `duo ext-position list`: Muestra las posiciones actuales de todos los monitores.
- `duo save-ext`: Alias para `ext-position save`.

## Brillo y Retroiluminación

- `duo sync-backlight`: Sincroniza el brillo de la pantalla inferior con la superior.
- `duo watch-backlight`: Activa el modo de sincronización automática en tiempo real.
- `duo set-kb-backlight <0-3>`: Ajusta el brillo del teclado (0=apagado, 3=máximo).

## Batería y Energía

- `duo bat-limit [n]`: Establece un límite de carga para proteger la batería (por defecto: 80%).

## Sistema

- `duo model`: Muestra el modelo detectado (3k/1080p).
- `duo session-type`: Muestra si estás en X11 o Wayland.
- `duo help`: Muestra la ayuda completa.

---

## Herramientas de Diagnóstico

### Audio
```bash
audio-diagnose.sh    # Diagnóstico completo de audio
audio-calibrate.sh   # Calibración de audio y amplificadores
audio-amp-guard.sh status   # Último veredicto del vigía de amplificadores (ronda 11)
```

### WiFi
```bash
wifi-diagnose.sh     # Diagnóstico completo de WiFi
```

### Refrigeración
```bash
thermal-monitor.sh   # Monitoreo térmico (se ejecuta como servicio)
```

### Hardware Completo
```bash
test_hardware.sh     # Test completo del sistema
```

### Cámara
```bash
webcam-diagnose.sh   # Diagnóstico de cámara
webcam-optimize.sh   # Optimización de cámara
```

### Brillo Adaptativo
```bash
adaptive-brightness.sh  # Control de brillo automático (se ejecuta como servicio)
```

---

## Servicios Systemd

El sistema instala varios servicios que corren en segundo plano:

| Servicio | Función |
|----------|---------|
| `zenbook-duo` | Daemon principal: monitorea teclado USB |
| `brightness-sync` | Sincroniza brillo entre pantallas |
| `zenbook-auto-display` | Desactivado a propósito: el teclado ya lo detecta el demonio `zenbook-duo` |
| `zenbook-light-monitor` | Ajusta retroiluminación según luz ambiental |
| `zenbook-thermal` | Elige el perfil del equipo según la temperatura **media** de 15 s: `quiet` en reposo, `balanced` en uso normal, `performance` con calor sostenido. Un cambio exige que la media se mantenga (unos 20 s para subir, unos 75 s para bajar): el ventilador no va a tumbos |
| `zenbook-adaptive-brightness` | Brillo adaptativo de pantalla |
| `zenbook-config` | Restaurar configuración al inicio |
| `zenbook-suspend-backlight` | Luz del teclado al despertar |

**Comandos útiles:**
```bash
systemctl status zenbook-duo           # Ver estado del daemon
journalctl -u zenbook-duo -f           # Ver logs en tiempo real
sudo systemctl restart zenbook-duo     # Reiniciar daemon
```

---

## Atajos de Teclado

Si has ejecutado el script de hotkeys, tendrás estos atajos disponibles:
- `F1`: Volume Mute
- `F2`: Volume Down
- `F3`: Volume Up
- `F4`: Keyboard Backlight
- `F5`: Brightness Down
- `F6`: Brightness Up
- `F7`: Toggle Display
- `F9`: Mic Mute
- `F10`: Toggle Bluetooth

**Fn + F1-F12**: Teclas de función (F1-F12)

---

## Calibración Automática

El sistema incluye calibraciones predefinidas:

- **Brillo adaptativo**: Calibrado para 4 condiciones de luz (ventana, escritorio, artificial, oscuro)
- **Luz del teclado**: Se enciende solo en condiciones oscuras (<2500 raw)
- **Refrigeración**: Perfiles automático (quiet/balanced/performance)

---

## Solución de Problemas Comunes

### El teclado no se detecta automáticamente
```bash
zenbook-duo status    # Verificar estado del teclado
systemctl status zenbook-duo  # Verificar que el daemon esté corriendo
```

### El brillo no se sincroniza
```bash
duo sync-backlight    # Sincronizar manualmente
inotifywait --help    # Verificar que inotify-tools está instalado
```

### No hay sonido de los parlantes (sí hay por audífonos/Bluetooth/HDMI)
Los amplificadores CS35L41 se atascan al despertar. El vigía `zenbook-audio-guard`
lo prueba de verdad (reproduce 1 s de silencio) al arrancar y tras cada fallo, y
avisa si no puede recuperarlos. Comprueba y recupera:
```bash
audio-amp-guard.sh status              # OK / ATASCADO / sin veredicto
journalctl -t amp-guard -b             # qué hizo el vigía
sudo audio-amp-guard.sh recover --tone # prueba + reintento seguro + tono de confirmación
```
Si el veredicto es `ATASCADO`, el software no puede curarlo: **apaga del todo**
(`systemctl poweroff`, no reiniciar), espera 10 s y enciende. Detalle en
`docs/TROUBLESHOOTING.md` → Audio.

### El sonido suena mal
```bash
audio-diagnose.sh     # Diagnosticar problemas de audio
audio-calibrate.sh    # Calibrar audio y amplificadores
wpctl status          # Verificar niveles de volumen
```

### La laptop se calienta
```bash
zenbook-duo thermal   # Ver temperatura actual
journalctl -u zenbook-thermal -f  # Ver logs del monitoreo térmico
grep 'Profile: .* -> ' /var/log/zenbook-thermal.log | tail -10   # Los últimos cambios de perfil
```

El perfil lo elige `zenbook-thermal`, y es el único que lo escribe (TLP no lo toca).
Medidos en este equipo el 21-dic-2026 con uso de escritorio:

| Perfil | Temperatura media | Ventilador |
|---|---|---|
| `quiet` | 49 °C | parado (~120 rpm) |
| `balanced` | 69 °C | 3.400 rpm |
| `performance` | 87 °C (punta 104 °C, con frenadas térmicas) | 5.500 rpm |

Con calor sostenido (media de 15 s ≥ 82 °C) sube a `performance`, que es también el
que más calienta: para trabajo pesado conviene; para uso corriente, `balanced` basta.
Si se pasa al de arriba con carga ligera, subir el umbral `PERF_TEMP` en
`thermal-monitor.sh` (p. ej. a 88000).

### WiFi inestable
```bash
wifi-diagnose.sh      # Diagnosticar problemas de WiFi
```

### Touch no funciona
```bash
# En Wayland: touch funciona automáticamente
# En X11: ejecutar setup-hotkeys.sh para configurar
```

---

## Cuando algo «se queda mudo» (ronda 12): mensajes nuevos y qué hacen

Desde la ronda 12 los servicios ya no se callan cuando les falta algo: lo dicen en
su diario (una vez, y luego cada cierto tiempo, sin llenar el archivo) y siguen
buscando hasta que aparece.

### Pasar todas las pruebas de una vez
```bash
./scripts/test-all.sh          # 27 bancos, ~2 min, como usuario normal
./scripts/test-all.sh doctor   # solo los bancos cuyo nombre contiene «doctor»
```
No tocan el hardware: simulan sysfs, systemd, Bluetooth y PipeWire con dobles.

### «Lo apagué a propósito»: que el doctor no lo reencienda
El doctor (`zenbook-doctor`, cada 15 min) reactiva unidades deshabilitadas y
reaplica táctil y atajos. Si quieres algo apagado de verdad, ponlo en
`/etc/zenbook-duo/doctor-ignore` (una línea por unidad, o `user-settings` para
que no toque tus atajos ni el mapeo táctil):
```bash
# /etc/zenbook-duo/doctor-ignore
zenbook-nightlight        # ejemplo: luz nocturna apagada a propósito
user-settings             # que no reaplique atajos ni táctil
```

### Bluetooth
`toggle-bluetooth.sh` ya no supone el resultado: comprueba el estado real y, si
no pudo cambiarlo, sale con error e imprime `estado=error`. Al volver de
suspensión el teclado suelta una tecla F10 fantasma: el traductor la ignora
(en el diario: `tecla del Zenbook IGNORADA … (EV_KEY 68 KEY_F10)`).

### Micrófono bajo
El impulso del micrófono se aplica una vez por sesión desde el doctor (antes
corría antes de que existiera la sesión y nunca se aplicaba). Manual:
```bash
mic-boost.sh                   # espera hasta 90 s a que PipeWire exponga el micrófono
journalctl -t mic-boost -b     # qué pasó
```

### Brillo
- La pantalla principal se busca por nombre en cada uso (la de abajo ya la
  renombró el kernel una vez). Si no aparece, `duo sync-backlight` devuelve
  error en vez de apagar la de abajo.
- El vigilante (`brightness-sync`) ya no muere «con éxito»: si pierde de vista la
  pantalla la vuelve a buscar y reintenta cada 5 s; systemd lo reinicia si se cae.
- La regla de sudo del brillo se regenera sola si el kernel renumera la tarjeta
  (lo hace el doctor y `deploy.sh`): `zenbook-sudoers.sh --check` lo comprueba.

### Luz del teclado por Bluetooth
Con el teclado desprendido del cuerpo (va por Bluetooth) la luz también se
gestiona, y al despertar se le espera unos segundos. La orden es el mismo informe
HID que por USB; se escribe en el dispositivo del teclado (`/dev/hidrawN`) y el
núcleo se lo entrega a BlueZ —por D-Bus no se puede, porque BlueZ reserva el
servicio de teclado—. El comando lo lee de vuelta y solo dice «set to level» si el
teclado devuelve el nivel pedido. Para comprobarlo con el teclado por Bluetooth:
```bash
bk.py 1; echo "rc=$?"     # rc=0 y «set to level 1 (Bluetooth, hidrawN)»; si no, dice el motivo
```
Hace falta permiso sobre ese dispositivo: lo da la regla
`99-zenbook-keyboard-bt.rules` (grupo `input`) que instala el despliegue. Si sale
«Permission denied», o el usuario no está en el grupo `input`, o el nodo nació
antes de la regla: volver a desplegar la re-aplica a los nodos que ya existen.

### TLP (energía)
Teclado (`0b05:1b2c`), Bluetooth (`8087:0033`) y la NIC USB están fuera del
autosuspend; cualquier adaptador Bluetooth también (`USB_EXCLUDE_BTUSB=1`).
Comprobar tras un despliegue o un cambio de corriente:
```bash
tlp-stat -u     # Device denylist con los cuatro IDs · Exclude bluetooth = enabled
```
`./scripts/test-tlp-config.sh` vigila que la plantilla no lleve claves que la
versión instalada de TLP no entiende.

### Mantenimiento semanal
```bash
weekly-maintenance.sh --dry-run   # qué haría, sin ejecutar nada
```
Antes de `apt-get autoremove` se simula: si el kernel en uso o el de respaldo van
a salir, no se retira nada (queda en el diario). Sin snapd ya no mure.

### La configuración del demonio ya no se pisa
`make install` deja la del repo como `/etc/zenbook-duo/zenbook-duo.conf.dist` y
conserva tu `zenbook-duo.conf`. `zenbook-config save` usa su propio archivo
(`/etc/zenbook-duo/zenbook-session.conf`).

### Diagnósticos sin root
Con `kernel.dmesg_restrict=1` un usuario normal no lee `dmesg`: los diagnósticos
prueban antes `journalctl -k` y, si tampoco pueden, lo dicen («no se pudo leer el
diario del kernel») en vez de dar un «sin errores» de oídas.

Más detalle, mensaje por mensaje, en `docs/TROUBLESHOOTING.md` → «Mensajes nuevos (ronda 12)».

## Emergencia: pantalla principal muerta (runbook, ronda 10)

Si la pantalla principal se queda negra y no despierta (blank por inactividad que
no revive — incidente 2026-10-29, AUDIT §14.1), **no cortes la corriente con el
botón de power** (deja el journal "uncleanly shut down"). Prueba en orden:

1. **Consola de texto**: `Ctrl+Alt+F3` → login → reiniciar la sesión gráfica:
   ```bash
   sudo systemctl restart gdm
   ```
2. **SSH/Tailscale** (desde el móvil u otro equipo): mismo comando `sudo systemctl restart gdm`.
3. Si la pantalla *inferior* sí vive (teclado quitado), abre una terminal ahí y ejecuta `duo both` o el paso 1.
4. Último recurso: botón de power.

Causa conocida: inestabilidad del driver de video con el doble OLED (fallos
"Atomic update failure" en el journal). Seguimiento en ACTION_PLAN ronda 9/10 (P1).
