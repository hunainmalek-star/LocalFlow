#!/bin/bash
# One command: build (incremental), install to ~/Applications, and launch LocalFlow.
set -euo pipefail
cd "$(dirname "$0")"
./scripts/build-app.sh
pkill -x LocalFlow 2>/dev/null && sleep 0.5 || true
open "$HOME/Applications/LocalFlow.app"
echo "✓ LocalFlow is running — hold fn to dictate."
