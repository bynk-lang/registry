#!/usr/bin/env bash
# Tests for scripts/check-github-app.sh, against a local stand-in for GitHub that
# verifies the JWT's signature.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
server=""
trap '[[ -z "$server" ]] || kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
make() { # make <dir> <id> <key file>
  mkdir -p "$work/$1"
  printf '%s' "$2" >"$work/$1/github-app-id"
  openssl pkcs8 -topk8 -nocrypt -in "$work/$3" -outform DER | openssl base64 -A >"$work/$1/github-app-key.b64"
}
for k in ours theirs; do openssl genrsa -out "$work/$k.pem" 2048 2>/dev/null; done
openssl pkey -in "$work/ours.pem" -pubout -out "$work/pub.pem"
make good 42 ours.pem
make wrong-key 42 theirs.pem
make wrong-id 43 ours.pem

cat >"$work/github.py" <<'PY'
import base64, http.server, json, subprocess, sys
work = sys.argv[1]
def raw(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))
class GitHub(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        head, claims, signature = self.headers["authorization"].split()[1].split(".")
        open(work + "/sig", "wb").write(raw(signature))
        good = subprocess.run(["openssl", "dgst", "-sha256", "-verify", work + "/pub.pem", "-signature", work + "/sig"],
                              input=f"{head}.{claims}".encode(), capture_output=True).returncode == 0
        c = json.loads(raw(claims))
        good = good and c["iss"] == "42" and c["exp"] - c["iat"] <= 600
        self.send_response(200 if good else 401)
        self.end_headers()
        self.wfile.write(json.dumps({"slug": "an-app", "id": 42} if good else {"message": "no"}).encode())
    def log_message(self, *_):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), GitHub)
open(work + "/port.tmp", "w").write(str(s.server_port))
import os; os.rename(work + "/port.tmp", work + "/port")
s.serve_forever()
PY
python3 "$work/github.py" "$work" &
server=$!
for _ in $(seq 50); do [[ -f "$work/port" ]] && break; sleep 0.1; done
export GITHUB_API="http://127.0.0.1:$(cat "$work/port")"

"$here/check-github-app.sh" "$work/good" an-app >"$work/out" || { echo "test-check-github-app: a good pair was refused" >&2; exit 1; }
refuse() { # refuse <dir> <slug> <text>
  if "$here/check-github-app.sh" "$work/$1" "$2" >"$work/out" 2>&1; then echo "test-check-github-app: $1 as $2 passed" >&2; exit 1; fi
  grep -q "$3" "$work/out" || { cat "$work/out" >&2; echo "test-check-github-app: $1 doesn't say \"$3\"" >&2; exit 1; }
  ! grep -qF "$(cat "$work/$1/github-app-key.b64")" "$work/out" || { echo "test-check-github-app: the key was printed" >&2; exit 1; }
}
refuse wrong-key an-app "aren't a pair"
refuse wrong-id an-app "aren't a pair"
refuse good another-app "not this environment's"
echo "test-check-github-app: all passed"
