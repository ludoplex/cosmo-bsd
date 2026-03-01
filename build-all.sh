#!/bin/sh
# Build BSD utilities with Cosmopolitan
set -e

CC="${CC:-cosmocc}"
CFLAGS="-mcosmo -Os -Wall"
OUTDIR="${OUTDIR:-build}"

mkdir -p "$OUTDIR"

echo "=== Building BSD utilities with Cosmopolitan ==="
echo "CC: $CC"
echo "Output: $OUTDIR"
echo ""

# Build each utility
for prog in cat cp ls mkdir rm; do
    echo "--- Building $prog ---"
    if [ -f "${prog}_cosmo.c" ]; then
        $CC $CFLAGS -o "$OUTDIR/${prog}.com" "${prog}_cosmo.c"
        echo "Built: $OUTDIR/${prog}.com"
    else
        echo "Skip: ${prog}_cosmo.c not found"
    fi
done

echo ""
echo "=== Build complete ==="
ls -la "$OUTDIR"/*.com 2>/dev/null || echo "No .com files built"
