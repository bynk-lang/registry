#!/usr/bin/env bash
# The package catalogue, end to end (#30, design/2026-12-13-catalogue.md): a
# registry seeded without any catalogue answers `404` for it; a publish writes
# a row but the catalogue stays `404` until an operator backfills; after the
# backfill the document lists the package, with the edge's headers and the
# same bytes for everyone; a later publish reaches the document on the next
# minute tick, which `bynk dev` runs on request; and a yank, an un-yank, a block,
# an unblock and a takedown are each in the document on the very next read, with
# no tick (the 60-second bound, S2). `bynk dev` has no edge cache, so the purge
# that follows each is a logged no-op here and checked on staging (the deploy
# workflow's edge step). What a package says of itself (#32) is beside its
# record and its entry, as text, and an unsafe repository is never stored.
#
#   BYNK=<path to bynk> WRANGLER="npx -y wrangler@4" scripts/check-catalogue.sh
#
# Needs the admission module (scripts/admission-module.sh) and python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
work="$(mktemp -d)"
trap 'kill "${dev_pid:-}" 2>/dev/null || true; wait "${dev_pid:-}" 2>/dev/null || true; rm -rf "$work"' EXIT
export BYNK_HOME="$work/home"
org=conformance-fixture

[[ -f "$here/src/registry/bynk_registry_core.wasm" ]] || {
  echo "the admission module isn't built: run scripts/admission-module.sh" >&2
  exit 1
}

fail() {
  echo "check-catalogue: $*" >&2
  echo "--- bynk dev log ---" >&2
  tail -60 "$work/dev.log" >&2 || true
  exit 1
}
header() { # header <name> <curl args…>: the response header's value
  local name="$1"; shift
  curl -s -o /dev/null -D - "$@" | tr -d '\r' | awk -v n="$name" '!done && tolower($0) ~ "^"n":" { sub(/^[^:]*: */, ""); print; done = 1 }'
}
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

# 1. An empty registry, a publish token for the organisation, and an operator
# token that can `operate`.
root="$("$bynk" registry init "$work/reg" --id bynk-fixture --key-out "$work/root.key" | grep -o 'ed25519:[^"]*')"
public="$("$bynk" registry delegate "$work/reg" --key "$work/root.key" --delegate-out "$work/online.key" 2>&1 | grep -o 'ed25519:[A-Za-z0-9+/=]*' | sed -n 1p)"
python3 - "$work/reg/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["dl"] = "_/dl"
c["api"] = "_/api"
open(p, "w").write(json.dumps(c, indent=2) + "\n")
PY
full="$("$bynk" registry token "$work/tokens.toml" --org "$org" 2>/dev/null | tail -1)"
operator="bynk_$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
tokens="$(python3 - "$work/tokens.toml" "$operator" <<'PY'
import hashlib, json, sys, tomllib
table = tomllib.load(open(sys.argv[1], "rb"))["token"]
table.append({"sha256": hashlib.sha256(sys.argv[2].encode()).hexdigest(), "organisations": [], "can": ["operate", "withdraw"]})
print(json.dumps(table, separators=(",", ":")))
PY
)"
# A seed may not carry the service's own objects: refused before anything is
# written (the stand-in for wrangler is never run), whichever prefix.
printf '#!/usr/bin/env bash\ntouch "%s/wrangler-ran"\n' "$work" >"$work/never"
chmod +x "$work/never"
for key in _/catalogue/conformance-fixture/greeting _/catalogue/_ready _/served/catalogue.json _/meta/conformance-fixture/greeting; do
  rm -rf "$work/bad"
  cp -r "$work/reg" "$work/bad"
  mkdir -p "$work/bad/$(dirname "$key")"
  echo '{}' >"$work/bad/$key"
  if refused="$(cd "$work" && WRANGLER="$work/never" "$here/seed/seed.sh" "$work/bad" --bucket b --local --persist-to "$work/never-persist" 2>&1)"; then
    fail "seed.sh accepted a directory holding $key"
  fi
  [[ "$refused" == *"$key"* ]] || fail "seed.sh's refusal doesn't name $key: $refused"
  [[ ! -e "$work/wrangler-ran" ]] || fail "seed.sh wrote something before refusing $key"
