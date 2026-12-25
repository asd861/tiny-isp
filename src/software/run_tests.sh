#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

echo "=== Running tiny-isp software unit tests ==="
python3 -m unittest discover -s . -t . -p 'test_*.py'

echo ""
echo "=== Running tiny-isp quick demo smoke test ==="
python3 -m ui --quick
