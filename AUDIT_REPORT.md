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

### 17.4 Resolución (ronda 12, ejecutada el 2026-12-21 con luz verde del dueño)

**Pedido**: «resuelve todos los fallos, los serios, los medios, y todos los que
encuentres». Todo lo de 17.1, las mejoras de 17.2 y las decisiones de 17.3 están
atendidos. Cada arreglo trae su banco; `./scripts/test-all.sh` los pasa juntos:
**27 bancos, 661 comprobaciones, 0 fallos**. Comprobaciones estáticas, también en
verde: `bash -n` (71 guiones + `duo`), `shellcheck --rc=.shellcheckrc -S warning`,
SC2155/SC2162 en 0 en todo el repo, `ruff --select E9,F,B`, `bandit` (0 medios/
altos), `gcc -Wall -Wextra -Wshadow -Wformat=2 -fanalyzer -Werror` al demonio,
`systemd-analyze verify` a las 18 unidades.

**Verificado en vivo el 2026-12-21** (despliegue del dueño a las 17:32): traductor
v3 leyendo el teclado por evdev y ningún proceso `evtest`; `tlp-stat -u` con los
cuatro IDs en la denylist y «Exclude bluetooth = enabled»; `zenbook-sudoers.sh
--check` rc=0; amps OK. Ese despliegue destapó N16–N18 (abajo), arreglados después.
**Segundo despliegue del dueño (21-dic, ~18:00)**: `mic-boost.service` se reinició
bien, cierre «LISTO» y, entre las unidades fallidas, solo queda
`apport-autoreport.service` (otro proyecto). Destapó N19. **Tercer despliegue
(18:08) y reinicio (18:09:44)**: los cuatro scripts quedaron iguales al repo y, tras
arrancar, los 12 servicios activos y habilitados, ninguna unidad fallida, el doctor
en «todo OK», el traductor v3 sin `evtest`, y `mic-boost.service` aplicó el impulso
a los 10 s de arrancar (esperó a PipeWire), en el nodo 63 —antes era el 59— y
verificado con el valor real. Con el teclado suelto se destapó N20 (abajo): sus
piezas nuevas (`bk.py`, `fn-lock.py`, la regla udev y el re-disparo de `deploy.sh`)
llegaron con **un cuarto despliegue** (18:51). **Verificado en vivo con el teclado
suelto**: el dueño confirma que la luz enciende; `/dev/hidraw0` (la instancia de
teclas) queda `root:input` por la regla nueva; como su usuario se lee el informe
de vuelta (`5a ba c5 c4 01 …`, nivel 1); F4 deja marca de ciclo manual y dispara
`bk.py` (evidencia indirecta de que funciona suelto).
**Quinto despliegue (19:17:15)**: `bk.py`, `fn-lock.py`, el gestor de la luz, el
gancho de despertar y el revisador de salud instalados iguales al repo; la regla udev
también. El re-disparo de `hidraw` de `deploy.sh` se ejecutó (los nodos `/dev/hidraw*`
quedaron con esa hora) y ningún servicio se resintió. El demonio de pantallas reaccionó
en 1–2 s a cada acople y desacople del teclado («Keyboard detached → both»,
«attached → top»). La pregunta del dueño sobre si las automatizaciones están
calibradas destapó N22 (abajo): arreglado en el repo y llevado al equipo con el
**sexto despliegue (19:59:56)**. Todo instalado igual al repo; rótulo «Thermal Monitor
v5» a las 20:00:02 con «Hysteresis: 10°C · media de 5 lecturas · permanencia: subir 3
ciclos, bajar 20 · mínimo entre cambios: 60 s»; los 12 servicios activos y nada fallado
salvo `apport-autoreport`. En sus primeros 90 s: 0 cambios de perfil, `balanced`,
ventilador de 3.300 a 4.200 rpm (el v4, en sus últimos minutos: 82–94 °C a 5.900 rpm y
tres cambios en 90 s). Falta verlo a lo largo de un día.

