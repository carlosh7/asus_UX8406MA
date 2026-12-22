# Troubleshooting Guide

## Common Issues

### Installation

#### "Command not found: gnome-monitor-config"
**Problem**: Display management commands don't work.

**Solution**:
```bash
sudo apt update
sudo apt install gnome-monitor-config
# Or use Mutter's gdctl
which gdctl && gdctl list
```

#### "Permission denied" errors
**Problem**: Cannot write to brightness or battery files.

**Solution**:
1. Log out and back in (required for group changes)
2. Or run:
```bash
newgrp input
# Test
duo sync-backlight
```

---

### Audio

#### No sound from internal speakers (CS35L41 smart amps)
**Problem**: Speakers are silent, or audio worked at some point but then stopped. The amps fail to power up:

```
cs35l41-hda ...: Failed waiting for CS35L41_PUP_DONE_MASK: -110
```

**Diagnosis**:
```bash
# Count power-up timeouts in the current boot (0 = healthy)
journalctl -k -b --no-pager | grep -c "CS35L41_PUP_DONE_MASK: -110"
```

**Cause**: Known kernel bug (bugzilla 221161) caused by the two CS35L41 amps sharing a single reset GPIO. It is intermittent: the same kernel/config can boot fine and then fail on the next boot. Once the amps are in the bad state, **a reboot does NOT recover them** — rebooting keeps the amps powered via the Embedded Controller, so the bad state persists across `reboot` and even kernel upgrades.

**Fix**: Shut down completely (full S5 power-off, not reboot), wait ~30 seconds, then power on:
```bash
sudo poweroff
```

**Prevention**: Run the health check or audio diagnose to verify the amps actually powered up (they validate real PUP_DONE state, not just that the driver loaded):
```bash
zenbook-health-check.sh   # reports PUP_DONE errors as a hard failure
audio-diagnose.sh         # CS35L41 section reports power-up timeouts
```

**Since round 11 (2026-12-21) — the amp guard checks this for real**:
```bash
audio-amp-guard.sh status    # last verdict of this boot: OK / ATASCADO / sin veredicto
sudo audio-amp-guard.sh recover --tone   # real probe + safe ladder + audible confirmation
journalctl -t amp-guard -b   # what the guard did (probe at ~60 s after boot, and after each failure)
```
`zenbook-audio-guard.service` runs continuously. It plays 1 s of silence directly
through ALSA and counts fresh `PUP_DONE` errors: that is the only trustworthy
test, because the amps only try to power up when something plays (a quiet machine
looks "healthy" in the log while being dead). If the card is busy it pauses the
user's audio for a few seconds (sockets first) and resumes it afterwards.

Measured on this unit (round 11): the stuck state appears on a **resume**, and
survives the driver's hardware reset ("Asserting Reset"), firmware reload,
unbind/bind of the amps and a **warm reboot**. What the guard can do by software
(rebind the amps) has never cured it. Do NOT try to force it with PCI
remove/rescan of the amps' SPI controller: on kernel 7.0.0-48 the controller does
not come back until reboot (`sysfs: cannot create duplicate filename
'/kernel/software_nodes/node3/spi0'`). The only cure observed is the full S5
power-off above (confirmed 2026-12-21: cold boot → guard `PRUEBA: OK`, 0 PUP
errors in the whole boot). If the guard reports `ATASCADO` right after a cold boot, open an
upstream report (bugzilla 221161) with `journalctl -k -b | grep -i cs35l41`.

A side effect seen on this unit (2026-12-21): when the amps fail at resume,
WirePlumber aborts (`hcontrol.c:933: snd_hctl_elem_get_interface: Assertion
'obj' failed`) and systemd restarts it on its own. Check with
`journalctl --user -u wireplumber -b | grep -c core-dump` (0 = healthy). It is a
consequence of the stuck amps, not a cause; if it recurs after a cold boot with
`PRUEBA: OK`, report it to WirePlumber instead.

---

### Display

