#!/usr/bin/env bash
# The read path, end to end (R1, #2334, decision D): build a signed registry
# with the `bynk registry` tooling (an offline root, a delegate, two versions of
# `conformance-fixture/hello`, one yanked), seed `bynk dev`'s local bucket with
# it, serve the service, and hold it to the protocol with
# `bynk registry conformance --read-only`.
#
#   BYNK=<path to bynk> scripts/check-read-path.sh
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
work="$(mktemp -d)"
# `bynk dev` stops every `wrangler dev` and `workerd` it started when it is
# sent SIGTERM (bynk-cli.md, `bynk dev` step 6), so killing it is enough.
trap 'kill "${dev_pid:-}" 2>/dev/null || true; wait "${dev_pid:-}" 2>/dev/null || true; rm -rf "$work"' EXIT
export BYNK_HOME="$work/home"

# 1. A signed registry, built offline.
"$bynk" registry init "$work/reg" --id bynk-fixture --key-out "$work/root.key" >/dev/null
# The archives live under `_/dl`, as the production `config.json` says (#49):
# set before the first `add`, which writes where `config.json` points.
python3 - "$work/reg/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["dl"] = "_/dl"
open(p, "w").write(json.dumps(c, indent=2) + "\n")
PY
"$bynk" registry delegate "$work/reg" --key "$work/root.key" --delegate-out "$work/online.key" 2>/dev/null
for v in 1.0.0 1.1.0; do
  pkg="$work/pkgs/hello-$v"
  mkdir -p "$pkg/src"
  printf '[package]\nname = "conformance-fixture/hello"\nversion = "%s"\n' "$v" > "$pkg/bynk.toml"
  printf 'commons greet\n\nfn hello() -> String {\n  "hello %s"\n}\n' "$v" > "$pkg/src/greet.bynk"
  "$bynk" registry add "$work/reg" "$pkg" --key "$work/online.key" 2>/dev/null
done
"$bynk" registry yank "$work/reg" conformance-fixture/hello 1.0.0 2>/dev/null

# 2. Seed `bynk dev`'s local bucket. `bynk dev` runs `wrangler dev` in local
# mode; both sides share one persistence directory.
persist="$work/persist"
# From the scratch directory, so wrangler's local cache (which records the
# machine's network details) is written there and never into the repository.
(cd "$work" && "$here/seed/seed.sh" "$work/reg" --bucket registry-store-store --local --persist-to "$persist")

# 3. Serve it, and wait until it answers.
"$bynk" dev "$here" --ready-json "$work/ready.json" -- --persist-to "$persist" >"$work/dev.log" 2>&1 &
dev_pid=$!
for _ in $(seq 1 120); do
  [[ -s "$work/ready.json" ]] && break
  kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
  sleep 1
done
[[ -s "$work/ready.json" ]] || { echo "bynk dev never became ready" >&2; cat "$work/dev.log" >&2; exit 1; }
url="$(grep -o 'http://[^"]*' "$work/ready.json" | sed -n 1p)"

# 4. Hold it to the protocol.
"$bynk" registry conformance "$url" --read-only --package conformance-fixture/hello

# 5. The caching headers. `config.json` and the index files for 60 seconds,
# revalidated against their tag; an archive for good, tagged with its digest;
# everything else never.
fail() { echo "check-read-path: $*" >&2; exit 1; }
header() { # header <name> <curl args…>: the response header's value, lowercased name
  local name="$1"; shift
  curl -s -o /dev/null -D - "$@" | tr -d '\r' | awk -v n="$name" '!done && tolower($0) ~ "^"n":" { sub(/^[^:]*: */, ""); print; done = 1 }'
}
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
for path in config.json conformance-fixture/hello; do
  cc="$(header cache-control "$url/$path")"
  [[ "$cc" == "public, max-age=60" ]] || fail "/$path is sent \`cache-control: $cc\`, not \`public, max-age=60\`"
  tag="$(header etag "$url/$path")"
  [[ -n "$tag" ]] || fail "/$path has no etag"
  [[ "$(status "$url/$path" -H "if-none-match: $tag")" == 304 ]] || fail "/$path doesn't answer 304 to its own etag"