| # | Qué se hizo | Prueba |
|---|---|---|
| A1 | Traductor reescrito (v3): lee `/dev/input/eventN` directo (24 bytes por evento), sin `evtest`; red de seguridad en el bucle; la fila F ya no lo tira (contador + registro) | `test-bt-mapper-robust` 30 · `test-bt-mapper-ghost` 20 · `test-bt-mapper-user` 5 |
| A2 | `install.sh` copia también `*.timer` | revisión de código (el doctor lo rehabilita: caso J del banco) |
| A3 | `mic-boost.sh` espera a PipeWire (hasta 90 s), verifica leyendo el valor en el sitio donde está (N17) y lo aplica el doctor una vez por sesión | `test-mic-boost` 29 · `test-zenbook-doctor` 28 |
| M1 | `install.sh` ya no pone `User=` en el traductor | revisión de código |
| M2 | `make install` deja la config como `.dist` y no pisa la del equipo | revisión de `daemon/Makefile` |
| M3 | `zenbook-config.sh` usa `zenbook-session.conf`; lee el archivo viejo si existe | revisión de código |
| M4 | `toggle-bluetooth.sh` comprueba el estado real, usa `sudo -n`, enciende el adaptador tras desbloquear y sale con error si no logró | `test-toggle-bluetooth` 27 |
| M5 | `audio-calibrate.sh` busca tarjeta, controles y nodos de PipeWire por nombre | `test-audio-calibrate` 21 |
| M6 | `brightness-sync` con `Restart=always`; el vigilante re-detecta la pantalla, reintenta y ya no pierde el último cambio (inotify en modo monitor) | `test-duo-backlight` 30 |
| M7 | TLP: teclado y Bluetooth fuera del autosuspend; claves muertas fuera de la plantilla | `test-tlp-config` 10 |
| M8 | Térmica, brillo adaptativo y luz del teclado vuelven a buscar sus sensores y lo dicen en el diario | `test-thermal-monitor` 32 · `test-adaptive-brightness-paths` 26 · `test-kb-backlight-bt` 21 |
| M9 | Fuera el `\|\| echo "0"` tras `grep -c` (arranque, WiFi, webcam) | `test-diagnose-klog` 16 |
| M10 | Vigía de audio: candado en carpeta escribible cuando no es root; sesión correcta; patrón ampliado | `test-audio-amp-guard` 106 |
| M11 | Regla de sudo generada desde el equipo (`zenbook-sudoers.sh`), validada con `visudo`, regenerada por el doctor y `deploy.sh` | `test-zenbook-sudoers` 26 |
| M12 | `setup-touch-x11.sh` con el mapeo verificado (425B→eDP-1, 425A→eDP-2) | `test-setup-touch-x11` 6 |
| B1 | Luz nocturna espera a la sesión del dueño (no la pantalla de login) | `test-nightlight-session` 17 |
| B2 | `oled-protect.sh`: `idle-delay` real con `gsettings`, entorno de sesión reconstruido, `--dry-run` | `test-oled-protect` 12 |
| B3 | Mantenimiento semanal: sin snapd no muere, entiende «disabled», `--dry-run`, y **guardia real** del kernel de respaldo (ver N6) | `test-weekly-maintenance` 22 |
| B4 | `bk.py`: la caché de la MAC vive en la carpeta del usuario, modo 600. La orden por Bluetooth acabó yendo por el núcleo, con lectura de vuelta (N20) | `test-bk` 44 |
| B5 | Teclado por Bluetooth reconocido por la luz del teclado y por el gancho de despertar (que ahora espera a que vuelva) | `test-kb-backlight-bt` 21 |
| B6 | `zenbook-config` no restaura el modo de pantalla sin sesión (lo dice) | revisión de código |
| B7 | `uninstall.sh` borra también el timer del doctor | revisión de código |
| B8 | Las reglas udev de teclado y NPU se copian del repo | revisión de código |
| B9 | Demonio en C: un error de lectura ya no es «teclado quitado»; `status` con tres estados; se revisa `fclose`; fallas de `fork`/`exec` quedan en el diario | `test-daemon` 27 |
| B10 | Diagnósticos leen `journalctl -k` antes que `dmesg` y dicen si no pudieron mirar | `test-diagnose-klog` 16 |
| B11 | 57 sitios convertidos («declarar; asignar», `read -r`); SC2155 y SC2162 **vuelven a estar activas** en `.shellcheckrc` | `shellcheck --rc=.shellcheckrc -i SC2155,SC2162` en todo el repo → 0 |
| 17.2-1..7 | Traductor sin `evtest` · vigía con patrón ampliado · teclas ignoradas con código y tipo · sesión correcta en el vigía · `doctor-ignore` · pantalla principal dinámica en `duo`, brillo adaptativo y demonio · regla de sudo regenerada | los bancos de arriba |
| 17.3 | Reinicio automático **apagado** en la plantilla · kernel de respaldo protegido · `doctor-ignore` para respetar lo apagado a propósito | `test-tlp-config` · `test-weekly-maintenance` · `test-zenbook-doctor` |
| N20 | Luz del teclado por Bluetooth por el núcleo, con lectura de vuelta; regla udev que casa con el HID Bluetooth; `fn-lock.py` para en la primera instancia | `test-bk` 48 · `test-fn-lock-bt` 17 |
| N15–N19 | Revisador de salud con la verdad y con banco · doctor con resumen honesto · impulso del micrófono verificado donde está · `deploy.sh` dice «LISTO CON FALLOS» y enseña los ❌/⚠️ · el salto a usuario conserva el contexto de sesión | `test-zenbook-health-check` 49 · `test-zenbook-doctor` 28 · `test-mic-boost` 29 · `test-audio-calibrate` 21 |
| N21 | Los dos bancos de la luz llevan la marca de ciclo manual a su carpeta temporal (leían la real) | `test-kb-backlight` 6 · `test-kb-backlight-bt` 21 |
| N22 | Revisor térmico v5: decide sobre la media de 15 s, exige que se sostenga (subir 9 s, bajar 60 s), histéresis 10 °C y mínimo 60 s entre cambios | `test-thermal-monitor` 32 · traza real reproducida a velocidad real: 3 cambios el desplegado, 0 el nuevo |