#### "No displays found" or displays not toggling
**Problem**: `duo both` or `duo toggle` doesn't work.

**Diagnosis**:
```bash
# Check displays detected
gnome-monitor-config list

# Check systemd-logind
loginctl show-session $(loginctl | grep $(whoami) | awk '{print $1}') | grep -i display
```

**Solution**: Ensure you're on GNOME/Wayland. gnome-monitor-config only works on GNOME.

#### Bottom screen remains black
**Problem**: eDP-2 is detected but shows black screen.

**Solution**:
```bash
# Check if display is enabled
cat /sys/class/drm/card1-eDP-2/enabled

# Try xrandr alternative
xrandr --output eDP-2 --auto
xrandr --output eDP-2 --below eDP-1
```

#### "Apply" button is greyed out/disabled
**Problem**: GNOME Settings doesn't let you apply display changes.

**Causes**: 
1. The `zenbook-duo` daemon is conflicting with manual changes.
2. Monitor overlap (e.g., HDMI-1 at 0x0 while eDP-1 is also at 0x0).
3. X11 limitation with mixed scales.

**Solution**:
1. Stop the daemon: `sudo systemctl stop zenbook-duo`
2. Correct the position manually: `xrandr --output HDMI-1 --auto --right-of eDP-1`
3. Save the layout: `duo save-ext`
4. Switch to **Wayland** for a better multi-monitor experience.

#### No per-monitor scale option
**Problem**: Only one global scale is available for all monitors.

**Solution**: This is a limitation of GNOME on X11. Switch to a **Wayland** session to enable independent scaling per monitor.
Alternatively, use `xrandr --output <monitor> --scale 1.25x1.25` and then `duo save-ext`.

---

### Brightness

#### "No such file or directory" - backlight path
**Problem**: Brightness sync fails.

**Diagnosis**:
```bash
ls /sys/class/backlight/
```

**Solution**: Update path in `scripts/duo` line ~21:
```bash
backlight="card1-eDP-2-backlight"  # adjust to match your path
```

Common paths:
- `intel_backlight`
- `acpi_video0`
- `card0-eDP-1-backlight`

#### Brightness sync not working
**Problem**: `duo sync-backlight` does nothing.

**Solution**:
```bash
# Check permissions
ls -la /sys/class/backlight/*/brightness

# Manually test
sudo tee /sys/class/backlight/intel_backlight/brightness > /dev/null <<< 500
```

---

### Keyboard

#### Keyboard not detected
**Problem**: `keyboard-is-attached` always returns false.

**Diagnosis**:
```bash
lsusb | grep 0b05
# Should show: "0b05:1b2c"
```

**Solution**:
```bash
# Install usbutils
sudo apt install usbutils

# Check USB subsystem
ls /dev/bus/usb/
```

#### "Device not found" - keyboard backlight
**Problem**: `bk.py` can't find keyboard.

**Diagnosis**:
```bash
lsusb | grep 0b05:1b2c
python3 -c "import usb.core; print(usb.core.find(idVendor=0x0b05))"
```

**Solution**:
1. Ensure keyboard is connected via USB (not Bluetooth only)
2. Run with sudo:
```bash
sudo python3 /usr/local/bin/bk.py 2
```

---

### Battery

#### "No such file or directory" - battery limit
**Problem**: Battery limit doesn't work.

**Diagnosis**:
```bash
ls /sys/class/power_supply/
ls /sys/class/power_supply/BAT0/
```

**Solution**:
1. Check if your battery supports charging limits:
```bash
ls /sys/class/power_supply/BAT0/ | grep charge_control
```

2. If not supported, this is a hardware/firmware limitation.

---

### Daemon

#### "zenbook-duo: command not found"
**Problem**: Daemon not installed.

**Solution**:
```bash
cd asus_UX8406MA/daemon
make
sudo make install
```

#### Daemon not starting
**Problem**: Service fails to start.

**Diagnosis**:
```bash
sudo journalctl -u zenbook-duo.service -n 50
sudo systemctl status zenbook-duo.service
```