done
# A restore of the registry's own backup may carry `_/meta/` (publish records are
# data, not derived), but never the catalogue's derived objects.
for key in _/catalogue/conformance-fixture/greeting _/catalogue/_ready _/served/catalogue.json; do
  rm -rf "$work/bad"
  cp -r "$work/reg" "$work/bad"
  mkdir -p "$work/bad/$(dirname "$key")"
  echo '{}' >"$work/bad/$key"
  if (cd "$work" && WRANGLER="$work/never" "$here/seed/seed.sh" "$work/bad" --bucket b --restore --local --persist-to "$work/never-persist") >/dev/null 2>&1; then
    fail "seed.sh --restore accepted a directory holding $key"
  fi
  [[ ! -e "$work/wrangler-ran" ]] || fail "seed.sh --restore wrote something before refusing $key"
done
rm -rf "$work/bad"
cp -r "$work/reg" "$work/bad"
mkdir -p "$work/bad/_/meta/conformance-fixture"
echo '{}' >"$work/bad/_/meta/conformance-fixture/greeting"
(cd "$work" && WRANGLER="$work/never" "$here/seed/seed.sh" "$work/bad" --bucket b --restore --local --persist-to "$work/never-persist") >/dev/null 2>&1 ||
  fail "seed.sh --restore refused a restore's _/meta/"
[[ -e "$work/wrangler-ran" ]] || fail "seed.sh --restore didn't copy a restore's _/meta/"
rm -f "$work/wrangler-ran"
echo "check-catalogue: a seed with an object of the service's own is refused before anything is written"
seeded="$(cd "$work" && "$here/seed/seed.sh" "$work/reg" --bucket registry-store-store --local --persist-to "$work/persist" 2>&1 | tail -1)"
[[ "$seeded" == *backfill* ]] || fail "seed.sh doesn't say to run the backfill: $seeded"

"$bynk" dev "$here" --ready-json "$work/ready.json" -- \
  --persist-to "$work/persist" --test-scheduled \
  --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
  --var "REGISTRY_SIGNING_PUBLIC:$public" \
  --var "REGISTRY_TOKENS:$tokens" \
  >"$work/dev.log" 2>&1 &
dev_pid=$!
for _ in $(seq 1 120); do
  [[ -s "$work/ready.json" ]] && break
  kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
  sleep 1
done
[[ -s "$work/ready.json" ]] || fail "bynk dev never became ready"
url="$(grep -o 'http://[^"]*' "$work/ready.json" | sed -n 1p)"
tick() { curl -s -o /dev/null "$url/__scheduled?cron=*+*+*+*+*"; }
document() { curl -s "$url/_/catalogue.json"; }
field() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"; }

# 2. Before anything: no catalogue, and nothing to serve it from.
[[ "$(status "$url/_/catalogue.json")" == 404 ]] || fail "the catalogue is served before it exists"
[[ "$(header cache-control "$url/_/catalogue.json")" == no-store ]] || fail "the catalogue's 404 can be stored"
st="$(curl -s "$url/_/status/catalogue")"
[[ "$(field "$st" rows)" == 0 && "$(field "$st" ceiling)" == 1000 && "$(field "$st" inSync)" == False ]] || fail "the empty catalogue's status is wrong: $st"
[[ "$(header cache-control "$url/_/status/catalogue")" == no-store ]] || fail "/_/status/catalogue can be stored"

# 3. A publish with the real client writes a row, but the catalogue isn't
# ready, so the document stays 404 however often the tick runs.
routing() { printf '[registries.first-party]\nindex = "%s/"\norganisations = ["%s"]\nkey = "%s"\n' "$url" "$org" "$root"; }
pkg="$work/client/greeting"
mkdir -p "$pkg/src"
publish() { # publish <version> [<repository>]
  printf '[package]\nname = "%s/greeting"\nversion = "%s"\ndescription = "Says <b>hello</b> %s"\nlicense = "MIT"\nrepository = "%s"\n\n%s\n' \
    "$org" "$1" "$1" "${2:-https://example.com/greeting}" "$(routing)" >"$pkg/bynk.toml"
  printf 'commons greeting\n\nfn greet(name: String) -> String {\n  "hello \\(name) %s"\n}\n' "$1" >"$pkg/src/greeting.bynk"
  (cd "$pkg" && BYNK_REGISTRY_FIRST_PARTY_TOKEN="$full" "$bynk" publish) >/dev/null 2>&1 || fail "bynk publish $1 failed"
}
publish 0.1.0
tick; tick
[[ "$(status "$url/_/catalogue.json")" == 404 ]] || fail "the catalogue is served before the backfill"
st="$(curl -s "$url/_/status/catalogue")"
[[ "$(field "$st" rows)" == 1 ]] || fail "a publish didn't write a row: $st"
echo "check-catalogue: a publish wrote a row, and the catalogue is 404 until the backfill"