**Hallazgos nuevos durante la ejecución** (no estaban en 17.1; todos arreglados):

- **N1 · Plantilla TLP con claves muertas.** `USB_EXCLUDE_BT` y `BT_PWR_ON_*` no
  existen en TLP 1.8 (el de Ubuntu 26.04) y `WiFi_PWR_ON_*` iba con minúsculas: el
  lector de TLP solo acepta nombres en mayúsculas y las saltaba sin avisar.
  Evidencia: `tlp-stat -c` no listaba las de WiFi; `grep -r BT_PWR_ON /usr/share/tlp`
  → 0 usos. Corregido y vigilado por `test-tlp-config.sh`.
- **N2 · El respaldo del demonio podía elegir `asus_screenpad`.** `asus_screenpad`
  también es de tipo «raw» y queda primero en `/sys/class/backlight`; el código de
  rescate tomaba «la primera raw que no fuese la de abajo». Ahora busca eDP-1,
  `intel_backlight` y descarta screenpad (casos C3 y C6 de `test-daemon.sh`).
- **N3 · Térmica: un cambio de perfil que no se lograba no se reintentaba.** El
  intento se anotaba como hecho y, con la temperatura quieta, no volvía a probarse.
  Ahora queda «pendiente» hasta aplicarse (caso 3 y 3b de `test-thermal-monitor.sh`).
- **N4 · `duo sync-backlight` apagaba la de abajo si no podía leer la de arriba**
  (una lectura fallida daba «0»). Ahora sale con error sin tocar nada (caso B4).
- **N5 · El vigilante de brillo perdía el último cambio** de una ráfaga de teclas
  (arrancaba un `inotifywait` nuevo por evento). Ahora vigila en modo continuo.
- **N6 · El filtro de kernels del mantenimiento no protegía nada.** La primera
  versión pasaba a `apt-get autoremove` solo la lista sin kernels, pero
  «autoremove <paquete>» sigue barriendo todo lo automático — comprobado en vivo:
  `apt-get -s autoremove bash-completion` elimina 3 paquetes, no 1. Corregido: se
  simula antes y, si el kernel en uso o el de respaldo van a salir, no se retira nada.
  **Corrección a 17.3**: apt ya protege por sí solo el kernel en uso y los dos más
  recientes (`APT::VersionedKernelPackages`); el riesgo real era otro, pero la
  guardia se deja para que no dependa de la configuración de apt.
