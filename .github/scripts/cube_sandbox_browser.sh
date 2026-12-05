#!/bin/bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 K. S. Ernest (iFire) Lee
# Opens build/web in headless Chrome for 60 seconds and writes the page's console lines to $1.
# Further arguments are Chrome flags, for example to turn WebGPU on or off.
set -euo pipefail
log="$1"
shift
port=8060
python3 -m http.server "$port" --bind 127.0.0.1 --directory build/web > /dev/null 2>&1 &
server=$!
trap 'kill "$server"' EXIT
sleep 1
profile=$(mktemp -d)
timeout 60 google-chrome --headless=new --no-sandbox --no-first-run --enable-logging=stderr --v=0 \
	--use-angle=swiftshader --enable-unsafe-swiftshader --user-data-dir="$profile" "$@" \
	"http://127.0.0.1:$port/index.html" 2>&1 | grep 'CONSOLE' > "$log" || true
cat "$log"
