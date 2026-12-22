#!/usr/bin/env python3
"""Genera STRUCTURE.md desde el árbol real del repo.

STRUCTURE.md es un documento generado: no se edita a mano. Al añadir o quitar
archivos del repo, volver a ejecutar:

    python3 scripts/gen-structure.py

Quedan fuera del árbol: .git, .video_agent, __pycache__, la caché de ruff, los
objetos de la compilación y los binarios que produce `make -C daemon`.
"""
import os

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FUERA = {".git", ".video_agent", "__pycache__", ".ruff_cache"}   # .ruff_cache: caché del revisor de Python (aparece al pasarlo)
FUERA_SUFIJOS = (".o", ".pyc")
BINARIOS = {"zenbook-duo", "zenbook-sendkey"}   # productos de `make`


def listado(ruta):
    nombres = []
    for n in os.listdir(ruta):
        p = os.path.join(ruta, n)
        if n in FUERA or n.endswith(FUERA_SUFIJOS):
            continue
        if os.path.isfile(p) and n in BINARIOS and os.path.basename(ruta) == "daemon":
            continue
        nombres.append(n)
    carpetas = sorted((n for n in nombres if os.path.isdir(os.path.join(ruta, n))), key=str.lower)
    archivos = sorted((n for n in nombres if not os.path.isdir(os.path.join(ruta, n))), key=str.lower)
    return carpetas + archivos


lineas = ["asus_UX8406MA/"]


def ramas(ruta, prefijo):
    hijos = listado(ruta)
    for i, n in enumerate(hijos):
        p = os.path.join(ruta, n)
        ultimo = i == len(hijos) - 1
        es_dir = os.path.isdir(p)
        lineas.append(prefijo + ("└── " if ultimo else "├── ") + n + ("/" if es_dir else ""))
        if es_dir:
            ramas(p, prefijo + ("    " if ultimo else "│   "))


ramas(RAIZ, "")

documento = (
    "# Project Structure\n"
    "\n"
    "> Generado automáticamente desde el árbol real: no editar a mano. Al mover,\n"
    "> añadir o retirar archivos, ejecutar `python3 scripts/gen-structure.py`.\n"
    "\n"
    "```\n" + "\n".join(lineas) + "\n```\n"
    "\n"
    "## Qué queda fuera del árbol y por qué\n"
    "\n"
    "- `.git/`, `.video_agent/`: no son parte del proyecto.\n"
    "- `daemon/src/*.o`, `daemon/zenbook-duo`, `daemon/zenbook-sendkey`: productos de\n"
    "  `make -C daemon` (los crea `deploy.sh`; no se versionan).\n"
    "- `systemd/zenbook-resume-audio.service`: retirado en la ronda 11; se conserva para\n"
    "  rollback y **no** se instala.\n"
    "\n"
    "## Los bancos de pruebas (`scripts/test-*.sh`)\n"
    "\n"
    "Son herméticos: simulan sysfs, systemd, Bluetooth y PipeWire con dobles, se ejecutan\n"
    "como usuario normal y no tocan el hardware. `scripts/test-all.sh` los pasa todos\n"
    "juntos y sale con error si uno falla.\n"
)

with open(os.path.join(RAIZ, "STRUCTURE.md"), "w") as f:
    f.write(documento)
print(f"STRUCTURE.md regenerado ({len(lineas)} entradas)")
