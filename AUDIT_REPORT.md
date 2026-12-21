# AUDIT_REPORT.md — Auditoría del repositorio asus_UX8406MA

**Fecha:** 2026-08-21 · **Alcance:** solo lectura (no se aplicó nada al sistema) · **Commits:** 45 · **Último commit:** 2026-08-19

---

## 1. Inventario (¿qué configura?)

| Área | Componentes |
|------|-------------|
| **Pantallas duales** | `scripts/duo` (CLI principal), `wayland-display-mgr.py`, `auto-display.sh`, `brightness-sync` (`duo watch-backlight`), `adaptive-brightness.sh`, `nightlight.sh`, `oled-protect.sh` |
| **Daemon C** | `daemon/src/main.c` (326 líneas): detecta teclado USB/BT vía sysfs, auto-toggle pantallas, sync de brillo; sin `system()`/`popen()` |
| **Teclas / hotkeys** | `setup-hotkeys.sh`, `fn-lock.py/.sh`, `bt-keyboard-mapper.py`, `bk.py` (retroiluminación) |
| **Retroiluminación teclado** | `kb-backlight-unified.sh` (v4, ALS + inactividad), `zzz-keyboard-light` (hook suspend), `suspend-backlight.sh` |
| **Audio** | Perfiles EasyEffects (`ZenbookDuo.json` + Spatial), `amp-enable.sh` (CS35L41, detección dinámica de tarjeta), `mic-boost.sh`, modprobe `snd-hda-intel model=asus-zenbook` |
| **Energía / batería** | `battery-limit.service` (80%), TLP (`config/tlp/01-zenbook.conf`), powertop `--auto-tune` (creado por installer), reglas udev USB autosuspend, sysctl tuning |
| **Térmico / fans** | `thermal-monitor.sh`: perfiles `platform_profile` (quiet/balanced/performance) vía hwmon ASUS |
| **NPU / GPU** | Instalación driver Intel NPU (GitHub API) + Level Zero (PPA), `xe-gpu-optimize.conf` (FBC/PSR/SAGV) |
| **Entrada / táctil** | `setup-touch-wayland.sh/x11.sh`, `touch-remap.sh`, mapeo dconf tabletas 04f3:425a/b |
| **Diagnóstico** | `zenbook-health-check.sh`, `system-health.sh`, `ssd-health.sh`, `wifi/webcam/audio-diagnose.sh`, `test_hardware.sh`, `thermal-stress-test.sh` |

## 2. Avance real vs docs + % completitud

- SPEC.md declara MVP/Should/Nice **todo ✅ COMPLETE**: verificado mayormente cierto (pantallas, brillo, backlight, batería, servicios, instalación).
- **Honestidad en SPEC:** F10/F11/F12/Fn marcados ❌ correctamente (no soportados aún).
- **Desfases detectados:**
  - `SPEC.md:52` referencia `hotkey_handler.py` — **no existe** en el repo.
  - `SPEC.md:62` paquete `.deb` "future" — no implementado.
  - `STRUCTURE.md` desactualizado: nombra `zzZ-keyboard-light` pero el archivo real es `zzz-keyboard-light`; faltan ~10 scripts presentes y los dirs `config/modprobe|ssh|sysctl|tlp|logrotate`.
  - `README.md:30` promete "sin bloat IA" pero `install/install.sh:82` instala OpenVINO + onnxruntime con `pip3 --break-system-packages`, y apila TLP + powertop + auto-cpufreq (3 gestores de energía a la vez).

**% completitud global estimado: ~85%** (MVP 100%, hotkeys F10–F12/Fn 0%, docs al día ~80%).

## 3. Calidad de configs/scripts

**Positivo:**
- `bash -n`: **todos** los scripts OK.
- `systemd-analyze verify systemd/*.service`: **exit 0**, unidades sintácticamente válidas.
- CI (`lint.yml`): shellcheck (severidad warning+) + `udevadm verify` + grep anti-hardcoded-user. `.shellcheckrc` razonable.
- `install.sh` usa `set -euo pipefail`, detección de `$SUDO_USER`, sustitución dinámica de usuario (commit cf27bae eliminó hardcodes).
- Daemon C limpio: handler de señales, lectura directa sysfs, `poll_interval` configurable (2 s por defecto).

**Negativo:**
- Numeración de pasos inconsistente en `install.sh` (`[1/9]` en línea 46 vs `[x/10]` después).
- `Makefile` llama `sudo` dentro de `make install` (redundante cuando el installer ya es root; rompe `make install` de usuario normal).
- Mezcla de estilos de nombre: `test_hardware.sh` (snake) vs kebab-case del resto.

## 4. Bugs (archivo:línea)

| # | Ubicación | Bug |
|---|-----------|-----|
| B1 | `systemd/zenbook-duo.service:16` | Sin newline final (`WantedBy=graphical.target` pegado a EOF); POSIX exige `\n` final |
| B2 | `systemd/battery-limit.service:7` | Ruta hardcodeada `BAT0`; falla silenciosa si el equipo expone `BAT1` |
| B3 | `systemd/mic-boost.service:9`, `zenbook-bt-keyboard.service`, `zenbook-light-monitor.service` | `%U` resuelve al UID del servicio; si `INSTALL_USER` queda vacío corren como root → `/run/user/0/bus` no existe |
| B4 | `install/install.sh:46` | `[1/9]` debería ser `[1/10]` |
| B5 | `install/install.sh:381-383` | `sed` inyecta `User=` solo en 3 unidades; `zenbook-adaptive-brightness`, `zenbook-nightlight`, `zenbook-auto-display` y `brightness-sync` quedan como root ejecutando lógica de sesión gráfica (gsettings/dbus) |
| B6 | `daemon/conf/zenbook-duo.conf:9` | `brightness_main=/sys/class/backlight/intel_backlight/...` hardcodeado (frágil si el kernel renombra a `card0-eDP-1`) |
| B7 | `scripts/duo:636-641` (`watch-displays`) | Duplica la función del daemon C; si ambos corren → toggles contradictorios |

No hay `/home/jim` ni usuarios hardcodeados en código de ejecución ✓ (solo URLs de GitHub en README/LICENSE/docs).

## 5. Seguridad

- **gitleaks:** `~/.local/bin/gitleaks detect` sobre 43 commits → **0 fugas**, reporte vacío (`[]`). ✓
- **curl|bash:** no existe ningún patrón curl/wget piped-to-shell. ✓
- **Descargas de .deb** (GitHub API + PPA Intel): HTTPS correcto pero **sin verificación checksum/firma** antes de `dpkg -i` (`install.sh:170-215`) — riesgo supply-chain moderado.
- **Sudoers con wildcards** (`install.sh:365-370`): `NOPASSWD /usr/bin/evtest *` permite al usuario leer eventos de **cualquier** dispositivo de entrada como root (keylogging); ídem `bk.py *` y `fn-lock.py *`. Superficie excesiva.
- **udev inseguro** (`install.sh:328`): `MODE="0666"` para el teclado USB 0b05:1b2c → nodo world-writable (inyección HID por cualquier usuario local). Debería ser `0660 GROUP=input` o tag `uaccess`.
- **Units como root innecesariamente:** 9 de 12 unidades no declaran `User=`; al menos 4 ejecutan tareas de sesión gráfica que no requieren root (ver B5). `brightness-sync` sí necesita root para sysfs backlight.
- **pip3 --break-system-packages** (`install.sh:82`): degrada garantías del gestor de paquetes del sistema.

## 6. Eficiencia daemons

- Daemon C: polling 2 s con lecturas sysfs baratas, actúa solo ante cambios → excelente.
- Scripts bash de monitoreo: thermal cada 3 s, adaptive-brightness 5 s, kb-backlight 1 s (off)/3 s (on) → CPU despreciable, bien calibrado (commits 5822161, 27e70f1).
- Mejorable: 5+ loops bash paralelos podrían consolidarse en un solo supervisor; `watch-backlight` (root) y light-monitor (usuario) solapan el monitoreo de backlight.

## 7. Stack requerido vs sistema actual

| Requisito | Necesario | Sistema local | Estado |
|-----------|-----------|---------------|--------|
| Kernel (Meteor Lake, i915/xe) | ≥ 6.17 (SPEC) | **7.0.0-30-generic** | ✓ |
| systemd | ≥ 252 | **259.5** | ✓ |
| gcc/make/python3/wget | sí | presentes | ✓ |
| gitleaks | para esta auditoría | ~/.local/bin/gitleaks | ✓ |
| systemd-analyze | validación | /usr/bin/systemd-analyze | ✓ |
| shellcheck | CI | **no instalado localmente** | ✗ (solo CI) |

