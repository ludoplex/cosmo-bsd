#!/bin/sh
# =============================================================================
# test-add skill — Deterministic arithmetic for mcpd tool-call testing
# =============================================================================
# Input:  JSON on $1 with fields "a" and "b" (integers)
# Output: JSON with field "sum" = a + b
# =============================================================================

INPUT="${1:-{}}"

A=$(echo "$INPUT" | jq -r '.a // 0')
B=$(echo "$INPUT" | jq -r '.b // 0')

# Validate inputs are integers
case "$A" in
    ''|*[!0-9-]*) A=0 ;;
esac
case "$B" in
    ''|*[!0-9-]*) B=0 ;;
esac

SUM=$((A + B))
echo "{\"sum\": ${SUM}}"
