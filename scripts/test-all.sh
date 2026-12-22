#!/bin/bash
# ============================================================================
# test-all.sh — pasa TODOS los bancos del repo (test-*.sh) y resume el resultado
#
# Ronda 12: había 7 bancos sueltos y nadie los corría juntos. Cada banco es
# hermético (simula sysfs, systemd y BlueZ con dobles): se puede ejecutar como
# usuario normal y no toca el hardware.
# Uso: ./test-all.sh            → todos
#       ./test-all.sh <texto>   → solo los bancos cuyo nombre contiene ese texto
# Sale con error si un solo banco falla.
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1

FILTRO="${1:-}"
TIEMPO_MAX="${TEST_ALL_TIMEOUT:-300}"
bien=0; fallan=0; total_pass=0; total_fail=0; fallidos=""

printf '%-46s %s\n' "BANCO" "RESULTADO"
printf '%s\n' "--------------------------------------------------------------"
for t in test-*.sh; do
    [ "$t" = "test-all.sh" ] && continue
    [ -n "$FILTRO" ] && [[ "$t" != *"$FILTRO"* ]] && continue
    if [ ! -x "$t" ]; then
        printf '%-46s %s\n' "$t" "SIN EJECUTAR (no es ejecutable)"
        fallan=$((fallan + 1)); fallidos="$fallidos $t"
        continue
    fi
    inicio=$(date +%s)
    out=$(timeout "$TIEMPO_MAX" bash "./$t" 2>&1); rc=$?
    dur=$(($(date +%s) - inicio))
    # La última línea de resumen: «RESULTADO: N PASS, M FAIL» o «Resumen: N PASS, M FAIL»
    res=$(printf '%s\n' "$out" | grep -E '(RESULTADO|Resumen|RESULTADO FINAL): [0-9]+ PASS, [0-9]+ FAIL' | tail -1)
    p=$(printf '%s' "$res" | grep -o -E '[0-9]+ PASS' | grep -o -E '[0-9]+')
    f=$(printf '%s' "$res" | grep -o -E '[0-9]+ FAIL' | grep -o -E '[0-9]+')
    if [ "$rc" -eq 0 ] && [ "${f:-1}" -eq 0 ]; then
        bien=$((bien + 1)); total_pass=$((total_pass + ${p:-0}))
        printf '%-46s %s\n' "$t" "OK  ${p:-?} comprobaciones (${dur}s)"
    else
        fallan=$((fallan + 1)); total_fail=$((total_fail + ${f:-1})); fallidos="$fallidos $t"
        printf '%-46s %s\n' "$t" "FALLA  ${f:-?} de ${p:-?} (código $rc, ${dur}s)"
        printf '%s\n' "$out" | grep -E '^(FAIL|  FAIL)' | head -5 | sed 's/^/        /'
    fi
done
printf '%s\n' "--------------------------------------------------------------"
echo "Bancos: $bien bien, $fallan mal · comprobaciones: $total_pass PASS, $total_fail FAIL"
if [ "$fallan" -gt 0 ]; then
    echo "Bancos a revisar:$fallidos"
    exit 1
fi
echo "TODO EN VERDE"