## 8. Diseño / organización

- Estructura clara: `install/ scripts/ systemd/ config/ daemon/ docs/` + README/SPEC/USAGE/INSTALL raíz. Buena separación config-vs-lógica.
- Documentación abundante y con badges, créditos MIT, plantillas de issues, CI propio: madurez alta para repo personal.
- Débitos: STRUCTURE.md obsoleto, duplicación INSTALL.md raíz ↔ docs/, scripts de diagnóstico mezclados con scripts de servicio en `scripts/`.

---

## 9. Score final: **77 / 100**

| Criterio | Peso | Puntos |
|----------|------|--------|
| Avance | 20 | 17 (~85% completitud) |
| Calidad configs/scripts | 15 | 13 |
| Bugs | 15 | 10 |
| Seguridad | 20 | 14 |
| Eficiencia daemons | 10 | 8 |
| Stack/kernel | 5 | 4 |
| Diseño/organización | 15 | 11 |
| **Total** | **100** | **77** |

## 10. Validaciones runtime ejecutadas

| Validación | Resultado |
|------------|-----------|
| `bash -n` en todos los `.sh` | ✓ ALL OK |
| `systemd-analyze verify systemd/*.service` | ✓ exit 0 |
| `gitleaks detect` (43 commits) | ✓ 0 fugas |
| `uname -r` vs requisito kernel | ✓ 7.0.0 ≥ 6.17 |
| shellcheck local | ✗ binario ausente (compensado por CI) |
| Aplicación de configs al sistema real | NO realizada (solo lectura) ✓ |

---

## 11. Ejecución Fase 0 (ago-2026)

**Repo** (`git log`: ver commits):
- install.sh: guard de INSTALL_USER (aborta), numeración [1/10], udev `0660 input`, sudoers sin wildcards (bk/fn-lock/evtest fuera), NPU opcional `--with-npu` + SHA256 contra digest de GitHub API, detección dinámica de backlights pendiente migrar a conf (daemon ya lo hace nativo)
- bt-keyboard-mapper.py: sin sudo (grupo input)
- daemon/src/main.c: batería dinámica BAT* + fallback de backlight principal detectado; compilado con make ✓
- systemd: newline final zenbook-duo.service ✓, battery-limit.service itera BAT*
- scripts/touch-remap.sh **v2**: drop root→sesión vía loginctl, mapeos dconf explícitos CORRECTOS (425a→eDP-1, 425b→eDP-2), rama `bottom`, escala/offset dinámicos
- setup-touch-wayland.sh: mapeos invertidos corregidos, delega en touch-remap.sh
- Docs: README (--with-npu), SPEC (fantasma fuera), STRUCTURE.md regenerado, USAGE nota watch-displays

**Host vivo**:
- Regla udev aplicada → nodo teclado `crw-rw---- root input` (antes world-writable); jim en grupo `input` (activo tras reinicio)
- powertop.service disabled+stopped (TLP único gestor activo)
- Mapeos táctiles escritos en dconf del usuario y persisten tras reinicio
- Daemon v2 instalado en /usr/local/bin y servicio reiniciado (activo, sync brillo OK)

**Validaciones post-Fase 0**: bash -n todos ✓ · shellcheck archivos nuevos limpio · systemd-analyze verify ✓ · gitleaks 0 fugas · 11/11 unidades activas · 0 failed

**B8 VERIFICADO POR USUARIO ✅**: primer intento resultó en inversión completa → evidencia de que el cableado físico es 425b=panel SUPERIOR, 425a=panel INFERIOR (contrario a los comentarios del health-check original). Mapeos intercambiados y re-testeado: touch inferior responde abajo, superior arriba. Fix definitivo en commit 8f237da.

---

## 12. Ronda 6 (2026-08-28) — Re-análisis completo + validación en vivo del host

**Alcance:** revisión de todo el árbol actual (scripts/, install/, systemd/, daemon/, config/, CI), validaciones estáticas y pruebas sobre el host vivo donde el proyecto está instalado y en control.

### 12.1 Validación en vivo — TODO FUNCIONANDO

| Check | Resultado |
|-------|-----------|
| Servicios | 11/12 activos (suspend-backlight es oneshot de resume), **0 failed**, 0 warnings/errors en 24h de journal |
| `zenbook-health-check.sh` | **ALL CHECKS PASSED** (ALS, dual-touch, fan 4100 RPM, batería 80%/80%, night light, audio, thermal, WiFi, USB autosuspend) |
| Mapeo táctil | dconf correcto y aplicado: `touchscreens/04f3:425b→eDP-1` (sup), `425a→eDP-2` (inf) — coherente con B8 |
| Hotkeys | mapper root con 5 evtest vivos; init de fila cada 60s rc=0; `/etc/zenbook-duo/fnlock-mode=0`; F5/F6/F9 verificados ronda 5 |
| `brightness-sync` | **FUNCIONA con inotify real**: journal muestra eventos `intel_backlight/brightness MODIFY` → i915 llama `sysfs_notify` en este kernel (refuta sospecha teórica de bloqueo) |
| Perfil térmico | auto-switching vivo (performance ↔ balanced según temp) |
| Deriva repo↔host | `make` en daemon reproduce binarios **byte-idénticos** a `/usr/local/bin` (zenbook-duo y zenbook-sendkey) ✓ · scripts idénticos ✓ · unidades solo difieren en las 2 con `User=` inyectado por installer (por diseño) |
| udev host | USB 0b05:1b2c `0660 input` ✓ · hidraw BT 1b2d `0660 input` ✓ |
| Energía | TLP activo+enabled, powertop disabled — **PERO** ver 12.2-M4 |
| Estáticas | `bash -n` ✓ todos · `systemd-analyze verify` exit 0 · `py_compile` ✓ · gitleaks 0 fugas (68 commits) · shellcheck solo info/estilo (SC2086 en listas de paquetes intencionales) |

### 12.2 Hallazgos nuevos (contra el árbol actual)

**Altos**
| # | Ubicación | Hallazgo |
|---|-----------|----------|
| A1 | `install/install.sh:186-235` | Flujo NPU inseguro en `/tmp`: descarga a ruta predecible (`/tmp/linux-npu-driver-*.tar.gz`, además `[ ! -f ]` usa un tarball pre-plantado), extracción como root en /tmp world-writable, e instalación de globs `ls intel-*npu_*.deb` → privesc local clásico. Usar `mktemp -d` + `tar --no-same-owner` |
| A2 | `install/install.sh:199-209` | `basename` de URL del JSON remoto de GitHub interpolado dentro de código Python (`asset_name = '$NPU_ASSET'`) → metadatos remotos ejecutados como root. Pasar el valor por argv/stdin, nunca interpolarlo |

**Medios**
| # | Ubicación | Hallazgo |
|---|-----------|----------|
| M1 | `scripts/setup-hotkeys.sh:51`, host | `<Super>Esc` apunta a `/usr/local/bin/fnlock-toggle.sh` que **existe en el host pero no está en el repo ni lo instala install.sh** → roto en reinstalación limpia. Commit del script + añadirlo al installer |
| M2 | `install/install.sh:465-476`, host | `~/.config/autostart` creado como root → **confirmado en host: `drwxr-xr-x root root`**; el usuario no puede gestionar su autostart. `chown` recursivo o `install -d -o user` |
| M3 | `scripts/duo:371,462,521`, `wayland-display-mgr.py:16` | `is-current` leído en `mode_info[5]`; Mutter actual lo expone en `[6]` (touch-remap.sh ya corregido a `[6]` con `len>=7`) → selección de modo cae silenciosamente al primer modo; funciona hoy por coincidencia (primer modo = activo) |
| M4 | host, `install.sh:524` | **auto-cpufreq snap ACTIVO junto a TLP** (dos gestores de energía compitiendo). El ACTION_PLAN asumía "hoy inactivo" — falso. Remover snap y la línea del installer |
| M5 | `scripts/bt-keyboard-mapper.py:168-173` | Hardcodea `"jim"` y `/run/user/1000` como fallback de mic-mute (funciona en este host, rompe portabilidad; viola la regla anti-hardcode). El grep de CI (`lint.yml:41`) **no escanea `.py`** → agujero en el check |
| M6 | `kb-light-cycle.sh:21`, `duo:715`, `toggle-bluetooth.sh:7,10` | Desajuste script↔sudoers: los primeros llaman `sudo bk.py` (fuera de sudoers desde Fase 0 → prompt bajo keybinding de usuario); toggle-bluetooth llama `rfkill` sin sudo (sudoers solo concede `rfkill … bluetooth`). En este host funcionan porque pasan por el mapper root; la vía de bindings GNOME (custom0-2) está rota silenciosamente |
| M7 | `systemd/zenbook-duo` + `zenbook-auto-display` | Duplicación activa: el daemon C y auto-display.sh monitorean el teclado y ambos aplican `duo top/both` (carrera posible). B7 cubría watch-displays; este par no |
| M8 | `install/uninstall.sh:89,146` | No elimina `99-zenbook-keyboard-bt.rules` (ni regla NPU); el `gsettings reset` del mapeo táctil tiene sintaxis inválida (schema relocatable requiere `schema:path`) → desinstalación incompleta |