**Common causes**:
- Missing duo in PATH - fix: `sudo cp /opt/zenbook-duo/duo /usr/local/bin/`
- gnome-monitor-config not available
- Python3 not installed

---

### Bluetooth

#### Bluetooth turns itself off after waking up (phantom F10)
**Problem**: after waking the laptop with the lid opening, Bluetooth is off and
nobody touched it. `rfkill list bluetooth` shows `Soft blocked: yes` on both
`asus-bluetooth` and `hci0`.

**Cause**: 2-3 s after resume the Zenbook keyboard emits an F10 that nobody
pressed (seen 2026-11-02 16:04:24 and 2026-12-21 14:13:04). The mapper maps F10
to the Bluetooth toggle. Confirmation:
```bash
journalctl -b -u zenbook-bt-keyboard | grep -E 'EV_KEY 68|bt_toggle'
journalctl -b | grep 'rfkill.*block set'
```

**Fix now** (as the desktop user, no root needed — the session owns `/dev/rfkill`):
```bash
rfkill unblock bluetooth && bluetoothctl power on
```

**Since round 11**: the mapper ignores Zenbook keys for 12 s after a resume and
10 s after the lid opens, and `toggle-bluetooth.sh` refuses to toggle within 20 s
of a resume (this also covers the GNOME `custom2` shortcut). Ignored phantoms are
logged (`tecla del Zenbook IGNORADA`, `journalctl -t zenbook-bt-toggle`).

#### Keyboard not pairing via Bluetooth
**Problem**: Can't connect keyboard over BT.

**Solution**:
```bash
# Enable bluetooth
rfkill unblock bluetooth
bluetoothctl

# In bluetoothctl:
> power on
> agent on
> default-agent
> scan on
# Wait for "ASUS Zenbook Duo Keyboard"
> pair XX:XX:XX:XX:XX:XX
> connect XX:XX:XX:XX:XX:XX
> trust XX:XX:XX:XX:XX:XX
```

---

### Fn Keys

#### Fn key not detected
**Problem**: Pressing Fn alone doesn't do anything.

**Status**: This is a known limitation. The keyboard sends Fn events via HID but Linux doesn't capture them.

**Workaround**: Use media keys directly (F1=Volume, F5=Brightness, etc.)

**Alternative**: Use zakstam/zenbook-duo-linux daemon which has full Fn support.

---

## Diagnostic Commands

### System Info
```bash
# Kernel version
uname -a

# Graphics
lspci | grep -i vga

# USB devices
lsusb

# Input devices
cat /proc/bus/input/devices | grep -A 3 Keyboard

# Backlight
ls /sys/class/backlight/

# Battery
ls /sys/class/power_supply/BAT0/
```

### Test Scripts
```bash
# Test display
duo status
duo both

# Test brightness
duo sync-backlight

# Test keyboard
python3 /usr/local/bin/bk.py 2

# Test battery
duo bat-limit 80
```

---

### Keyboard Backlight (v4)

#### Backlight doesn't turn on in darkness
**Problem**: Keyboard backlight stays off even in dark room.

**Diagnosis**:
```bash
# Check ALS sensor
cat /sys/bus/iio/devices/iio:device1/in_illuminance_raw
# Should be < 2500 in dark room

# Check service
systemctl status zenbook-light-monitor
tail -f /var/log/zenbook-kb-backlight.log
```

**Solution**: ALS sensor might be reading wrong device. Check that the script resolves `iio:device1` (named "als"), not `iio:device0` (accelerometer).

#### Backlight flickers/oscillates between levels
**Problem**: Keyboard brightness keeps changing up and down.

**Solution**: This was fixed in v4. The backlight now stays at level 1 (fixed) in dark conditions. If you still see flickering:
```bash
# Check for competing processes
ps aux | grep -E "light-monitor|kb-backlight"

# Only zenbook-light-monitor should be running
systemctl status zenbook-light-monitor
```

#### Backlight takes too long to turn on after idle
**Problem**: 2-3 second delay before backlight turns on.

