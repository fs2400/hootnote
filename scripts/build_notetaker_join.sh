#!/bin/bash
# Builds the notetaker's join helper (NotetakerJoin/) into a folder: notetaker-join.js and the
# playwright-core package it runs with (no browser download: it drives the installed Google Chrome).
#   scripts/build_notetaker_join.sh <output folder>
# Needs Node.js and npm. Builds in ~/Library/Caches/Hootnote, outside cloud-synced folders, which lock
# files while npm writes them.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: scripts/build_notetaker_join.sh <output folder>}"
WORK="$HOME/Library/Caches/Hootnote/notetaker-join"

command -v npm >/dev/null || { echo "npm not found: install Node.js to build the notetaker's join helper." >&2; exit 1; }

mkdir -p "$WORK"
rsync -a --delete --exclude node_modules --exclude dist NotetakerJoin/ "$WORK/"
(
    cd "$WORK"
    if [ -f package-lock.json ]; then
        # Reinstall only when the lock file changed since the last install.
        if ! cmp -s package-lock.json node_modules/.package-lock.json 2>/dev/null; then
            npm ci --no-audit --no-fund --loglevel=error
        fi
    else
        npm install --no-audit --no-fund --loglevel=error
    fi
    npm run --silent typecheck
    npm run --silent build
)
# The first install writes the lock file; keep it with the source.
[ -f NotetakerJoin/package-lock.json ] || cp "$WORK/package-lock.json" NotetakerJoin/package-lock.json

rm -rf "$OUT"
mkdir -p "$OUT/node_modules"
cp "$WORK/dist/notetaker-join.js" "$OUT/"
rsync -a "$WORK/node_modules/playwright-core" "$OUT/node_modules/"
cp NotetakerJoin/vendor/vexa-join/LICENSE "$OUT/VEXA-LICENSE.txt"
cp NotetakerJoin/vendor/vexa-join/NOTICE "$OUT/VEXA-NOTICE.txt"
echo "Built the notetaker's join helper in $OUT"