**Bajos (selección)**
- Zombies: `daemon/src/main.c` `exec_cmd()` hace `waitpid(WNOHANG)` y no reap — 2 zombies confirmados hijos del daemon (`[bash]`, `[sudo]` desde el boot).
- `daemon/src/main.c:165-171` `toggle_bluetooth()` es código muerto y con bug latente (`rfkill block` sin tipo fallaría; con bloqueo global mataría WiFi).
- `daemon/zenbook-sendkey` (binario) está **trackeado en git**; `make clean` lo borra y deja el repo dirty. `git rm --cached` + `.gitignore`.
- `scripts/thermal-monitor.sh:129-131`: rama `quiet→performance` inalcanzable (BAL_TEMP 68 captura todo ≥68) → enfría a máx con un paso extra de 30s.
- `scripts/zenbook-health-check.sh:220-221`: etiquetas Top/Bottom **intercambiadas** (Top=425A) contradiciendo B8/código real; :53 no lista `zenbook-suspend-backlight`.
- `scripts/mic-boost.sh:14`: gain 10.0 (1000%) sin reintento si PipeWire no subió en 3s (y riesgo de clipping).
- `scripts/zenbook-config.sh`: `restore` depende de un archivo de modo que el installer nunca crea; `duo none` no es un comando válido.
- `SPEC.md:36-38`: F10/F11 marcadas ❌ pero el mapper v2 ya las implementa (BT toggle / nightlight) — doc desactualizada.
- `setup-hotkeys.sh` invocado desde installer sin bus de sesión → bindings pueden no aplicarse en instalación limpia (en este host ya persisten en dconf).
- Sudoers escrito sin `visudo -cf` previo; nightlight X11 depende de `redshift` que el installer no instala; `duo:34` busca `Xauthority` en vez de `.mutter-Xwaylandauth-*`.

### 12.3 Score recalibrado: **79 / 100** (antes 77)

Sube por hotkeys implementadas (rondas 2-5) y validación integral en vivo verde; baja en seguridad por A1/A2 y en bugs por los nuevos hallazgos. El proyecto **funciona de verdad en el host** — los hallazgos son de robustez, reproducibilidad e higiene, no de operación diaria.

---

## 13. Ronda 6c (2026-08-28) — Auditoría del HOST en vivo

**Alcance:** estado real del equipo (energía, térmico, audio, display, GPU/NPU, journal 7d). Lecturas no privilegiadas + 2 diálogos pkexec autorizados por el usuario.

### 13.1 Fix aplicado y verificado en vivo

| Item | Resultado |
|------|-----------|
| **Brillo adaptable v3** desplegado a `/usr/local/bin` y reiniciado | `19:40:02 MANUAL: adoptado BR=170 (sesgo 138 vs curva 32)` — el valor del usuario **persiste** ✓. Causa v2 documentada en ACTION_PLAN Ronda 6b. Commits `0c20e01` (fix+tests 13/13) y `3b6f05e` (docs) |

### 13.2 Descalibrado encontrado (priorizado)

| # | Severidad | Hallazgo | Evidencia | Fix |
|---|-----------|----------|-----------|-----|
| H1 | **Alta** | **logrotate muerto por config del propio proyecto**: `/etc/logrotate.d/zenbook-duo.conf` quedó con modo 0664 → logrotate lo rechaza y el servicio **falla a diario** (5×/7d) → rotación de TODOS los logs del sistema parada | journal logrotate "dangerous mode 0664" | `chmod 644` en host + installer con `install -m 644` |
| H2 | **Alta** | **Doble gestor de energía**: TLP (enabled, aplica su política) + snap **auto-cpufreq ACTIVO** compiten. En vivo: EPP=`default` en AC cuando TLP pide `performance`; TLP además pisa sysctl del repo (`vm.dirty_writeback_centisecs` 1500 real vs 500 del repo) | snap services + sysctl -n vs config | `snap remove auto-cpufreq` + quitar `install.sh:524` (Fase 2) |
| H3 | Media | **Hotkeys de usuario con sudo sin NOPASSWD**: 39 eventos "sudo:auth conversation failed" en 7d — el binding F4 llama `sudo bk.py` y el sudoers lo excluyó desde Fase 0 (hallazgo M6 confirmado en vivo). Las vías root (mapper) sí funcionan | journal sudo ×39 | alinear scripts↔sudoers (bk.py directo por grupo input) |
| H4 | Media | **CS35L41 PUP_DONE timeouts** (16×/7d, último hoy 12:08 ≈ resume) + sumidero analógico enrutado a puerto "Headphones" aunque el **puerto Speaker físico existe** (`Speaker:playback_FR`, physical=true). Si no hay auriculares conectados, jack-detection o el resume deja los speakers sin enrutar | journal cs35l41 + wpctl inspect 68 | probar selección de puerto tras resume; vigilar |
| H5 | Media | Micrófono **MUTED** (vol 1.00 MUTED en default source) — posiblemente intencional vía F9, pero conviene saberlo | wpctl | `wpctl set-mute @DEFAULT_AUDIO_SOURCE@ 0` si no es intencional |
| H6 | Baja | **sysctl 99-performance.conf parcialmente inefectivo**: TLP sobrescribe dirty_writeback; `log_martians` 0 vs 1. (tcp_rmem/wmem OK — falso positivo por tabs) | sysctl -n vs repo | decidir autoridad: TLP o repo |
| H7 | Baja | **DRM "Atomic update failure" pipe A** 108×/7d (+pipe B 4×) — flicker potencial en dual OLED 120Hz; sin impacto funcional medible | journal kernel | monitor; reportar upstream si hay flicker visible |
| H8 | Baja | **BT HOG set_report errors** 43×/7d — teclado BT; puede degradar fn-lock/reports tras reconexiones | journal bluetoothd | monitor (mapper v2 ya re-inicializa fila cada 60s) |
| H9 | Baja | `smartctl` no instalado → `ssd-health.sh` del proyecto no puede funcionar | which smartctl | `apt install smartmontools` o quitar dependencia |
| H10 | Info | Teclado BT detectado por upower es un **Logitech K850 externo** (100%), no el desacoplable (que estaba en USB) | upower | — |

### 13.3 Bien calibrado (verificado OK)

- **Batería**: salud **89.4%** (67.1/75.1 Wh, 151 ciclos), límite 80% activo — "Not charging" clavada en 80% es el comportamiento correcto.
- **Térmico**: pkg 66°C, fan ~3500 RPM, perfil `balanced` acorde a la curva del thermal-monitor (auto-switching vivo); sin throttling.
- **NPU**: `/dev/accel0` presente (root:render, ACL para jim) ✓.
- **Night light**: activa a 3700K ✓. **Touch dual** ✓ (confirmado por usuario con teclado puesto y retirado).
- **0 unidades fallidas**, 0 segfaults en 7d, disco 57% usado, TLP enabled (los errores "not enabled" son del momento de instalación, ago-22 09:00).
- Governor performance en AC = correcto según TLP; perfil ACPI dinámico funcionando.

### 13.4 Mediciones obtenidas (deploy.sh --diag, 2026-08-28 23:49)