# 4. The backfill: refused without an operator token that can operate, refused
# for a bad position, then run to the end.
backfill="/_/operator/catalogue/backfill"
start='{"phase":"packages","cursor":"","offset":0,"failures":0}'
post() { # post <token|-> <json>: the status
  local auth=()
  [[ "$1" != "-" ]] && auth=(-H "authorization: Bearer $1")
  curl -s -o "$work/body" -w '%{http_code}' -X POST "${auth[@]}" -H 'content-type: application/json' --data "$2" "$url$backfill"
}
[[ "$(post - "$start")" == 401 ]] || fail "a backfill with no token isn't 401"
[[ "$(post "$full" "$start")" == 403 ]] || fail "a backfill with a publish token isn't 403"
[[ "$(post "$operator" '{"phase":"nonsense","cursor":"","offset":0,"failures":0}')" == 400 ]] || fail "a bad phase isn't 400"
[[ "$(post "$operator" '{"phase":"packages","cursor":"","offset":-1,"failures":0}')" == 400 ]] || fail "a negative offset isn't 400"
[[ "$(status "$url/_/catalogue.json")" == 404 ]] || fail "a refused backfill made the catalogue servable"
position="$start"
for _ in $(seq 1 10); do
  [[ "$(post "$operator" "$position")" == 200 ]] || fail "the backfill failed: $(cat "$work/body")"
  answer="$(cat "$work/body")"
  [[ "$(field "$answer" done)" == True ]] && break
  position="$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["next"]))' "$answer")"
done
[[ "$(field "$answer" done)" == True && "$(field "$answer" ready)" == True && "$(field "$answer" failures)" == 0 ]] ||
  fail "the backfill didn't finish ready: $answer"
doc="$(document)"
python3 - "$doc" <<'PY' || fail "the document after the backfill is wrong: $doc"
import json, sys
d = json.loads(sys.argv[1])
assert d["version"] == 1 and d["count"] == 1 and d["next"] is None, d
assert isinstance(d["generated"], int), d
# The entry repeats the latest version's publish time (#31): precise, since the
# package passed through its agent, and anonymous until the publisher is recorded.
pub = d["packages"][0].pop("published")
# The publish used an operator token from `REGISTRY_TOKENS`: the row says so, and says nothing more.
assert isinstance(pub["at"], int) and pub["at"] > 0 and "approximate" not in pub and pub["by"] == {"kind": "operator"}, pub
assert d["packages"] == [{"name": "conformance-fixture/greeting", "latest": "0.1.0", "versions": 1,
                          "yanked": 0, "withdrawn": 0, "allYanked": False,
                          "description": "Says <b>hello</b> 0.1.0", "license": "MIT",
                          "repository": "https://example.com/greeting"}], d
PY
echo "check-catalogue: the backfill made the document servable: $doc"

# 5. The edge's headers: cached 60 seconds, a weak tag revalidated, the same
# bytes for everyone, and any origin may read it.
[[ "$(header cache-control "$url/_/catalogue.json")" == "public, max-age=60" ]] || fail "the catalogue isn't public, max-age=60"
[[ "$(header content-type "$url/_/catalogue.json")" == application/json* ]] || fail "the catalogue isn't JSON"
tag="$(header etag "$url/_/catalogue.json")"
[[ -n "$tag" ]] || fail "the catalogue has no etag"
[[ "$(status "$url/_/catalogue.json" -H "if-none-match: $tag")" == 304 ]] || fail "the catalogue doesn't answer 304 to its own etag"
[[ "$(curl -s -H "authorization: Bearer $full" "$url/_/catalogue.json")" == "$(document)" ]] || fail "the catalogue differs with a token"
[[ "$(header access-control-allow-origin -H 'origin: https://any-page.example' "$url/_/catalogue.json")" == "*" ]] || fail "the catalogue doesn't grant \`*\`"
[[ "$(header cache-control "$url/_/status/catalogue")" == no-store ]] || fail "the status can be stored"
echo "check-catalogue: public, max-age=60, a revalidating tag, the same bytes with and without a token, any origin"