- **N7 · `bk.py`: la comprobación por texto de bluetoothctl daba falsos fallos.**
  Con BlueZ 5.85 la orden tecleada por tubería sale recortada en pantalla y un
  atributo inexistente no produce ningún error — no hay texto fiable. Por eso se
  pasó a D-Bus.
- **N8 · La caché de la MAC se escribía con 644 y luego se rechazaba** por no ser
  600: nunca se usaba y se consultaba `bluetoothctl` en cada ciclo. Ahora 600 desde
  el principio, con dueño y sin enlaces (O_NOFOLLOW).
- **N9 · La carpeta del estado (`/var/lib/zenbook-duo`) solo la creaba `install.sh`**;
  un equipo puesto al día solo con `deploy.sh` no la tenía y las escrituras fallaban
  calladas. Ahora la crean los propios scripts.
- **N10 · `zenbook-boot-test.sh` decía «sistema al día» si apt no respondía.** Ahora
  lo dice (caso B3 de `test-diagnose-klog.sh`).
- **N11 · Diagnóstico WiFi y webcam: el conteo roto (M9) seguía en webcam.**
- **N12 · Python**: variable sin usar en el traductor (propia de esta ronda) y una
  muerta más dos `if …: sentencia` en `wayland-display-mgr.py`. `ruff --select E9,F,B`
  limpio.
- **N13 · Bancos**: `test-resume-display.sh` dejaba su carpeta en `/tmp` y
  `test-adaptive-brightness.sh` era inestable al correr con los demás (ventana
  manual de 2 s). Corregidos; añadido `scripts/test-all.sh`.
- **N14 · Documentación errónea**: `docs/TROUBLESHOOTING.md` decía que
  `touch /var/run/reboot-required` *impide* el reinicio (lo provoca) y recomendaba
  `auto-cpufreq`, que el propio instalador retira. Corregido. `STRUCTURE.md` estaba
  desactualizado: ahora lo genera `scripts/gen-structure.py`.
- **N15 · El revisador de salud (`zenbook-health-check.sh`), que es la última puerta
  de `deploy.sh`, daba por bueno lo que no miraba y no tenía banco.** El «✅ Mic
  volume: 1.00» salía igual con o sin impulso (wpctl enseña el volumen normal, no
  los `channelVolumes` donde va el impulso). Y más: el teclado solo contaba por USB
  (por Bluetooth avisaba «no conectado»); la pantalla se buscaba en una ruta que no
  existe (`card*/eDP-1`) y solo aparecía por el valor por defecto `card1`; la zona
  térmica solo como `x86_pkg_temp` y el perfil solo en `platform-profile-0`; el
  límite de carga, fijo a 80 en vez de la config del dueño; el vigía de audio fuera
  de la lista de servicios; si apt no respondía, «sistema al día»; y la pantalla de
  login podía salir como «usuario gráfico». Todo corregido. Banco nuevo
  `test-zenbook-health-check.sh` (49): sysfs simulado con `ZB_SYSFS`; el revisador
  solo lee (el caso A10 comprueba que no escribió nada).
- **N16 · El doctor cerraba con «RESUMEN: todo OK» aun con errores sin resolver.**
  Visto en vivo a las 17:33: «ERROR: mic-boost no pudo reiniciarse» y dos segundos
  después «todo OK». Ahora los cuenta, el resumen dice la verdad y avisa en
  pantalla (caso K del banco).
- **N17 · `mic-boost.sh` comprobaba el impulso donde no está.** El volumen de un nodo
  de audio vive en `info.params.Props`; en `info.props` es siempre None. Con el
  impulso bien puesto, la primera versión respondía «no se refleja» y el servicio
  fallaba —el fallo del despliegue de las 17:32—. Ahora se lee el sitio correcto y,
  además, el valor tiene que ser el impulso (≥ 9,9 por canal): si algo lo pisa, se
  dice (casos 6 a 10 del banco). Verificado en vivo: `impulso del micrófono aplicado
  (nodo 59: channelVolumes=[10.0, 10.0])`.
- **N18 · `deploy.sh` terminaba en «LISTO» con un servicio sin reiniciar**, y del
  revisador solo enseñaba las 3 últimas líneas: el error o el aviso concreto quedaba
  fuera de pantalla (por eso el «1 warning(s)» del despliegue de las 17:33 no se
  puede atribuir a nada). Ahora lista los reinicios fallidos, muestra las líneas
  ❌/⚠️ y cierra con «LISTO CON FALLOS» cuando algo falló.