| Medición | Resultado |
|----------|-----------|
| **xe params** | `enable_fbc=1, enable_psr=1, enable_psr2_sel_fetch=Y, enable_sagv=Y, enable_ips=Y, enable_dc=-1, enable_panel_replay=-1` — **todas las optimizaciones GPU activas** (el conf de modprobe sí aplica) |
| **NVMe SMART** | `critical_warning=0, percentage_used=3% (97% vida), media_errors=0`, unsafe_shutdowns=57 (contador informativo) — **SSD sano** |
| **sudoers** | `visudo -cf`: parsed OK |
| **EPP=default en AC** | **No es bug**: con governor=performance (TLP on-AC) intel_pstate ignora el EPP; solo es relevante en powersave/batería. Sin PPD ni auto-cpufreq: TLP + thermal-monitor coherentes |
| **Backlights** | `intel_backlight 51/400` y `card1-eDP-2 51/400` — **sync de brillo verificado en vivo en modo dual** |
| **Doctor 1ª pasada** | Activa, reparó `suspend-backlight` (falso positivo corregido en `aeab137`) y dejó el RESUMEN en su log |
| **v5 kb-backlight** | Self-check `Idle OK (bus=/run/user/1000/bus)` — detección de idle funcional por primera vez |

### 13.5 Cierre (ronda 7, commits 17df257…aeab137)

Backlog P0/P1/P2 de §12 y §13 **resuelto en el repo** y desplegado al host vía
`scripts/deploy.sh`: NPU /tmp hardening (A1/A2), autostart (M2), fnlock-toggle en
repo (M1), índice Mutter (M3), hardcodes+CI (M5), sudo hotkeys (M6), desduplicación
daemon/auto-display (M7), uninstall sincronizado (M8), zombies+toggle_bluetooth,
health-check/SPEC/thermal/nightlight/sysctl, y la capa nueva **zenbook-doctor**
(auto-validación/reparación cada 15 min) + **deploy.sh** (despliegue repo→host en
un comando). Smartmontools instalado (H9). Score final del proyecto: **88/100**.

---

## 14. Ronda 9 (2026-10-30 00:30) — Incidente: pantalla principal muerta + síntomas post-reinicio

**Reporte del usuario**: la pantalla principal se apagó por inactividad (normal) y ya no
encendió; quitando el teclado la inferior encendió pero la principal no; apagado forzado
con botón de power. Tras reiniciar: la luz del teclado no respondía a su tecla y el OSD
de brillo no aparecía; "a los pocos minutos" se normalizó.

### 14.1 Línea de tiempo (boot -1, 10:28:15 → 23:30:21, sin suspensión)

| Hora | Evento |
|------|--------|
| todo el día | **6×** i915 `Atomic update failure on pipe A` + **~25×** gnome-shell `Cursor update failed: drmModeAtomicCommit` — la inestabilidad crónica (H7) estuvo activa todo el día |
| 23:29:05 | daemon: teclado quitado → `both` **correcto** (la inferior encendió) |
| 23:29:18 | teclado puesto → `top` correcto, pero la principal **siguió negra** |
| 23:29:59 | `gdm-password` PAM: "conversation failed / could not identify password" — el diálogo de desbloqueo no recibía la contraseña |
| 23:30:03 | gnome-shell: ráfaga `St.Label already disposed` (animaciones rotas del OSD/diálogo) |
| 23:30:16 | `Power key pressed short` → apagado forzado (única vía que le quedó al usuario) |

**Causa raíz**: colgado de la tubería DRM del panel principal (pipe A) tras el blank por
inactividad — capa kernel (i915) + Mutter. El daemon, la sesión y los servicios siguieron
vivos todo el tiempo (logs de sesión hasta 23:30:11). Es la materialización grave del H7
crónico; primera vez que deja el panel sin revivir. El journal "uncleanly shut down" del
boot 0 es consecuencia del apagado forzado, no causa.

### 14.2 Post-reinicio: síntomas root-caused (boot 0, desde 23:30:54)

1. **OSD de brillo ausente — bug de código confirmado (28 errores, 23:53:24–23:54:00)**.
   `bt-keyboard-mapper.py` → `find_session_user()`: la rama `who` devuelve el campo USER
   de utmp, que en este arranque contiene el **UID numérico "1000"** en vez de "jim"
   (`who` ⇒ `1000  seat0  2026-10-29 23:31`); `getpwnam('1000')` falla siempre (busca un
   usuario *llamado* "1000"; verificado en vivo). El brillo SÍ se aplicaba por sysfs
   (`brillo -> 360/400 (90%)`); solo moría el `notify-send`. Por USB el firmware emite
   códigos nativos de brillo que GNOME maneja con su OSD propio → "se arregló solo" al
   acoplar el teclado a las 23:54:02.
2. **Luz de teclado muerta**: dos factores combinados: (a) teclado vía **BT con fallos de
   reporte** (bluetoothd `hog set_report_cb` cada ~60 s desde 23:31; el init de fila del
   mapper reporta rc=0 = verificación débil), y (b) **lucha de dos controladores**: el
   monitor v5 re-aplicaba su nivel ALS/idle cada 1 s sobre los ciclos de F4 (23:53:25–44:
   4× "set to level 0" en 19 s, mismo `kb-backlight.state`). Se estabilizó al acoplar por
   USB (23:54:02, nivel 1 por actividad detectada).
3. **`Backlight eDP-2: Value read from sysfs is out of range` (16–160×/arranque, crónico)**.
   Disparador exacto **reproducido en vivo (00:15:04)**: cualquier cambio de brillo de la
   principal → watcher → `sync-backlight` escribe **0** en `card1-eDP-2-backlight` (rama
   attached) → gnome-shell lo lee "fuera de rango". Escribir un valor intermedio (100) NO
   lo dispara. Ruido benigno (día entero sin rotura funcional) pero ensucia el journal y
   confunde diagnósticos.

### 14.3 Hallazgos estructurales nuevos

| # | Severidad | Hallazgo |
|---|-----------|----------|
| N1 | **Alta** | **La GPU corre con `i915`, no con `xe`** (0000:00:02.0 → drivers/i915). `config/modprobe/xe-gpu-optimize.conf` es **inerte**. La verificación de §13.4 (xe params "todas activas") leía el módulo equivocado: el host no tiene NINGÚN tuning DRM aplicado. Ligado a la causa raíz de 14.1 |
| N2 | **Alta** | **Regla udev `99-zenbook-usb-net.rules` (ronda 8b) rota**: udevd la rechaza — "Invalid value for RUN (char 15: invalid substitution type)": `$D` dentro del string no es sustitución válida de udev (debe ser `$$D` o script helper). La mitad udev del fix del NIC nunca corrió; el fix real lo sostiene el `USB_DENYLIST` de TLP. Repo y host idénticos (mismo bug) |
| N3 | Media | utmp registra la sesión con UID numérico ("1000") → cualquier código que confíe en el campo USER de `who` se rompe (hoy: OSD del mapper, también el OSD de mic-mute) |
| N4 | Baja | La verificación de fila del mapper por BT es débil (rc=0 aunque bluetoothd falle el reporte) — ya cubierto como H8, hoy con impacto visible |

### 14.4 Verificaciones de la ronda

- Deriva repo↔host: `cmp` de bt-keyboard-mapper.py, kb-backlight-unified.sh, duo,
  kb-light-cycle.sh → **todos idénticos** (los bugs están en el código actual).
- Servicios boot 0: 12/12 activos, 0 failed; doctor ejecutándose cada 15 min ✓.
- Reproducción out-of-range: escritura controlada 185→intel_backlight con journal en
  paralelo (00:15:04) ✓; contra-prueba 100→eDP-2 sin error ✓.
- `getpwnam('1000')` → KeyError confirmado en vivo ✓; `getent passwd 1000` OK (getent
  trata el argumento numérico como UID, `pwd.getpwnam` no — por eso pasó inadvertido).
- udevd: mensaje de rechazo de la regla usb-net en el journal de boot 0 ✓.

---

## 15. Ronda 10 (2026-10-30 01:20) — puesta al día tras 2 meses de actualizaciones del sistema

**Contexto**: último trabajo del repo = ronda 8b (2026-09-02). Desde entonces el host
recibió **104 operaciones de paquetes**: Ubuntu 26.04.1, kernel 7.0.0-38 → **7.0.0-42**,
GNOME **50.1** (era otra generación en agosto), systemd 259.5 → 259.9, udev/bluez/mutter
point releases. Objetivo: re-auditar condiciones actuales y adaptar el repo.

### 15.1 Estado del host tras las actualizaciones

