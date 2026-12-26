#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

# Pick a Python 3 that has Pillow: $PYTHON, then python3 on PATH, then /usr/bin/python3.
PY=""
for cand in "${PYTHON:-}" python3 /usr/bin/python3; do
    if [ -n "$cand" ] && command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import PIL" >/dev/null 2>&1; then
        PY="$cand"
        break
    fi
done
if [ -z "$PY" ]; then
    echo "ERROR: no Python 3 with Pillow found. Install it: python3 -m pip install --user 'Pillow>=5'" >&2
    exit 1
fi
echo "Using $("$PY" -c 'import sys, PIL; print(sys.executable, "(Python", sys.version.split()[0] + ", Pillow", PIL.__version__ + ")")')"

echo "=== Running tiny-isp software unit tests ==="
"$PY" -m unittest discover -s . -t . -p 'test_*.py'

echo ""
echo "=== Running tiny-isp quick demo smoke test ==="
"$PY" -m ui --quick