# 5b. The publish records (#31): `/_/meta/<org>/<package>` is cached the same
# way, the same bytes for everyone, any origin may read it, and nothing else
# under `_/meta/` is served. It carries the version's time and its publisher: an
# operator token's, from the token, and never a digest of it.
meta="/_/meta/$org/greeting"
[[ "$(status "$url$meta")" == 200 ]] || fail "$meta isn't served"
[[ "$(header cache-control "$url$meta")" == "public, max-age=60" ]] || fail "$meta isn't public, max-age=60"
[[ "$(header content-type "$url$meta")" == application/json* ]] || fail "$meta isn't JSON"
mtag="$(header etag "$url$meta")"
[[ -n "$mtag" && "$(status "$url$meta" -H "if-none-match: $mtag")" == 304 ]] || fail "$meta doesn't revalidate"
[[ "$(curl -s -H "authorization: Bearer $full" "$url$meta")" == "$(curl -s "$url$meta")" ]] || fail "$meta differs with a token"
[[ "$(header access-control-allow-origin -H 'origin: https://any-page.example' "$url$meta")" == "*" ]] || fail "$meta doesn't grant \`*\`"
python3 - "$(curl -s "$url$meta")" "$full" "$operator" <<'PY' || fail "$meta is wrong: $(curl -s "$url$meta")"
import hashlib, json, sys
text = sys.argv[1]
m = json.loads(text)
assert m["v"] == 1 and list(m["versions"]) == ["0.1.0"], m
v = m["versions"]["0.1.0"]
assert isinstance(v["at"], int) and v["at"] > 0 and v["approximate"] is False and v["by"] == {"kind": "operator"}, v
assert v["yankedAt"] is None and v["withdrawnAt"] is None, v
assert (v["description"], v["license"], v["repository"]) == ("Says <b>hello</b> 0.1.0", "MIT", "https://example.com/greeting"), v
# No token, and no digest of one, is anywhere in what is served.
for token in sys.argv[2:]:
    assert token not in text and hashlib.sha256(token.encode()).hexdigest() not in text, text
PY
for path in _/meta/_/greeting _/meta/Conformance-Fixture/greeting "_/meta/$org/nothing-here" _/meta/ "_/meta/$org" "_/meta/$org/greeting/extra"; do
  [[ "$(status "$url/$path")" == 404 ]] || fail "/$path is served"
  [[ "$(header cache-control "$url/$path")" == no-store ]] || fail "/$path's 404 can be stored"
done
echo "check-catalogue: $meta is public, max-age=60, revalidating, the same for everyone, and holds a time and the operator, and no token"

# 6. Nothing else under the catalogue's prefixes is served, whatever is asked.
for path in _/catalogue/conformance-fixture/greeting _/catalogue/_ready _/catalogue/_blocked/evil _/served/catalogue.json _/served/catalogue.1.json _/catalogue/ _/served/; do
  [[ "$(status "$url/$path")" == 404 ]] || fail "/$path is served"
  [[ "$(header cache-control "$url/$path")" == no-store ]] || fail "/$path's 404 can be stored"
done
echo "check-catalogue: no row, marker or served object is reachable by its key"

# 7. A later publish reaches the document on the next tick; a yank and an
# un-yank reach it at once, with no tick in between.
# Its repository isn't an `https` URL: the publish stands, and it isn't stored.
publish 0.2.0 'javascript:alert(1)'
tick
doc="$(document)"
python3 - "$doc" <<'PY' || fail "a publish after the backfill isn't in the document: $doc"
import json, sys
p = json.loads(sys.argv[1])["packages"][0]
assert p["versions"] == 2 and p["latest"] == "0.2.0", p
assert p["description"] == "Says <b>hello</b> 0.2.0" and p["license"] == "MIT" and "repository" not in p, p
PY
yank() { curl -s -o /dev/null -w '%{http_code}' -X POST -H "authorization: Bearer $full" "$url/_/api/$org/greeting/$1/$2"; }
[[ "$(yank 0.2.0 yank)" == 200 ]] || fail "yank failed"
# The yank's time is in the meta object on the next read (the yank purged it).
metafield() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])["versions"][sys.argv[2]][sys.argv[3]])' "$(curl -s "$url/_/meta/$org/greeting")" "$1" "$2"; }
[[ "$(metafield 0.2.0 yankedAt)" =~ ^[0-9]+$ ]] || fail "the yank's time isn't in the meta object"
[[ "$(metafield 0.1.0 yankedAt)" == None ]] || fail "a yank of one version recorded a time for another"
python3 - "$(document)" <<'PY' || fail "a yank isn't in the document on the next read"
import json, sys
p = json.loads(sys.argv[1])["packages"][0]
assert p["yanked"] == 1 and p["latest"] == "0.1.0" and not p["allYanked"], p
assert p["description"] == "Says <b>hello</b> 0.1.0", p  # the latest version's own words
PY
[[ "$(yank 0.2.0 unyank)" == 200 ]] || fail "unyank failed"
[[ "$(metafield 0.2.0 yankedAt)" == None ]] || fail "an un-yank left its yank's time in the meta object"
python3 - "$(document)" <<'PY' || fail "an un-yank isn't in the document on the next read"
import json, sys
p = json.loads(sys.argv[1])["packages"][0]
assert p["yanked"] == 0 and p["latest"] == "0.2.0", p
PY
st="$(curl -s "$url/_/status/catalogue")"
[[ "$(field "$st" inSync)" == True && "$(field "$st" rows)" == 1 ]] || fail "the status says the document is stale: $st"
# A second tick with nothing changed leaves the same document.
before="$(document)"; tick; [[ "$(document)" == "$before" ]] || fail "a tick with nothing new rewrote the document"
echo "check-catalogue: a publish reaches the document on the next tick, a yank and an un-yank on the next read"