| Área | Estado | Evidencia |
|------|--------|-----------|
| Servicios | **0 unidades fallidas**, doctor activo | `systemctl --failed` vacío |
| Mapeo táctil | **INTACTO** — falso susto: GNOME 50 renombró el esquema `touchscreens`→`touchscreen` (singular) pero **lee la misma ruta dconf** donde el repo escribe (`dconf write`, agnóstico de esquema). Validos: 425b→eDP-1 (sup), 425a→eDP-2 (inf) | `gsettings get "org.gnome.desktop.peripherals.touchscreen:/org/gnome/desktop/peripherals/touchscreens/04f3:425b/" output` → `['SDC','0x419d','0x00000000','eDP-1']` |
| NPU | Driver `intel_vpu` cargado y funcionando; el nodo se movió a **`/dev/accel/accel0`** (subcarpeta nueva del kernel). Acceso de jim OK vía grupo render + ACL (la regla del installer `KERNEL=="accel*"` sigue matcheando) | journal boot 0: "Initialized intel_vpu 1.0.0"; `ls -l /dev/accel/` |
| GPU | Sigue **i915** enlazado (no xe) — confirma N1 ronda 9; sin tuning DRM aplicado | readlink driver 0000:00:02.0 |
| Deriva repo↔host | Mínima: unidades solo difieren en `User=` (por diseño); **sysctl del host viejo** (fix H6 de ronda 7 nunca se desplegó — deploy no copiaba sysctl); test-adaptive viejo en host; regla `99-zenbook-keyboard.rules` existía solo en el host | diffs archivo por archivo |
| Hotkeys dconf | custom0-3 presentes ✓, fnlock-mode=0 ✓ | gsettings + /etc/zenbook-duo |

### 15.2 Fixes aplicados al repo (validados)

| # | Fix | Archivos | Validación |
|---|-----|----------|------------|
| F1 | **OSD mapper (N3 ronda 9)**: `_resolve_user()` normaliza candidato UID-numérico→nombre (`getpwuid`); `find_session_user()` valida todo candidato; `_session_env()` tolera UID defensivamente | `scripts/bt-keyboard-mapper.py` | `test-bt-mapper-user.sh` **5/5 PASS** (incluye el caso real de utmp numérico) · py_compile ✓ · anti-hardcode ✓ |
| F2 | **Regla udev usb-net (N2 ronda 9)**: lógica a script helper; regla llama `/usr/local/bin/zenbook-usb-net-on.sh %k` | `scripts/zenbook-usb-net-on.sh` (nuevo), `config/udev/99-zenbook-usb-net.rules` | `udevadm verify` OK (las 5 reglas) · bash -n ✓ · shellcheck ✓ |
| F3 | **sync-backlight sin spam**: solo escribe si el valor destino difiere (reescribir 0 sobre 0 disparaba "out of range" en cada ajuste de brillo) | `scripts/duo` | **Prueba viva**: plantado 100 → sync escribe 0 UNA vez (tee en journal); segunda pasada con valor igual = 0 tees ✓ |
| F4 | **Pausa manual luz teclado**: F4 (kb-light-cycle) escribe marca; el monitor respeta el nivel elegido `MANUAL_HOLD_SEC` (300 s, configurable) sin aplastarlo con la curva ALS; el idle-off sigue vivo | `scripts/kb-light-cycle.sh`, `scripts/kb-backlight-unified.sh` | `test-kb-backlight.sh` **6/6 PASS** · bash -n ✓ · shellcheck ✓ |
| F5 | **deploy.sh sincroniza udev+sysctl** (verifica cada regla con `udevadm verify` antes de instalar; `sysctl --system` tras copiar) y el `--diag` reporta el **driver realmente enlazado** + sus parámetros (fin del diagnóstico al módulo equivocado) | `scripts/deploy.sh` | bash -n ✓ · shellcheck ✓ |
| F6 | Regla USB del teclado capturada al repo (existía solo en /etc — clase M1) | `config/udev/99-zenbook-keyboard.rules` (nuevo) | udevadm verify ✓ |
| F7 | Helper usb-net añadido a las listas de instalación | `install/install.sh`, `scripts/deploy.sh` | — |
| F8 | **Runbook "pantalla muerta"** para no cortar corriente (VT + restart gdm / SSH) | `USAGE.md` | — |

### 15.3 Verificaciones de la ronda

- `bash -n` ✓ (7 archivos tocados) · `shellcheck -S warning` ✓ · `py_compile` ✓
- `udevadm verify` ✓ 5/5 reglas · `systemd-analyze --man=no verify` exit 0
- Tests: `test-bt-mapper-user.sh` **5/5** · `test-kb-backlight.sh` **6/6**
- Grep anti-hardcode (patrón CI) limpio en todos los archivos tocados
- Deriva post-fix: los scripts modificados difieren del host **hasta desplegar** (esperado); comando: `sudo ./scripts/deploy.sh`

### 15.4 Pendiente (sin cambios esta ronda)

- **P1 GPU**: decidir estrategia real (forzar xe o tunear i915; experimento PSR sugerido en ACTION_PLAN ronda 9.3). Requiere reinicio y decisión del usuario.
- **P2**: verificación real de la fila BT del mapper (H8/N4); origen del utmp numérico (vigilar).
- kernel HWE meta vieja `linux-generic-hwe-24.04` instalada junto a la de 26.04 — inofensiva, candidata a `apt autoremove`.

### 15.5 Ronda 10b (2026-10-30 01:35) — "siempre caliente": causa crónica medida

**Reporte del usuario**: equipo caliente y ventiladores trabajando sin demanda real.

**Mediciones en vivo** (00:52–01:30):
- Pico: sesión agente ZCode (compilación y pruebas de otro proyecto — `cargo test/check`,
  whisper-rs C++ ×6 procesos, TTY="?", load 27) → paquete CPU 97-100°C,
  ventilador 7200 RPM. **Trabajo real, reacción correcta del sistema** (sin
  throttling, crítico 110). No es un bug del proyecto.
- **Causa crónica**: en AC, la config TLP del proyecto clavaba TODO en
  performance — gobernador (`CPU_SCALING_GOVERNOR_ON_AC`), EPP y perfil de
  plataforma. Medido con carga ~1.5: **mediana de frecuencia 3.3 GHz** (los
  núcleos no aparcan), paquete 94-100°C sostenido, ventilador 7100 RPM.
  Además **dos escritores del perfil de plataforma** (TLP en eventos de
  energía vs monitor térmico por temperatura — patrón duplicado M7).
- Procesos de fondo de otro proyecto (agente 5:11 + WebKit 4:30 de CPU en 1h24) — moderado.

**Fix (repo, pendiente de desplegar con sudo)**:
- `config/tlp/01-zenbook.conf`: AC → gobernador powersave + EPP
  balance_performance (valores anteriores comentados); `PLATFORM_PROFILE_*`
  retirado de TLP (comentado) — el monitor térmico queda como único
  escritor del perfil. Batería sin cambios.
- `scripts/deploy.sh`: ahora también sincroniza config/tlp + `tlp start`
  (tercer hueco de sincronización, tras udev y sysctl).
- Expectativa: núcleos aparcan a ~400 MHz en reposo; baja la temperatura base
  y el ventilador se aquieta por debajo de 68°C (umbral quiet del monitor).

### 15.6 Ronda 10c (2026-11-23) — audio: parlantes mudos + lista fantasma + inventario de ahorro de energía

**Incidente 2026-11-06**: parlantes sin sonido y sin lista de dispositivos de salida.
Causa: amplificadores CS35L41 con fallo de encendido (`PUP_DONE` timeout) en un
**resume** (no en el arranque: el boot llevaba 2 días arriba). Sonido recuperado por
el usuario (reinicio); confirmado por el usuario el 23-11.

**Inventario de ahorro de energía + evidencia histórica de resumes** (orden del dueño:
"verificar que al retomar todo vuelva encendido y funcional"):

| Mecanismo | Estado | Fallos históricos al despertar |
|-----------|--------|-------------------------------|
| PSR paneles (kernel) | **OFF** desde 30-oct (experimento ✅) | era el fallador de pantallas — 0 desde el fix |
| **Amps CS35L41 (SPI)** | sin protección | **226 fallos PUP en nov-2026** — único fallador grave |
| Audio power_save (kernel+TLP) | AC→**0**, BAT→1 (esta ronda) | lista fantasma de dispositivos |
| USB autosuspend 2s (regla 50-) | teclado 0b05:1b2c, BT 8087:0033 y NIC exentos | 0 en exentos |
| WiFi power save | off en AC, on en batería | 6 errores totales, 0 desconexiones |
| BT (hog) | on en batería | 31 fallos menores de reportes (H8 conocido, mapper se re-arma) |
| Cámara / PCI runtime-PM (27 dev) | kernel-managed | 0 / sin incidentes |

