#!/bin/bash
# ============================================================================
# test-weekly-maintenance.sh — banco de weekly-maintenance.sh (sin root)
#
# ronda 12 (B3): el mantenimiento semanal moría sin snapd y su
# `apt-get autoremove -y` podía dejar sin kernel de respaldo. Este banco
# comprueba con stubs:
#   1. sin `snap` en PATH el script llega hasta el final
#   2. con una revisión "disabled" (inglés) la quita
#   3. autoremove solo se ejecuta si la simulación deja intactos el kernel en
#      uso y el de respaldo (el otro más reciente)
#   4. --dry-run muestra órdenes pero no ejecuta nada
#   5. un final frágil (df sin salida) no rompe el mantenimiento
#
# Stubs por PATH (PATH reducido al sandbox): snap, journalctl, apt-get, find,
# df, uname, dpkg-query; y enlaces a las herramientas de texto reales.
# Nada toca el sistema.
# Uso: ./test-weekly-maintenance.sh
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

SCRIPT="$(pwd)/weekly-maintenance.sh"
PASS=0; FAIL=0
check() { # nombre esperado obtenido
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1)); echo "PASS: $1"
    else
        FAIL=$((FAIL + 1)); echo "FAIL: $1 (esperado='$2' obtenido='$3')"
    fi
}

scenario() { # $1=con_snap(yes/no) → construye el sandbox e IMPRIME su ruta
    local WITH_SNAP; WITH_SNAP="$1"
    local T; T="$(mktemp -d)"
    mkdir -p "$T/bin"

    # herramientas inocuas: enlaces a los binarios reales. «type -P» salta
    # funciones: en consolas donde `grep` es una función, «command -v grep»
    # devuelve solo el nombre y el enlace quedaría apuntando a sí mismo.
    local tool
    for tool in date awk tr tail cat grep sed sort; do
        ln -s "$(type -P "$tool")" "$T/bin/$tool"
    done

    # journalctl: registra y sale bien
    printf '#!/bin/bash\necho "journalctl $*" >> "%s/calls.log"\nexit 0\n' "$T" > "$T/bin/journalctl"

    # find: registra SIN borrar nada (hermético)
    printf '#!/bin/bash\necho "find $*" >> "%s/calls.log"\nexit 0\n' "$T" > "$T/bin/find"

    # df: salida mínima para ambos usos (df -h y df --output=pcent); con $T/df.falla no da nada
    cat > "$T/bin/df" <<EOF
#!/bin/bash
[ -e "$T/df.falla" ] && exit 1
case "\$*" in
    *--output=pcent*) echo "Use%"; echo " 42%" ;;
    *) echo "Filesystem  Size  Used  Avail  Use%  Mounted" ;;
esac
exit 0
EOF

    # apt-get: la simulación imprime el arreglo del caso (código en apt-sim.rc);
    # lo demás se registra
    cat > "$T/bin/apt-get" <<EOF
#!/bin/bash
if [ "\$1" = "-s" ]; then
    cat "$T/apt-sim.txt" 2>/dev/null
    [ -e "$T/apt-sim.rc" ] && exit "\$(cat "$T/apt-sim.rc")"
    exit 0
fi
echo "apt-get \$*" >> "$T/calls.log"
exit 0
EOF

    # uname -r: el kernel en uso (la ruta va incrustada: T no sale de scenario)
    printf '#!/bin/sh\ncat "%s/uname.txt" 2>/dev/null || echo 6.14.0-52-generic\n' "$T" > "$T/bin/uname"

    # dpkg-query: los kernels instalados
    printf '#!/bin/sh\ncat "%s/dpkg.txt" 2>/dev/null\nexit 0\n' "$T" > "$T/bin/dpkg-query"
    printf 'linux-image-6.14.0-50-generic install ok installed\nlinux-image-6.14.0-52-generic install ok installed\n' > "$T/dpkg.txt"

    # snap (opcional): `list --all` imprime el arreglo; `remove` se registra
    if [ "$WITH_SNAP" = yes ]; then
        cat > "$T/bin/snap" <<EOF
#!/bin/bash
if [ "\$1" = list ]; then
    cat "$T/snap-list.txt" 2>/dev/null
    exit 0
fi
echo "snap \$*" >> "$T/calls.log"
exit 0
EOF
    fi

    chmod +x "$T/bin/journalctl" "$T/bin/find" "$T/bin/df" "$T/bin/apt-get" "$T/bin/uname" "$T/bin/dpkg-query"
    [ "$WITH_SNAP" = yes ] && chmod +x "$T/bin/snap"
    echo "$T"
}

run_scenario() { # $1=sandbox | resto: args del script → ejecuta y guarda exit code
    local T; T="$1"; shift
    env WEEKLY_MAINTENANCE_LOG="$T/maint.log" PATH="$T/bin" /bin/bash "$SCRIPT" "$@" > "$T/out.log" 2>&1
    echo "$?" > "$T/exit.code"
}
autoremove() { grep '^apt-get autoremove' "$1/calls.log" 2>/dev/null | head -1; }   # vacío = no se ejecutó

# --- 1: sin snap en PATH el script sigue hasta el final ------------------------
t=$(scenario no)
: > "$t/apt-sim.txt"
run_scenario "$t"
check "1 sin snap: exit 0" "0" "$(cat "$t/exit.code")"
check "1 sin snap: llega al final" "yes" "$(grep -q 'Weekly Maintenance Complete' "$t/maint.log" && echo yes || echo no)"
check "1 sin snap: lo declara" "yes" "$(grep -q 'snap no disponible' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