- **N19 · El salto del revisador a tu usuario perdía el contexto de sesión.** En el
  segundo despliegue salió «⚠️ Mutter display config not reachable», con el
  escritorio sano. `sudo -u <dueño>` arranca el comando con un entorno limpio, sin
  la dirección del bus de sesión, y sin ella gdbus no puede hablar con Mutter
  (medido en el equipo: `Cannot autolaunch D-Bus without X11 $DISPLAY`; con la
  dirección pasada a mano, rc=0). Era un aviso falso en **cada** despliegue (y era,
  casi con seguridad, el «1 warning(s)» del primero). `as_user` ahora pasa bus y
  carpeta de sesión; el banco lo reproduce con un doble de `sudo` que limpia el
  entorno (caso J). El mismo hueco en `audio-calibrate.sh` (el instalador lo lanza
  igual): sin `XDG_RUNTIME_DIR` no encontraba PipeWire y los volúmenes no se fijaban
  sin decirlo; ahora lo deriva del uid, como `mic-boost.sh`. Verificado en vivo el 21-dic a las 18:17: el revisador bajo
  `sudo` da `✅ ALL CHECKS PASSED`.
- **N20 · La luz del teclado por Bluetooth no funcionaba, y el fallo era invisible.**
  Visto en vivo el 21-dic (teclado desprendido): `bk.py 1` →
  `org.bluez.Error.NotAuthorized`. Gracias a B4 el fallo se ve (antes salía
  «enviado»). Diagnosticado con el teclado suelto y una traza de `btmon`:
  - La orden es el informe HID 0x5A (15 bytes de datos, igual que por USB); por
    Bluetooth vive dentro del servicio HID del teclado (referencia de informe 0x5A,
    tipo feature), que BlueZ reserva para su perfil de teclado y exporta de solo
    lectura (`ExportClaimedServices=read-only`, por defecto): rechaza la escritura
    por D-Bus **sin enviarla**.
  - El camino que llega es el del núcleo: el informe se escribe en el hidraw del
    teclado (`HIDIOCSFEATURE`) y BlueZ se lo entrega por dentro. Verificado en
    vivo: el teclado contesta «Write Response», la luz se enciende y se apaga, y
    el nivel leído de vuelta es el enviado.
  - El hidraw era solo de root: `99-zenbook-keyboard-bt.rules` casaba por
    `ATTRS{idVendor}`/`idProduct`, que un HID por Bluetooth no tiene. Ahora casa
    por el modalias del HID (y por su `uevent`, de respaldo) y `deploy.sh`
    re-aplica la regla a los nodos que ya existan.
  - `bk.py`: camino del núcleo primero, con lectura de vuelta (no dice «set to
    level» si el teclado no devuelve el nivel pedido); el D-Bus queda como último
    recurso, con la explicación del `NotAuthorized`. La ruta
    `service001b/char003b`, escrita a mano, ya no es el camino normal.
  - `fn-lock.py` mandaba su orden a las **dos** instancias HID del teclado (teclas
    y táctil): a la del táctil le sobra el informe y BlueZ apuntaba un error por
    intento (uno por minuto). Ahora para en la primera que acepta. Además llevaba
    `/dev/` escrita a mano: su banco lo pilló intentando abrir el dispositivo real
    (sin llegar a escribir: sin root, permiso denegado).
  - Lección de la orden: `HIDIOCSFEATURE(len)` lleva el tamaño DENTRO del número
    (`0xc0104806` para 16 bytes); con otro tamaño se ejecuta OTRA orden (la
    primera prueba en vivo hizo una lectura en vez de una escritura).
  - El orden de las dos instancias cambia entre conexiones (en una viene el táctil
    primero): con «la primera que acepte» cada orden probaba antes el táctil y
    BlueZ seguía apuntando un error por intento. Ahora se elige la instancia de
    teclas por su grupo en el modalias (`g0001`) en `bk.py` y `fn-lock.py`.
  Bancos: `test-bk` 48 (arrancador que sustituye `ioctl`) · `test-fn-lock-bt` 17.