**Fixes**:
1. `config/tlp/01-zenbook.conf`: `SOUND_POWER_SAVE_ON_AC=0` (antes 1, comentado) —
   chip de audio no se duerme en corriente (lista fantasma). En batería se conserva.
2. **Auto-reparación al despertar**: `scripts/resume-audio-repair.sh` +
   `systemd/zenbook-resume-audio.service` (patrón resume-display): tras cada
   resume revisa el kernel log; con fallos PUP frescos → unbind/bind de los 2
   amps (re-probe), 1 reintento, notificación al usuario del resultado.
   `test-resume-audio.sh`: **9/9 PASS** (S1 limpio no-op, S2 reparado 1er intento,
   S3 reintento, S4 fallo persistente con aviso).
3. deploy.sh/install.sh: script+unidad añadidos a las listas (enable en ambos).

**Pendiente de desplegar** (deploy + prueba de fuego en vivo: 1 suspend + checklist).
> **Corregido por la ronda 11 (§16)**: la prueba de fuego real (21-dic) mostró que
> este hook reportaba "REPARADO" con los amps aún atascados. Queda retirado del
> cableado; lo sustituye `zenbook-audio-guard.service`.

---

## 16. Ronda 11 (2026-12-21) — Bluetooth y audio muertos al volver de varios días

Orden del dueño: revisar controladores y sistema para que todo el hardware
funcione, esté actualizado y resista reinicios, suspensiones e hibernaciones.
Host: Ubuntu 26.04.1, kernel 7.0.0-48 (instalado 9-dic), GNOME 50.1, BIOS
UX8406MA.312 (la última según fwupd). Informe del barrido de hardware (solo
lectura, 18 bloques con evidencia): `docs/SWEEP-2026-12-21.md`.

### 16.1 Bluetooth apagado: tecla F10 fantasma tras despertar — CAUSA RAÍZ

Evidencia en el journal — solo 2 ocurrencias desde el 20-oct, firma idéntica:

| Fecha | Despertar | Tecla fantasma | Efecto |
|---|---|---|---|
| 2026-11-02 | 16:04:22 `Lid opened` + `suspend exit` | 16:04:24 `EV_KEY 68 -> bt_toggle` | `rfkill: block set for type bluetooth` |
| 2026-12-21 | 14:13:01 `Lid opened` + `suspend exit` | 14:13:04 `EV_KEY 68 -> bt_toggle` | ídem |

2-3 s después de despertar con la tapa abriéndose, el teclado del Zenbook emite
una F10 que nadie pulsó. El filtro de tapa cerrada (ronda 8c, `21193dd`) no la
pilla porque llega con la tapa YA abierta. El aviso del script además moría
(`getpwuid_r(): Permiso denegado`): corría como root sin bus de sesión.

**Fix (defensa en los dos caminos por los que llega la tecla)**:
1. `scripts/bt-keyboard-mapper.py`: ventana de gracia tras despertar (12 s; se
   detecta porque `CLOCK_BOOTTIME − CLOCK_MONOTONIC` salta al despertar) y tras
   abrir la tapa (10 s; transición cerrada→abierta). Durante ella las teclas del
   Zenbook se ignoran y queda rastro. `bt_toggle` lee `estado=on|off` del script
   y manda el aviso como el usuario de sesión (como el resto de hotkeys). Las
   sueltas de la fila F dejan rastro (`EV_KEY 68 soltada`) para caracterizar el
   fantasma. `test-bt-mapper-ghost.sh`: **20/20**.
2. `scripts/toggle-bluetooth.sh`: no conmuta si el sistema despertó hace menos
   de 20 s (`systemctl show suspend/hibernate/hybrid-sleep -p
   ActiveExitTimestamp`) — cubre el atajo de GNOME `custom2`, que el mapper no
   filtra. Solo notifica con bus de sesión; registra quién conmutó (tag
   `zenbook-bt-toggle`). `test-toggle-bluetooth.sh`: **12/12**.
3. Desbloqueo inmediato del 21-dic: `rfkill unblock bluetooth` como usuario de
   sesión (ACL de `/dev/rfkill`) + `bluetoothctl power on` → `Powered: yes`.

**Observación sin cerrar**: F10 (y F7/F11) llegan por DOS caminos, el mapper y el
atajo de GNOME (`setup-hotkeys.sh` custom1/2/3), porque evtest no consume las
teclas. Para Bluetooth los dos leen el estado antes de escribir y casi siempre
convergen, pero es una carrera. El rastro nuevo (`journalctl -t zenbook-bt-toggle`)
dirá cuántas veces corre por pulsación.

### 16.2 Parlantes mudos: atasco de los amps CS35L41 — qué se midió