# --- 2: con una revisión "disabled" la quita -----------------------------------
t=$(scenario yes)
printf 'Name    Version  Rev  Tracking       Publisher   Notes\nfirefox 120.0    4173 latest/stable  mozilla     -\ngnome   3.38     230  latest/stable  canonical   disabled\n' > "$t/snap-list.txt"
: > "$t/apt-sim.txt"
run_scenario "$t"
check "2 snap remove de la revisión disabled" "snap remove gnome --revision=230" "$(grep '^snap remove' "$t/calls.log" | head -1)"
rm -rf "$t"

# --- 3: autoremove solo si el kernel en uso y el de respaldo quedan -------------
# 3a: la simulación retira un kernel VIEJO y paquetes sueltos → se ejecuta tal cual
t=$(scenario no)
printf 'Remv linux-image-6.14.0-48-generic [1 kB]\nRemv linux-modules-6.14.0-48-generic [1 kB]\nRemv foo-common [100 kB]\n' > "$t/apt-sim.txt"
run_scenario "$t"
check "3a kernel viejo: autoremove normal" "apt-get autoremove -y" "$(autoremove "$t")"
check "3a sin aviso de omisión" "no" "$(grep -q 'autoremove OMITIDO' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

# 3b: la simulación retira el de respaldo (6.14.0-50, el otro más reciente) → no se ejecuta
t=$(scenario no)
printf 'Remv linux-image-6.14.0-50-generic [1 kB]\nRemv foo-common [100 kB]\n' > "$t/apt-sim.txt"
run_scenario "$t"
check "3b kernel de respaldo en la lista: NO se ejecuta autoremove" "" "$(autoremove "$t")"
check "3b y dice por qué" "yes" "$(grep -q 'autoremove OMITIDO.*de respaldo (6.14.0-50)' "$t/maint.log" && echo yes || echo no)"
check "3b el resto del mantenimiento sigue" "yes" "$(grep -q 'apt-get clean' "$t/calls.log" && echo yes || echo no)"
check "3b llega al final" "0" "$(cat "$t/exit.code")"
rm -rf "$t"

# 3c: la simulación retira el kernel EN USO → tampoco
t=$(scenario no)
printf 'Remv linux-image-6.14.0-52-generic [1 kB]\n' > "$t/apt-sim.txt"
run_scenario "$t"
check "3c kernel en uso en la lista: NO se ejecuta" "" "$(autoremove "$t")"
check "3c y dice cuál" "yes" "$(grep -q 'autoremove OMITIDO.*kernel en uso (6.14.0-52)' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

# 3d: la simulación falla (apt ocupado, sin permiso) → no se arriesga
t=$(scenario no)
: > "$t/apt-sim.txt"; echo 100 > "$t/apt-sim.rc"
run_scenario "$t"
check "3d simulación imposible: NO se ejecuta" "" "$(autoremove "$t")"
check "3d lo deja dicho y sigue" "yes" "$(grep -q 'autoremove omitido: no se pudo simular' "$t/maint.log" && grep -q 'Weekly Maintenance Complete' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

# 3e: nada que retirar
t=$(scenario no)
printf 'NOTA: esto es solo una simulación\n0 actualizados, 0 para eliminar\n' > "$t/apt-sim.txt"
run_scenario "$t"
check "3e nada que retirar: no se ejecuta" "" "$(autoremove "$t")"
check "3e lo deja dicho" "yes" "$(grep -q 'autoremove: nada que retirar' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

# --- 4: --dry-run muestra órdenes pero NO ejecuta nada --------------------------
t=$(scenario yes)
printf 'Name    Version  Rev  Tracking       Publisher   Notes\ngnome   3.38     230  latest/stable  canonical   disabled\n' > "$t/snap-list.txt"
printf 'Remv foo-common [100 kB]\n' > "$t/apt-sim.txt"
: > "$t/calls.log"
DRYOUT=$(env WEEKLY_MAINTENANCE_LOG="$t/maint.dry.log" PATH="$t/bin" /bin/bash "$SCRIPT" --dry-run 2>&1)
check "4 dry-run muestra la orden de autoremove" "yes" "$(printf '%s\n' "$DRYOUT" | grep -q 'DRY-RUN: apt-get autoremove -y' && echo yes || echo no)"
check "4 dry-run muestra la orden de snap" "yes" "$(printf '%s\n' "$DRYOUT" | grep -q 'DRY-RUN: snap remove gnome --revision=230' && echo yes || echo no)"
check "4 dry-run no ejecuta snap remove" "no" "$(grep -q '^snap remove' "$t/calls.log" 2>/dev/null && echo yes || echo no)"
check "4 dry-run no ejecuta autoremove" "no" "$(grep -q '^apt-get autoremove' "$t/calls.log" 2>/dev/null && echo yes || echo no)"
rm -rf "$t"

# --- 5: df sin salida no rompe el final -----------------------------------------
t=$(scenario no)
: > "$t/apt-sim.txt"; : > "$t/df.falla"
run_scenario "$t"
check "5 df ilegible: llega al final" "0" "$(cat "$t/exit.code")"
check "5 df ilegible: sin alerta falsa de disco" "no" "$(grep -q 'ALERT' "$t/maint.log" && echo yes || echo no)"
rm -rf "$t"

echo "RESULTADO: $PASS PASS, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