# 8. A block and an unblock: the organisation is restored (claims are the
# operator's for now), then an operator blocks it, which takes its package out
# of the document at once, and unblocks it, which puts it back. A refused block
# (no token, or a publish token) changes nothing.
count() { python3 -c 'import json,sys; print(json.loads(sys.argv[1])["count"])' "$(document)"; }
state="{\"name\":\"$org\",\"owner\":{\"id\":1,\"login\":\"ann\"},\"members\":[{\"id\":1,\"login\":\"ann\"}],\"blocked\":false,\"trusted\":[]}"
[[ "$(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $operator" -H 'content-type: application/json' --data "$state" "$url/_/operator/orgs/$org")" == 201 ]] || fail "the restore of $org failed"
block() { curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer ${2:-$operator}" -H 'content-type: application/json' --data "{\"blocked\":$1}" "$url/_/account/orgs/$org/blocked"; }
[[ "$(block true "$full")" == 401 ]] || fail "a publish token blocked the organisation"
[[ "$(status -X PUT -H 'content-type: application/json' --data '{"blocked":true}' "$url/_/account/orgs/$org/blocked")" == 401 ]] || fail "a block with no token wasn't refused"
[[ "$(count)" == 1 ]] || fail "a refused block changed the document"
[[ "$(block true)" == 200 ]] || fail "the block failed"
[[ "$(count)" == 0 ]] || fail "a block isn't in the document on the next read: $(document)"
[[ "$(block true)" == 200 && "$(count)" == 0 ]] || fail "a repeat of the block failed"
[[ "$(block false)" == 200 ]] || fail "the unblock failed"
[[ "$(count)" == 1 ]] || fail "an unblock isn't in the document on the next read: $(document)"
echo "check-catalogue: a block and an unblock are each in the document on the next read, and a refused block changes nothing"

# 9. A takedown: a version withdrawn is counted at once, and the answer says the
# catalogue was rebuilt; the last version withdrawn takes the package out of the
# document; and a repeat is still 409.
withdraw() { curl -s -o "$work/withdrawn" -w '%{http_code}' -X POST -H "authorization: Bearer $operator" -H 'content-type: application/json' --data '{"reason":"check-catalogue takedown"}' "$url/_/operator/withdraw/$org/greeting/$1"; }
[[ "$(withdraw 0.1.0)" == 200 ]] || fail "the takedown of 0.1.0 failed: $(cat "$work/withdrawn")"
[[ "$(field "$(cat "$work/withdrawn")" catalogue)" == rebuilt ]] || fail "the takedown didn't say rebuilt: $(cat "$work/withdrawn")"
python3 - "$(document)" <<'PY' || fail "a takedown isn't in the document on the next read"
import json, sys
p = json.loads(sys.argv[1])["packages"][0]
assert p["withdrawn"] == 1 and p["yanked"] == 1 and p["latest"] == "0.2.0", p
PY
[[ "$(metafield 0.1.0 withdrawnAt)" =~ ^[0-9]+$ && "$(metafield 0.1.0 yankedAt)" =~ ^[0-9]+$ ]] || fail "a takedown's time isn't in the meta object"
[[ "$(curl -s "$url/_/meta/$org/greeting")" != *"hello</b> 0.1.0"* ]] || fail "a takedown left the version's description in the meta object"
[[ "$(withdraw 0.2.0)" == 200 ]] || fail "the takedown of 0.2.0 failed"
[[ "$(count)" == 0 ]] || fail "a package with every version withdrawn is still listed: $(document)"
[[ "$(withdraw 0.2.0)" == 409 ]] || fail "a repeat of a takedown isn't 409"
log="$(curl -s -H "authorization: Bearer $operator" "$url/_/operator/takedowns")"
python3 - "$log" <<'PY' || fail "the takedown log doesn't carry the catalogue: $log"
import json, sys
t = json.loads(sys.argv[1])["takedowns"]
assert [r["catalogue"] for r in t] == ["rebuilt", "rebuilt"], t
PY
echo "check-catalogue: a takedown is in the document on the next read, the answer and the log say rebuilt, and a repeat is 409"