`docs/TROUBLESHOOTING.md` ya lo describía (bug 221161, reset compartido, "un
reinicio NO lo recupera; apagado completo sí"). Esta ronda lo re-midió y halló
que la protección desplegada no protegía:

| Hecho | Evidencia (journal del host) |
|---|---|
| El atasco nace en un despertar | 18-dic 12:36:41 resume → 12:36:47 fallos; 38 h antes sin ninguno |
| Sobrevive al reset por hardware, la recarga de firmware y el unbind/bind | 21-dic 14:06: dos re-probes con "Firmware Loaded" y "CS35L41 Bound" → 18 fallos PUP después |
| Sobrevive al reinicio tibio | boot -1 (42 fallos) → reinicio 19-dic 12:08 → boot 0 (124 fallos, desde el 2º 6) |
| Solo el apagado real lo ha limpiado | 14-nov apagado → 15-nov arranque con 0 fallos en 9 días; 16-dic apagado → arranque con 38 h de sonido |
| No depende del kernel ni de paquetes | 7.0.0-48: arranques del 9 y 14-dic con 0 fallos; el 15-dic no se tocó nada de audio |
| Firma del amplificador derecho | `.1: Wake failed, re-enter hibernate: -42`, `Timed out waking device`, `Unable to exit Hibernate.`, `IRQ sync failed to resume: -22` |
| Los amps solo intentan encender cuando algo reproduce | 122 intentos fallidos en el boot 0, decenas al día, sin dormirse nunca |

**Por qué fallaba el hook 10c** (`zenbook-resume-audio.service`): deducía el
estado contando mensajes del kernel en una ventana de 90 s, 3 s tras despertar.
Reportó **"REPARADO" 3 veces el 19-dic (11:12, 11:50, 11:57)** con los amps
atascados, y el 21-dic "OK: sin fallos" 77 s antes de que volvieran a fallar:
nadie había intentado encenderlos todavía.

**Fix: `scripts/audio-amp-guard.sh` + `systemd/zenbook-audio-guard.service`**
(sustituye al hook; el script y la unidad 10c se conservan para rollback):
- Todo se decide con una **prueba real**: 1 s de silencio directo por ALSA y se
  cuenta `CS35L41_PUP_DONE_MASK` en el kernel log desde ese instante.
- **Vigía** (`watch`): prueba a los 60 s de arrancar (un arranque mudo sin
  reproducción pasaría horas sin detectarse) y tras cada fallo de encendido.
- **Tarjeta ocupada**: se pausa el audio del usuario bajando primero los
  *sockets* (`pipewire-pulse.socket`, `pipewire.socket`) y luego los servicios;
  se prueba directo y se reanuda. Dos falsos medidos el 21-dic: mezclar un
  silencio por PipeWire con el canal ya activo no vuelve a pedir el encendido
  ("OK" falso a las 14:59); y detener solo los servicios no sirve, porque el
  primer cliente los re-levanta en el mismo segundo (15:05, mismo PID).
- **Escalera**: por defecto SOLO `rebind-amps` (inofensivo). Los otros peldaños
  existen apagados (`AG_STAGES=...`) porque se midieron y **no sirven**:
  - `rebind-hda`: el unbind de la función SOF **se aplica pero devuelve error a
    userspace** (el código ahora comprueba el estado real, no el rc).
  - `rescan-spi`: **rompe el controlador SPI hasta reiniciar** — `sysfs: cannot
    create duplicate filename '/kernel/software_nodes/node3/spi0'`
    (`pxa2xx_spi_probe`), los amps no vuelven.
  - `rescan-hda`: sin probar; mismo razonamiento.
- Si la escalera no basta: marca `/run/zenbook-duo/amp-stuck`, avisa ("hace
  falta apagado completo"), deja el veredicto en `/run/zenbook-duo/amp-last`
  (lo lee `zenbook-doctor`, que registra ERROR si es ATASCADO) y no reintenta
  en ese arranque salvo `recover --force`.
- Uso: `audio-amp-guard.sh status | probe [--hold] | recover [--tone]`.
- `test-audio-amp-guard.sh`: **85/85** (sano, atascado, reparado por peldaño,
  escalera agotada, sin permisos → nunca falso OK, tarjeta ocupada con y sin
  pausa, vigía, candado, WAV, `--dry-run`, lista de peldaños filtrada).

**Incidente de la ronda (21-dic 15:09–15:10)**: la primera versión de la
escalera traía los 4 peldaños activos. La corrida real dejó la función de audio
sin driver (el código se fió del rc del unbind) y el controlador SPI roto:
**sin tarjeta de sonido hasta reiniciar**. Ambos defectos están corregidos
(comprobación de estado real; peldaños PCI apagados por defecto).

**Síntoma asociado (medido 21-dic): WirePlumber se cae al despertar con los amps
atascados.** Dos veces, `hcontrol.c:933: snd_hctl_elem_get_interface: Assertion
'obj' failed` (SIGABRT a las 14:06:05 y 14:06:14; reporte en
`/var/crash/_usr_bin_wireplumber.1000.crash`, wireplumber 0.5.13-1ubuntu1.1):
al fallar el encendido de los amps, sus controles de mezcla desaparecen debajo
del gestor de sesión. systemd lo re-levantó solo y la tercera instancia quedó
estable (hasta que el vigía la reinició a las 15:08/15:10 al pausar el audio).
Es consecuencia del atasco, no una causa: si se repite **después** de un arranque
en frío con `PRUEBA: OK`, es un bug propio para reportar arriba.

**Cierre de la ronda (21-dic 15:30–15:36) — curado y verificado.** El dueño
desplegó (15:30:08) y apagó del todo (`systemd-poweroff.service`, 15:31:03;
arranque nuevo 15:31:43). Evidencia del arranque en frío: tarjeta `sofhdadsp`
presente, los dos amps vinculados (`spi0-CSC3551:00-cs35l41-hda.0/.1`),
`CS35L41_PUP_DONE_MASK` = 0 en todo el arranque, WirePlumber sin caídas. Primera
corrida real del vigía: hacia el segundo 75 encontró la tarjeta ocupada, pausó
el audio del usuario y dictaminó `PRUEBA: OK — los amps encienden (0 fallos)`
(15:32:58); `R0 DSP1 Firmware Load` = `on`; doctor sin errores. Sonido de prueba
por el sink `Speaker` con `pw-play` (rc 0) sin reacción del vigía. 5/5 scripts
instalados idénticos al repo (sha256). Queda pendiente la confirmación de oído
del dueño (el agente no puede oír) y la prueba que faltaba desde la ronda 10: un
**suspend → resume** con el mapper nuevo (que la F10 fantasma se ignore).

### 16.3 Otros hallazgos y arreglos

| # | Hallazgo | Acción |
|---|---|---|
| 1 | `amp-enable.sh` escribía en `numid=5`, que solo es `R0 DSP1 Firmware Load` en un arranque recién hecho; tras re-vincular amps o tarjeta el número apunta a otro control | Control por **nombre e interfaz** (`iface=CARD,name='R0 DSP1 Firmware Load'`), idempotente. 3 casos verificados |
| 2 | `test-resume-display.sh` falla (3/8) bajo `no-new-privileges`: dependía de `sudo -u` real | `sudo` simulado → **8/8** |
| 3 | Hibernación **no viable**: swap 8 GB < 30 GB de RAM, sin `resume=`, 0 hibernaciones en el journal (120 suspensiones) | Requiere decisión del dueño (§ ronda 11 del plan) |
| 4 | Actualizaciones: quedaban krb5 (seguridad) + 4 snaps | ✅ Instaladas por el dueño el 21-dic 15:35; verificado sin pendientes ni `reboot-required`, kernel en uso = último instalado |
| 5 | `/` al 85 % (119 GB libres) | Solo aviso |
| 6 | `99-zenbook-npu.rules` existe en el host y no en el repo; `test-adaptive-brightness.sh` desplegado en el host | Deriva menor repo↔host; pendiente de decisión |
| 7 | Batería: salud 86,4 % (64,9/75,1 Wh), 166 ciclos, límite 80 en vigor | OK |
| 8 | Resto del hardware sano: táctil, luz de teclado, brillo adaptativo (ALS 348 lux), WiFi (0 errores iwlwifi), GPU i915 con PSR off (0 errores DRM), NPU, cámara, reglas udev idénticas | OK |
| 9 | WirePlumber se cayó 2 veces al despertar con los amps atascados (`Assertion 'obj' failed`, §16.2) | Consecuencia del atasco; se re-levanta solo. Vigilar tras el arranque en frío |
| 10 | `apport-autoreport.service` (sistema) en `failed`: `whoopsie-upload-all` no pudo subir el reporte del choque de WirePlumber (exit 2) | Inofensivo; lo reintenta su timer. El `.crash` sirve de evidencia: borrarlo cuando se decida |

**Lección de proceso (error del agente)**: la causa y la cura del atasco estaban
escritas en `docs/TROUBLESHOOTING.md`. No se leyó al arrancar la ronda y se
redescubrió con tres corridas del dueño, una de las cuales dejó el equipo sin
tarjeta de sonido hasta reiniciar. **Al retomar un síntoma, leer primero
`docs/TROUBLESHOOTING.md` y `USAGE.md`**, antes de diseñar nada.

**Lección de alcance (error del agente)**: el barrido de "todo el sistema" encontró
servicios de otros proyectos del dueño y se anotaron en ESTE informe y en el plan.
Este repo es solo para el hardware del UX8406MA en Ubuntu: lo ajeno se reporta en
el chat y se arregla en su propio repo, no se registra aquí ni se toca desde aquí.

---

## 17. Ronda 12 (2026-12-21) — Revisión de robustez: que no falle tras actualizaciones, reinicios y suspensiones

**Pedido del dueño**: revisar qué errores tiene el código y qué opciones de mejora hay
para que no falle después de actualizaciones, reinicios y suspensiones.

**Método** (solo lectura; **ningún cambio aplicado al código ni al equipo**):
1. Análisis automático: `shellcheck` a los 44 scripts de consola, `ruff` + `bandit` a
   los 4 de Python, `gcc -Wall -Wextra -Wshadow -Wformat=2 -fanalyzer` al demonio en
   C, `systemd-analyze verify` a las 18 unidades.
2. Lectura manual en 4 áreas (arranque/instalación, teclado/Bluetooth/audio,
   pantallas/brillo/táctil, energía/térmica/salud/demonio) por revisores en paralelo.
3. **Cada hallazgo fue comprobado después por el agente**: archivo y línea leídos y,
   donde fue posible, contraste contra el equipo en vivo.

**Sano (verificado)**: `shellcheck` sin errores ni avisos graves (30 notas, ninguna
crítica); el demonio en C compila limpio con el analizador de GCC; las 18 unidades
validan; el traductor de teclas aplica la lección de nodos reciclados (identidad por
sysfs, no por nombre de nodo); el vigía de audio descubre amplificadores y tarjeta
dinámicamente; los ganchos de suspender/despertar quedan bien ordenados; las
dependencias de Python (`usb`, `dbus`, `gi`) están presentes y ya no hace falta
`evdev`; las 5 unidades que instala el despliegue son idénticas al repo.

**Leyenda**: C = confirmado en vivo en Maverick · K = confirmado en el código ·
? = no confirmado en vivo.

### 17.1 Hallazgos

| # | Sev. | Hallazgo | Evidencia | Escenario | Est. |
|---|---|---|---|---|---|
| A1 | Alto | El traductor de teclas **muere entero** si falta o se cuelga su ayudante de la fila F; systemd lo reactiva a los 5 s y vuelve a morir → todas las teclas calientes muertas | `bt-keyboard-mapper.py:79-80` (`subprocess.run` sin `try`), llamado sin protección en `:417` (cada 60 s) y `:470` (al reconectar). Demostrado: con el binario ausente lanza `FileNotFoundError` | actualización / desinstalación parcial | K (0 trazas en todo el diario) |
| A2 | Alto | `install.sh` **nunca instala `zenbook-doctor.timer`** (solo copia `*.service`): en una instalación limpia el doctor no existe | `install.sh:453` vs `:482`; `deploy.sh` sí lo instala | instalación nueva | K |
| A3 | Alto | El **impulso del micrófono no se aplica en un arranque normal**: el servicio corre 3 s después de la pantalla de login, antes de que exista la sesión | `mic-boost.sh:6` (`sleep 3` fijo), unidad `After=graphical.target`. En vivo: corrió a las 15:31:52 y el nodo 59 tiene `channelVolumes: None` | reinicio | C |
| M1 | Medio | `install.sh` y `deploy.sh` no se ponen de acuerdo sobre cómo corre el traductor: install lo deja como el usuario, pero su función de sesión siempre usa `sudo -u` → sin contraseña, sus avisos en pantalla mueren callados | `install.sh:461` vs `deploy.sh:52`; `bt-keyboard-mapper.py:161-171` | instalación con `install.sh` | K |
| M2 | Medio | **Cada despliegue pisa `/etc/zenbook-duo/zenbook-duo.conf`** con el del repo (`cp -f`): se pierden los ajustes locales | `daemon/Makefile:32` vía `deploy.sh:43`. En vivo: el archivo tiene fecha de hoy 15:30:08 | actualización (deploy) | C |
| M3 | Medio | `zenbook-config.sh` escribe en **ese mismo archivo** con otras claves: `zenbook-config save` borra la config del demonio y el deploy borra lo guardado | `zenbook-config.sh:8,40-49` | manual / deploy | K |
| M4 | Medio | `toggle-bluetooth.sh` **supone el resultado**: no comprueba si `rfkill` pudo y anuncia `estado=on\|off` igual | `toggle-bluetooth.sh:32-43` (defecto propio de la ronda 11) | otra distro / sin permiso | K |
| M5 | Medio | `audio-calibrate.sh` usa números que cambian: `numid=2/5/14/15` y los nodos **58 y 60** de PipeWire (hoy el micrófono es el 59); su regla udev de respaldo usa `amixer -c %k` (inválido) | `audio-calibrate.sh:23-45,63,77,121` | reinicio / re-vinculación | C |
| M6 | Medio | La sincronización de brillo **muere "con éxito"**: si la ruta vigilada desaparece, `inotifywait` falla, el bucle acaba con código 0 y `Restart=on-failure` no la reanuda | `duo:711-716`, `brightness-sync.service` | actualización del kernel | K |
| M7 | Medio | TLP puede pisar la protección del teclado y del Bluetooth: la regla udev impide dormirlos, pero la lista de excepciones de TLP solo trae la NIC y `USB_EXCLUDE_BT=0` | `tlp/01-zenbook.conf:24-28`, `udev/50-usb-power-management.rules:10-13`. Hoy siguen protegidos (`control=on`, retardo −1) | cambio de corriente / reinicio | ? |
| M8 | Medio | Servicios que resuelven sus sensores **una sola vez** y se quedan mudos si faltan: térmica (ni una línea de diario), brillo adaptativo, luz del teclado | `thermal-monitor.sh:91-93,208-211`; `adaptive-brightness.sh:20`; `kb-backlight-unified.sh:163-164` | actualización del kernel | K |
| M9 | Medio | El conteo `grep -c … \|\| echo "0"` produce `0\n0` cuando no hay nada: **el test de arranque falla en un sistema al día** | `zenbook-boot-test.sh:96-100`, `wifi-diagnose.sh:142`. Demostrado: `$'0\n0' ≠ "0"` | diagnóstico | C |
| M10 | Medio | `audio-amp-guard.sh probe` como usuario común falla por el candado en `/run` y devuelve "candado ocupado" (engañoso): la red de seguridad solo mira si la carpeta existe, no si es escribible | `audio-amp-guard.sh:98,441-444` (ronda 11) | uso manual | C |
| M11 | Medio | La regla de sudo **graba las rutas de brillo del día de la instalación**: si el kernel renumera la tarjeta, `duo` detecta la nueva pero `sudo tee` ya no tiene permiso y falla oculto | `install.sh:421-439`, `duo:305,331` | actualización del kernel | K |
| M12 | Medio | `setup-touch-x11.sh` tiene el mapeo táctil **invertido** respecto al verificado | `setup-touch-x11.sh:8-9` vs `touch-remap.sh:12-15` y `config/99-touchscreen.conf` | sesión X11 | K (en Wayland no se usa) |
| B1 | Bajo | `zenbook-nightlight.service` al arrancar configura la pantalla de login, no la sesión del dueño | diario: `session opened for user gdm-greeter` a las 15:31:52 | reinicio | C (sin impacto: GNOME recuerda el ajuste) |
| B2 | Bajo | `oled-protect.sh` llama a un método de GNOME que **no existe** (`SetIdletime`) y anuncia "Idle delay set to 300s"; nadie escribe `idle-delay` | `oled-protect.sh:16-19`; introspección en vivo: solo existen `ResetIdletime`, `AddIdleWatch`… | instalación | C |
| B3 | Bajo | `weekly-maintenance.sh` muere en el primer paso sin snapd y solo entiende "desactivado" (no "disabled"); su `apt autoremove -y` semanal retira el kernel de respaldo | `weekly-maintenance.sh:6,16-19,32` | mantenimiento | K (hoy no está cableado) |
| B4 | Bajo | `bk.py` (luz del teclado por Bluetooth): rutas GATT fijas, da por bueno un `gatt.write` fallido y guarda la MAC en `/tmp` escribible por todos | `bk.py:20-22,131-138` | actualización de BlueZ | K |
| B5 | Bajo | Retroiluminación tras suspender y luz automática solo reconocen el teclado por USB; por Bluetooth no se restaura | `suspend-backlight.sh:27-29`, `kb-backlight-unified.sh:158` | suspensión con teclado BT | K |
| B6 | Bajo | `zenbook-config.service` restaura el modo de pantalla antes de que exista sesión (falla oculto); hoy dormido | `zenbook-config.sh:77`, unidad sin `User=` | reinicio | C |
| B7 | Bajo | `uninstall.sh` deshabilita el timer del doctor pero no borra su archivo | `uninstall.sh:44,46,78` | desinstalación | K |
| B8 | Bajo | `install.sh` escribe dos reglas udev "a mano" en vez de copiarlas del repo (teclado y NPU): origen de la deriva repo↔equipo | `install.sh:386,396` | actualización | K |
| B9 | Bajo | Demonio en C: un error al leer `/sys/bus/usb/devices` cuenta como "teclado quitado" y no se revisa el cierre al escribir en sysfs | `main.c:66-68,297-298,117-122` | raro | K |
| B10 | Bajo | Diagnóstico WiFi da "sin errores" cuando `dmesg` no se puede leer sin root (`dmesg_restrict=1`) | `wifi-diagnose.sh:130-148` | diagnóstico | C |
| B11 | Bajo | Patrón extendido: 44 `local x=$(cmd)` que esconden el código de salida y 15 `read` sin `-r` (revisiones apagadas en `.shellcheckrc`) | `shellcheck --norc -S info` | — | C |

### 17.2 Opciones de mejora (no son errores de hoy)

1. **Traductor sin `evtest`**: leer `/dev/input/eventN` directo (24 bytes por evento)
   quita la dependencia de un binario externo y de parsear su texto (hoy: 5 procesos).
2. **Vigía de audio tras cada despertar**: hoy reacciona al texto exacto del mensaje
   del kernel; si una actualización lo reformula, queda ciego. Ampliar el patrón a
   `cs35l41` y/o prueba real tras cada despertar.
3. **Traductor: registrar código y tipo (pulsada/soltada) de cada tecla ignorada**, para
   caracterizar la F10 fantasma (hoy solo dice "IGNORADA").
4. **Vigía: elegir bien la sesión** (hoy toma la primera de `seat0`; podría coger la
   de la pantalla de login).
5. **Doctor: respetar decisiones del dueño** (un archivo "lo apagué a propósito").
6. **`intel_backlight` detectada dinámicamente** (hoy fija en `duo`, brillo adaptativo
   y el valor por defecto del demonio).
7. **Regla de sudo con comodín de directorio** para el brillo, o regenerada por el doctor.

### 17.3 Decisiones del dueño (no son defectos)

- `config/50unattended-upgrades` del repo prende el **reinicio automático a las 02:00**;
  en el equipo está apagado y nada lo instala. Con unos amplificadores que solo se
  curan apagando, conviene dejarlo apagado.
- `weekly-maintenance.sh` hace `apt autoremove -y` cada semana y retira el kernel
  anterior (el respaldo si uno nuevo rompe algo).
- El doctor re-activa cualquier unidad deshabilitada y re-aplica atajos y táctil cada
  15 minutos: es su diseño.
