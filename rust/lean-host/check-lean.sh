#!/usr/bin/env bash
# Lean-in-zkVM host harness (attest/Plan-lean-zk.md).
#
# Reproduces, on the host, exactly what the (rv64) zkVM guest must reproduce:
#   1. compile a tiny Lean module to .olean with the canonical toolchain;
#   2. export it to lean4export NDJSON;
#   3. re-check it with the canonical `leanchecker` (the kernel replay).
#
# Usage:  ./check-lean.sh <lean-file> [module-name]
# Env:    LEAN_BIN  — directory containing lean/leanexport/leanchecker
#                     (default: the elan v4.35.0 toolchain)
#
# Exit 0 and "ACCEPTED" means the canonical kernel accepted every declaration in
# the export — the same verdict the zkVM guest's public output must carry.
set -euo pipefail

LEAN_FILE="${1:?usage: check-lean.sh <lean-file> [module-name]}"
MODULE="${2:-$(basename "${LEAN_FILE%.lean}")}"

LEAN_BIN="${LEAN_BIN:-$HOME/.elan/toolchains/leanprover--lean4---v4.35.0/bin}"
for tool in lean leanexport leanchecker; do
  if [ ! -x "$LEAN_BIN/$tool" ]; then
    echo "missing $tool in $LEAN_BIN" >&2
    exit 2
  fi
done
export PATH="$LEAN_BIN:$PATH"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cp "$LEAN_FILE" "$WORK/$MODULE.lean"

# 1. compile
( cd "$WORK" && lean -o "$MODULE.olean" "$MODULE.lean" )

# 2. export (NDJSON); the file is large, so only its hash and line count are kept
( cd "$WORK" && LEAN_PATH=. leanexport "$MODULE" > "$MODULE.ndjson" )
EXPORT_LINES=$(wc -l < "$WORK/$MODULE.ndjson" | tr -d ' ')
EXPORT_SHA256=$(shasum -a 256 "$WORK/$MODULE.ndjson" | cut -d' ' -f1)

# 3. kernel replay
( cd "$WORK" && LEAN_PATH=. leanchecker "$MODULE" )

echo "ACCEPTED"
echo "module=$MODULE"
echo "exportLines=$EXPORT_LINES"
echo "exportSha256=$EXPORT_SHA256"
