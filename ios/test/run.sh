#!/bin/bash
# 在 Linux 上用 GNUstep 執行 app 的協定層，對真正的電腦端做端對端測試。
# 需要：clang、go、libssl-dev，以及用 libobjc2 + libdispatch + libcurl 編譯的 GNUstep base（gnustep-config 要在 PATH）
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
clang $(gnustep-config --objc-flags | sed 's/-MMD -MP//') -fobjc-arc -fblocks -Wno-everything \
  -Ishim -include shim/compat.h ../src/PMCore.m main.m \
  -o "$T/test" $(gnustep-config --base-libs) -ldispatch -lBlocksRuntime -lcrypto
(cd ../../server && go build -o "$T/server" .)
mkdir "$T/照片" "$T/src"
head -c 9000001 /dev/urandom > "$T/src/旅行 1.HEIC"
head -c 30000003 /dev/urandom > "$T/src/旅行 1.MOV"
export XDG_CONFIG_HOME=$T/cfg HOME=$T
"$T/server" -port 48777 -dir "$T/照片" < /dev/null > "$T/log" & 
python3 - <<'P' &
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(s): s.send_response(200); s.send_header('X-Auth','0'*64); s.end_headers(); s.wfile.write(b'{"name":"fake","folder":"/x"}')
    def log_message(s,*a): pass
http.server.HTTPServer(('127.0.0.1',48778),H).serve_forever()
P
sleep 1
CODE=$(sed -n 's/.*"code": "\(.*\)".*/\1/p' "$T/cfg/photo-mover/config.json")
FAKE=127.0.0.1:48778 "$T/test" 127.0.0.1:48777 "$CODE" "$T/src/旅行 1.HEIC" "$T/src/旅行 1.MOV"
cat "$T/log"
cmp "$T/src/旅行 1.HEIC" "$T/照片/旅行 1.HEIC"
cmp "$T/src/旅行 1.MOV" "$T/照片/旅行 1.MOV"
ls -lA --time-style=full-iso "$T/照片"
