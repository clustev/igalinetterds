#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
PYTHON_BIN="$(command -v python3.14 || command -v python3 || true)"
if [[ -z "$PYTHON_BIN" ]]; then
  echo "Python 3 is required. Install it first, then rerun this script." >&2
  exit 1
fi

"$PYTHON_BIN" -m venv "$PROJECT_DIR/.tools/venv"
"$PROJECT_DIR/.tools/venv/bin/python3" -m pip install --upgrade pip
"$PROJECT_DIR/.tools/venv/bin/python3" -m pip install -r "$PROJECT_DIR/requirements.txt"
"$PROJECT_DIR/.tools/venv/bin/python3" -m pip install -r "$PROJECT_DIR/build-requirements.txt"
printf 'Development Python environment is ready: %s\n' "$PROJECT_DIR/.tools/venv/bin/python3"