- **N21 · Dos bancos leían estado REAL del equipo.** `test-kb-backlight` y
  `test-kb-backlight-bt` arrancaban el gestor de la luz sin sustituir la marca de
  ciclo manual (`ZB_MANUAL_LOCK`), así que en los 5 minutos siguientes a que el
  dueño pulse F4 el gestor simulado entraba en «ajuste manual» y los bancos
  fallaban sin que nada hubiera cambiado (visto el 21-dic a las 18:57: 6 fallos).
  Probado con el reloj fingido: el banco viejo falla con esos 5 fallos y el
  arreglado pasa 21/21.
- **N22 · El revisador térmico iba a tumbos.** `zenbook-thermal` decidía el perfil
  sobre UNA lectura cada 3 s. Con carga ligera a rachas la temperatura del 185H salta
  62 ↔ 96 °C entre una lectura y la siguiente, y los umbrales (82 °C para subir, 77 °C
  para bajar) caen en medio del salto: subía a `performance` con la primera lectura
  alta y bajaba con la primera baja, con el mínimo de 30 s como único freno. Medido el
  21-dic: **274 cambios de perfil en el día** (105 en los 74 primeros minutos tras el
  reinicio de las 18:09; 10 entre las 19:16 y las 19:23), ventilador de 3.700 a 6.200 rpm
  y otra vez abajo. La ronda 12 lo agravó sin quererlo: el reintento «pendiente» de
  M8 hizo que cada cambio cayera justo al cumplirse el mínimo. Además el perfil
  `performance` es el que **más** calienta (tabla de la cabecera del guion: 99–101 °C
  con frenadas; ese día, media 87,5 °C, punta 104 °C y ~78 frenadas térmicas por
  segundo contadas por el núcleo con carga ligera), así que el revisor elegía el más
  caliente justo cuando hacía calor. TLP no escribe ese perfil (lo lleva comentado):
  el único escritor es el revisador, y el equipo arranca en `balanced`.
  Arreglo (v5): se decide sobre la **media de 5 lecturas (15 s)** y nada se decide con
  la ventana incompleta; un cambio exige que la media lo pida **3 ciclos seguidos
  para subir (9 s; unos 20 s contando la ventana) y 20 para bajar (60 s; unos 75 s
  con la ventana)**; histéresis de 10 °C (la media también se
  mueve 76 ↔ 84 °C con carga moderada); mínimo de 60 s entre cambios. Se conserva el
  reintento del cambio fallido de M8. Umbrales calibrados 68/82 °C, intactos.
  Evidencia: banco de 32 en 5 pasadas iguales; sobre una traza real de 176 s
  (`docs/thermal-trace-2026-12-21.csv`) reproducida a velocidad real, el guion
  desplegado cambia de perfil 3 veces y el nuevo 0; batería 661. El banco cazó dos
  errores de la primera versión del arreglo: la media se calculaba en un subshell
  (`$(…)`) y no acumulaba, y con la ventana incompleta un arranque en calor subía el
  perfil sin haberlo decidido.
  Observación que no es software: en reposo el equipo marca 62–65 °C con el
  ventilador a 3.700 rpm y con carga ligera pega puntas de 90–104 °C. Conviene una
  limpieza física (polvo en el disipador, pasta); desde el software no se ve.

**NO VERIFICADO en vivo**:

1. El revisor térmico v5 (N22) a lo largo de un día: ya está desplegado y arrancó
   bien (arriba), pero el fin del vaivén se confirma con horas de uso:
   `grep -c 'Profile: .* -> ' /var/log/zenbook-thermal.log` debe mostrar unos pocos
   cambios por hora, no uno por minuto.
2. La elección de la instancia de teclas por su grupo (`bk.py`, `fn-lock.py`): ya
   desplegada (19:17:15), pero el teclado está acoplado desde antes; falta la prueba
   con él suelto (ninguna línea de error de `hog-lib` por orden).
3. El camino de fallo del bucle de reinicio de `deploy.sh` (N18): necesita root y
   un servicio que falle.
4. La luz automática con el teclado suelto (B5) y el mapeo táctil de X11 (M12):
   cubiertos por banco, sin hardware/X11 hoy.
5. El rendimiento de cada perfil térmico (si `performance` termina antes un trabajo
   pesado que `balanced`): no medido; solo se midieron temperatura y ventilador.
