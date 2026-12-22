# Guía de Instalación para Principiantes

Esta guía te ayudará a configurar tu ASUS Zenbook Duo 2024 en Linux paso a paso.

## 📋 Requisitos Previos

1.  **Sistema Operativo**: Recomendamos **Ubuntu 24.04 LTS** o superior, o **Debian 12**.
2.  **Entorno de Escritorio**: Esta guía está diseñada para **GNOME** (el escritorio por defecto de Ubuntu).
3.  **Conexión a Internet**: Necesaria para descargar dependencias.

---

## 🛠️ Paso 1: Abrir la Terminal

Presiona `Ctrl + Alt + T` en tu teclado para abrir una ventana de terminal. Aquí es donde escribiremos los comandos.

## 🛠️ Paso 2: Descargar el Código

Copia y pega el siguiente comando en la terminal y presiona `Enter`:

```bash
git clone https://github.com/carlosh7/asus_UX8406MA.git
```

Este comando descargará todos los archivos necesarios a una carpeta llamada `asus_UX8406MA` en tu equipo.

## 🛠️ Paso 3: Entrar en la Carpeta

Escribe lo siguiente:

```bash
cd asus_UX8406MA
```

## 🛠️ Paso 4: Ejecutar el Instalador

Ahora vamos a ejecutar el script que instala todo automáticamente. Te pedirá tu contraseña (es normal que no se vean asteriscos mientras escribes).

```bash
sudo ./install/install.sh
```

**¿Qué hace este script?**
- Instala programas necesarios (drivers de USB, sensores de luz, etc.).
- Configura el sistema para que el brillo se sincronice solo.
- Instala el "demonio" (un programa que corre de fondo) para detectar el teclado.
- El driver de la NPU de Intel **no** se instala salvo que pases `--with-npu` al instalador. No hace falta para nada de lo demás.
- **Inicia todos los servicios** sin necesidad de reiniciar primero.
- **Verifica todo al final** ejecutando `zenbook-health-check.sh` y mostrando el resultado.

## 🛠️ Paso 5: Verificar que todo funciona

Al terminar la instalación, el script ejecuta automáticamente una verificación completa. También puedes ejecutarla tú cuando quieras:

```bash
zenbook-health-check.sh
```

Debes ver `✅ ALL CHECKS PASSED` si todo quedó bien.

## 🛠️ Paso 6: Configurar los Atajos de Teclado (Opcional pero recomendado)

El instalador ya configuró las teclas del teclado (`setup-hotkeys.sh`): funcionan directas, sin `Super`.

| Tecla | Hace |
|---|---|
| `F1` · `F2` · `F3` | Silencio · bajar · subir el volumen |
| `F4` | Luz del teclado |
| `F5` · `F6` | Brillo de la pantalla |
| `F7` | Cambiar entre una y dos pantallas |
| `F9` | Silenciar el micrófono |
| `F10` · `F11` | Bluetooth · luz nocturna |
| `Super` + `Esc` | Alternar entre teclas multimedia y teclas `F1`–`F12` |

Funcionan igual con el teclado acoplado (USB) y suelto (Bluetooth). Si alguna no responde, vuelve a ejecutar `setup-hotkeys.sh` como tu usuario (sin `sudo`).

## 🛠️ Paso 7: Reiniciar

Para que todos los cambios surtan efecto (especialmente la detección del teclado y el límite de batería), reinicia tu computadora.

Después de reiniciar, vuelve a ejecutar la verificación para confirmar:

```bash
zenbook-health-check.sh
```

---

## ✅ ¿Cómo saber si funcionó?

1.  **Segunda Pantalla**: Al despegar el teclado físico, la pantalla inferior debería encenderse sola. Al ponerlo encima, debería apagarse.
2.  **Brillo**: Si cambias el brillo de la pantalla principal, la de abajo debería cambiar igual.
3.  **Teclado**: Prueba presionar `F3`. Debería subir el volumen.

¡Felicidades! Ya tienes tu Zenbook Duo optimizada para Linux.