**Solution**: v4 uses 1-second polling when backlight is off. Verify:
```bash
grep "CHECK_INTERVAL_IDLE" /usr/local/bin/kb-backlight-unified.sh
# Should show: CHECK_INTERVAL_IDLE=1
```

#### Backlight doesn't turn off after 30 seconds
**Problem**: Keyboard stays lit even without touching it.

**Diagnosis**:
```bash
# Check idle detection
dbus-send --print-reply --dest=org.gnome.Mutter.IdleMonitor \
    /org/gnome/Mutter/IdleMonitor/Core \
    org.gnome.Mutter.IdleMonitor.GetIdletime

# Check service environment
sudo cat /proc/$(pgrep -f kb-backlight-unified)/environ | tr '\0' '\n' | grep DBUS
```

**Solution**: The service needs the session D-Bus address (`DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/<UID>/bus`, using your user's UID) to access GNOME IdleMonitor. The installer injects the correct user/UID automatically; verify with:

```bash
cat /etc/systemd/system/zenbook-light-monitor.service   # Check User= and %U expansion
```

---

### Thermal

#### Fan always at 0 RPM
**Problem**: `thermal-monitor.sh` shows 0 RPM but fan is spinning.

**Explanation**: On this model, the fan is controlled by the Embedded Controller (EC) and RPM may not be exposed via hwmon. The script controls fan speed via `platform-profile` (quiet/balanced/performance) instead.

#### Temperature thresholds not working
**Diagnosis**:
```bash
# Check CPU temperature (the zone number changes between boots: look it up, don't assume)
for z in /sys/class/thermal/thermal_zone*/type; do [ "$(cat "$z")" = x86_pkg_temp ] && echo $(( $(cat "$(dirname "$z")/temp") / 1000 ))°C; done

# Check current profile
cat /sys/devices/platform/asus-nb-wmi/platform-profile/platform-profile-0/profile

# Check thermal log
tail -20 /var/log/zenbook-thermal.log
```

#### Fan speeds up and down every 30–40 s (profile flip-flop)
**Problem**: `/var/log/zenbook-thermal.log` shows lines `Profile: balanced -> performance`
and back every 30–40 s; the fan goes from 3,700 to 6,000 rpm and down again.

**Cause** (fixed in round 12, N22): the monitor decided on each single reading. Under
light, bursty load the CPU jumps 62 ↔ 96 °C from one reading to the next, and the
thresholds (77/82 °C) sit inside that swing. On 2026-12-21 it changed the profile
274 times in one day (105 in the first 74 minutes after a reboot).

**Now** (v5): it decides on the 15 s average and a change must hold for several
cycles (9 s to go up, 60 s to go down), with at least 60 s between changes. A few
changes per hour is normal; one every minute is not.

```bash
grep -c 'Profile: .* -> ' /var/log/zenbook-thermal.log   # changes in the current log
```

If the log still shows the header `Thermal Monitor v4`, the machine still runs the
old script: `sudo /home/jim/repos/asus_UX8406MA/scripts/deploy.sh`.

---

### SSD Health

#### Check SSD wear level
```bash
sudo nvme smart-log /dev/nvme0n1 | grep percentage_used
# < 10%: Healthy
# 10-50%: Normal wear
# > 50%: Consider backup
# > 80%: Replace SSD
```

#### SSD temperature warnings
```bash
sudo nvme smart-log /dev/nvme0n1 | grep temperature
# Normal: 30-50°C
# Warning: > 60°C
# Critical: > 70°C
```

---

### Performance

#### High CPU usage after boot
**Cause**: `auto-cpufreq` or `thermald` initializing.

**Solution**: Wait 30 seconds after boot. If persistent:
```bash
sudo auto-cpufreq --monitor  # See what's happening
sudo systemctl status thermald
```

#### ZRAM not active
**Diagnosis**:
```bash
cat /proc/swaps  # Should show /dev/zram0
lszram           # Show ZRAM details
```

**Solution**:
```bash
sudo systemctl restart zramswap
```

#### Battery draining fast
**Diagnosis**:
```bash
sudo powertop                 # inspectar (no deja nada cambiado)
tlp-stat -b                   # batería: qué aplica TLP
sudo auto-cpufreq --monitor   # solo si lo instalaste a mano (ver nota)
```

**Nota (diseño del repo)**: TLP es el **único** gestor de energía. `auto-cpufreq`
compite con él (pisaba el EPP y los sysctl del repo, AUDIT §13) y el instalador lo
retira; `powertop --auto-tune` también compite y solo se usa como prueba manual.

---

### Unattended Upgrades

#### Reboot not happening after updates
**Diagnosis**:
```bash
# Check if reboot is required
cat /var/run/reboot-required

# Check unattended-upgrades config
grep "Automatic-Reboot" /etc/apt/apt.conf.d/50unattended-upgrades
```

**Solution (decisión del dueño, ronda 12)**: el reinicio automático va **apagado**
(`//Unattended-Upgrade::Automatic-Reboot "false";`). Un reinicio a deshoras sin
nadie delante puede dejar trabajo sin guardar, y a los amplificadores CS35L41 a
veces solo los cura un apagado completo. Cuando el sistema avise de que hace falta
reiniciar, reinicia tú: `systemctl reboot`.

#### Want to disable auto-reboot temporarily
```bash
sudo nano /etc/apt/apt.conf.d/50unattended-upgrades
# Descomenta y deja:  Unattended-Upgrade::Automatic-Reboot "false";
```
(No uses `touch /var/run/reboot-required`: ese archivo **pide** el reinicio, no lo
bloquea. La versión anterior de esta guía lo decía al revés.)

---

## Mensajes nuevos (ronda 12): qué significan y qué hacer

Desde la ronda 12 los servicios no se quedan mudos cuando falta algo: lo escriben
en su diario la primera vez y luego espaciado, y siguen buscando hasta que aparece.

| Mensaje (en el diario de…) | Qué pasa | Qué hacer |
|---|---|---|
| `adaptive-brightness: ERROR: sensor de luz … no encontrado` (zenbook-adaptive-brightness) | El sensor ALS aún no aparece en `/sys/bus/iio/devices`; el brillo no se adapta mientras tanto | Suelo aparece solo al poco. Si persiste: `ls /sys/bus/iio/devices/iio:device*/name` |
| `adaptive-brightness: ERROR: retroiluminación principal no encontrada` | No hay panel eDP-1 ni `intel_backlight`; el servicio espera | `ls /sys/class/backlight/` y `journalctl -k -b \| grep -i -E 'i915\|xe'` |
| `thermal-monitor: ERROR: sensor de temperatura no encontrado` (zenbook-thermal) | Sin zona `x86_pkg_temp`/`TCPU` no se cambia el perfil | `for z in /sys/class/thermal/thermal_zone*/type; do echo "$z: $(cat $z)"; done` |
| `thermal-monitor: ERROR: no se pudo escribir el perfil` | `sudo -n tee` falló en `platform-profile` (sin regla sudo o archivo rechazado) | `zenbook-sudoers.sh --check`; probar `sudo -n true` |
| `Profile: … -> …` cada 30–40 s en `zenbook-thermal.log` (el ventilador sube y baja) | El revisor térmico viejo (v4) decidía sobre una sola lectura, y la temperatura salta 62 ↔ 96 °C entre lecturas | Desplegar (v5 decide sobre la media de 15 s y exige que se sostenga); ver «Fan speeds up and down» en Thermal |
| `AVISO: sensor de luz (als) no encontrado` (zenbook-kb-backlight.log) | La luz del teclado se trata como en oscuridad mientras no haya sensor | Igual que el ALS del brillo |
| `zenbook-duo: WARNING: no se puede leer /sys/bus/usb/devices` | El demonio no confunde «no pude mirar» con «teclado quitado»; no cambia de pantalla | Suele ser transitorio al despertar |
| `brightness-sync: ERROR (N): sin vigilar la retroiluminación principal` | El vigilante perdió de vista el panel; reintenta cada 5 s y avisa cada 5 min | `ls /sys/class/backlight/`; `command -v inotifywait` |
| `mic-boost: impulso NO aplicado` | PipeWire no expuso el micrófono en 90 s | `pw-dump \| grep -i -A3 'Mic1__source'`; relanzar `mic-boost.sh` |
| `ERROR: Resume: no se pudo encender la luz del teclado` (zenbook-kb-backlight.log) | El teclado no volvió por Bluetooth a tiempo, o su dispositivo (`hidraw`) no es accesible | Ver `bk.py 1; echo $?` con el teclado desprendido |
| `Bluetooth hidraw no usable: … Permission denied` (bk.py) | El usuario no puede abrir el dispositivo HID del teclado suelto: falta la regla udev (el nodo nació antes) o no está en el grupo `input` | Volver a desplegar (re-aplica la regla a los nodos existentes); `id -nG \| grep input` |
| `org.bluez.Error.NotAuthorized` (bk.py) | Se intentó por D-Bus, el último recurso: BlueZ reserva el servicio de teclado y no deja escribirlo. Solo sale si el camino del núcleo no funcionó | Mirar la línea anterior («Bluetooth hidraw no usable: …»): ahí está la causa |
| `no se pudo leer el diario del kernel` (webcam-diagnose, wifi-diagnose) | Sin root no se lee `dmesg` (`kernel.dmesg_restrict=1`); el diagnóstico no da un «sin errores» de oídas | Ejecutar con `sudo` |
| `autoremove OMITIDO: la simulación retira «linux-image-…»` (weekly-maintenance.log) | apt iba a quitar el kernel en uso o el de respaldo: no se retira nada | Nada: es la protección. Ver kernels con `dpkg -l 'linux-image-*'` |
| `ERROR: sin bus de sesión` (oled-protect) | Se lanzó sin la sesión gráfica del usuario (p. ej. como root directo) | Lanzarlo como el usuario: `sudo -u <usuario> oled-protect.sh` |
| `RESUMEN: N error(es) sin resolver` (zenbook-doctor.log) | Una unidad no arrancó, el mapeo táctil o los atajos no se pudieron re-aplicar, la regla de sudo no se pudo regenerar, o los amplificadores están atascados | Mirar la línea `ERROR:` justo antes en el mismo diario. Los amps solo se curan con apagado completo |
| `mic-boost: ERROR: … quedó en channelVolumes=[…] (algo lo pisa)` | Se envió el impulso y otra cosa devolvió el volumen (p. ej. el gestor de sesión) | `pw-dump \| grep -A12 'Digital Microphone'`; el doctor vuelve a intentarlo en su pasada |
| `Mic boost NOT applied this session` (zenbook-health-check) | El impulso del micrófono todavía no está en esta sesión | Esperar a la pasada del doctor (15 min) o `sudo systemctl start zenbook-doctor.service` |
| `LISTO CON FALLOS` (deploy.sh) | Un servicio no se reinició o el revisador de salud marcó errores; las líneas ❌ de arriba dicen cuál | Seguir esa línea: `systemctl status <unidad>` |

**Todo en una pasada**: `./scripts/test-all.sh` (hermético, sin tocar el hardware).

---

## Getting Help

1. Check logs:
```bash
sudo journalctl -xe
dmesg | grep -i "error\|fail\|asus"
```

2. Run diagnostics:
```bash
sudo /usr/local/bin/system-health.sh  # Full system check
sudo /usr/local/bin/ssd-health.sh     # SSD health
fn-lock.sh                             # Fn-lock status
```

3. Check service logs:
```bash
journalctl -u zenbook-light-monitor -f   # Backlight
journalctl -u zenbook-thermal -f         # Thermal
journalctl -u zenbook-duo -f             # Daemon
```

4. Open issue: https://github.com/carlosh7/asus_UX8406MA/issues