done
hex="$(curl -s "$url/conformance-fixture/hello" | python3 -c '
import base64, json, sys
print(base64.b64decode(json.loads(sys.stdin.readline())["checksum"][7:]).hex())')"
cc="$(header cache-control "$url/_/dl/sha256/$hex")"
[[ "$cc" == "public, max-age=31536000, immutable" ]] || fail "the archive is sent \`cache-control: $cc\`, not \`public, max-age=31536000, immutable\`"
[[ "$(header etag "$url/_/dl/sha256/$hex")" == "\"$hex\"" ]] || fail "the archive's etag isn't its digest"
[[ "$(status "$url/_/dl/sha256/$hex" -H "if-none-match: \"$hex\"")" == 304 ]] || fail "the archive doesn't answer 304 to its digest"
missing="$url/_/dl/sha256/$(printf '0%.0s' $(seq 1 64))"
[[ "$(status "$missing")" == 404 ]] || fail "a missing archive isn't 404"
[[ "$(header cache-control "$missing")" == no-store ]] || fail "a missing archive's 404 can be stored"
[[ "$(header cache-control "$url/nobody/nothing")" == no-store ]] || fail "a missing index file's 404 can be stored"
# The root belongs to organisations (#49): the old archive path is refused, and
# an archive is not served from anywhere but under `_/dl`.
[[ "$(status "$url/dl/sha256/$hex")" == 404 ]] || fail "the old archive path /dl/sha256/<hex> is still served"
[[ "$(header cache-control "$url/dl/sha256/$hex")" == no-store ]] || fail "the old archive path's refusal can be stored"
for old in _status/export _operator/takedowns api/conformance-fixture/hello account/me _/nothing; do
  [[ "$(status "$url/$old")" == 404 ]] || fail "/$old isn't the files service's 404"
  [[ "$(header cache-control "$url/$old")" == no-store ]] || fail "/$old's 404 can be stored"
done
[[ "$(header cache-control "$url/_/status/export")" == no-store ]] || fail "/_/status/export can be stored"
# The catalogue (#30) is derived and never seeded: a seeded registry has none
# until the backfill (scripts/check-catalogue.sh), and nothing under its prefixes
# is served by its key, whatever the bucket holds.
# The publish records (#31) are the service's own data: a seeded package has none
# (it never passed through its agent), and `/_/meta/` serves only a well-formed
# `<org>/<package>`.
for path in _/catalogue.json _/status/catalogue/x _/catalogue/conformance-fixture/hello _/catalogue/_ready _/served/catalogue.json _/meta/conformance-fixture/hello _/meta/_/hello _/meta/Conformance-Fixture/hello _/meta/conformance-fixture _/meta/ _/meta/conformance-fixture/hello/x; do
  [[ "$(status "$url/$path")" == 404 ]] || fail "/$path isn't 404 on a seeded registry"
  [[ "$(header cache-control "$url/$path")" == no-store ]] || fail "/$path's 404 can be stored"
done
echo "check-read-path: config.json and the index files are cached for 60s, archives for good, and nothing else"

# CORS (#29): any page may read the public paths. The grant is the literal `*`,
# never an echoed origin, and carries no `Vary: Origin`, so the edge cache
# (keyed by URL alone) can't serve one site's grant to another.
page="https://any-page.example"
for path in config.json conformance-fixture/hello "_/dl/sha256/$hex"; do
  [[ "$(header access-control-allow-origin -H "origin: $page" "$url/$path")" == "*" ]] ||
    fail "/$path doesn't grant \`*\` to a cross-origin read"
  [[ -z "$(header access-control-allow-credentials -H "origin: $page" "$url/$path")" ]] ||
    fail "/$path allows credentials"
  vary="$(header vary -H "origin: $page" "$url/$path")"
  [[ "${vary,,}" != *origin* ]] || fail "/$path varies on origin ($vary), which the edge cache can't key on"
done
# The edge keys by URL alone and the CLI sends no `Origin`, so a copy cached
# from a CLI fetch must carry the grant too, or browsers would be refused until
# it expired (a year, for an archive).
for path in config.json conformance-fixture/hello "_/dl/sha256/$hex"; do
  [[ "$(header access-control-allow-origin "$url/$path")" == "*" ]] ||
    fail "/$path, fetched with no Origin (as the CLI does), carries no \`*\` grant for the edge to cache"
done
[[ "$(status -X OPTIONS -H "origin: $page" -H 'access-control-request-method: GET' "$url/config.json")" == 204 ]] ||
  fail "a preflight for config.json isn't 204"
[[ "$(header access-control-allow-origin -X OPTIONS -H "origin: $page" -H 'access-control-request-method: GET' "$url/config.json")" == "*" ]] ||
  fail "a preflight for config.json doesn't grant \`*\`"
echo "check-read-path: any origin may read the public paths, with \`*\` and no Vary on origin"
