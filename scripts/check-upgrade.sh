#!/usr/bin/env bash
# Stored state survives an upgrade, end to end: serve an older tree of this
# service (by default `origin/main`) under `bynk dev`, have it write accounts,
# tokens, a trusted publisher and an exchange into a persisted local state,
# then serve this tree on the same state and check that its `migrate from`
# steps read all of it: the session still signs in, the organisation lists the
# same members, tokens and publisher, a token still publishes, a revoke still
# revokes, a token exchanged before the upgrade isn't exchanged again after
# it, and the publisher still exchanges.
#
#   BYNK=<path to bynk> scripts/check-upgrade.sh [<git ref of the older tree>]
#
# Needs the admission module (scripts/admission-module.sh), git, curl, node
# (for scripts/fake-oidc.mjs) and python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
base="${1:-origin/main}"
work="$(mktemp -d)"
cleanup() {
  kill "${dev_pid:-}" "${fake_pid:-}" "${oidc_pid:-}" 2>/dev/null || true
  wait "${dev_pid:-}" "${fake_pid:-}" "${oidc_pid:-}" 2>/dev/null || true
  git -C "$here" worktree remove --force "$work/old" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
export BYNK_HOME="$work/home"
org=upgrade-fixture

[[ -f "$here/src/registry/bynk_registry_core.wasm" ]] || {
  echo "the admission module isn't built: run scripts/admission-module.sh" >&2
  exit 1
}

fail() {
  echo "check-upgrade: $*" >&2
  echo "--- bynk dev log ---" >&2
  tail -60 "$work/dev.log" >&2 || true
  exit 1
}
field() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"
}

# 1. The older tree, beside this one, with the same admission module.
git -C "$here" worktree add --detach "$work/old" "$base" >/dev/null 2>&1 || fail "can't check out $base"
cp "$here/src/registry/bynk_registry_core.wasm" "$work/old/src/registry/"

# 2. A fake GitHub and a fake OIDC issuer, on free ports, for both serves.
python3 "$here/scripts/fake-github.py" "$work/fake.port" &
fake_pid=$!
node "$here/scripts/fake-oidc.mjs" "$work/oidc.port" &
oidc_pid=$!
for _ in $(seq 1 50); do [[ -s "$work/fake.port" && -s "$work/oidc.port" ]] && break; sleep 0.1; done
github="http://127.0.0.1:$(cat "$work/fake.port")"
issuer="http://127.0.0.1:$(cat "$work/oidc.port")"

root="$("$bynk" registry init "$work/reg" --id bynk-fixture --key-out "$work/root.key" | grep -o 'ed25519:[^"]*')"
public="$("$bynk" registry delegate "$work/reg" --key "$work/root.key" --delegate-out "$work/online.key" 2>&1 | grep -o 'ed25519:[A-Za-z0-9+/=]*' | head -1)"
python3 - "$work/reg/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["api"] = "api"
open(p, "w").write(json.dumps(c, indent=2) + "\n")
PY
persist="$work/persist"
(cd "$work" && "$here/seed/seed.sh" "$work/reg" --bucket registry-store-store --local --persist-to "$persist")

# `serve <tree>`: serve a tree on the shared state until `stop`.
serve() {
  rm -f "$work/ready.json"
  "$bynk" dev "$1" --ready-json "$work/ready.json" -- \
    --persist-to "$persist" \
    --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
    --var "REGISTRY_SIGNING_PUBLIC:$public" \
    --var "REGISTRY_TOKENS:[]" \
    --var "GITHUB_CLIENT_ID:fake-client" \
    --var "GITHUB_BASE:$github" \
    --var "GITHUB_API_BASE:$github" \
    --var "REGISTRY_OIDC_TRUST:{\"issuer\":\"$issuer\",\"jwks\":\"$issuer/jwks\",\"audience\":\"bynk-registry\"}" \
    >"$work/dev.log" 2>&1 &
  dev_pid=$!
  for _ in $(seq 1 120); do
    [[ -s "$work/ready.json" ]] && break
    kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
    sleep 1
  done
  [[ -s "$work/ready.json" ]] || fail "bynk dev never became ready on $1"
  url="$(grep -o 'http://[^"]*' "$work/ready.json" | head -1)"
}
stop() {
  kill "$dev_pid" 2>/dev/null || true
  wait "$dev_pid" 2>/dev/null || true
  dev_pid=
}

call() { # call <method> <path> <token|-> [json]: the status, then the body
  local auth=()
  [[ "$3" != "-" ]] && auth=(-H "authorization: Bearer $3")
  if [[ $# -ge 4 ]]; then
    curl -s -o "$work/body" -w '%{http_code}' -X "$1" "${auth[@]}" -H 'content-type: application/json' --data "$4" "$url$2"
  else
    curl -s -o "$work/body" -w '%{http_code}' -X "$1" "${auth[@]}" "$url$2"
  fi
  echo
  cat "$work/body"
}
expect() { # expect <status> <method> <path> <token> [json]
  local want="$1"; shift
  local got; got="$(call "$@")"
  [[ "$(head -1 <<<"$got")" == "$want" ]] || fail "$2 $3: expected $want, got $got"
  tail -n +2 <<<"$got"
}
sign_in() {
  local started poll answer
  started="$(expect 200 POST /account/login -)"
  poll="$(field "$started" poll)"
  expect 400 POST /account/login/poll - "{\"poll\":\"$poll\"}" >/dev/null
  answer="$(expect 200 POST /account/login/poll - "{\"poll\":\"$poll\"}")"
  field "$answer" token
}
# A GitHub Actions token from the fake issuer for the fixture's workflow.
oidc() { # oidc <jti>
  curl -s -X POST -H 'content-type: application/json' --data \
    "{\"sub\":\"repo:conformance-fixture/widgets:environment:release\",\"repository\":\"conformance-fixture/widgets\",\"repository_id\":\"777\",\"job_workflow_ref\":\"conformance-fixture/widgets/.github/workflows/release.yml@refs/tags/v1\",\"environment\":\"release\",\"ref\":\"refs/tags/v1\",\"jti\":\"$1\"}" \
    "$issuer/token"
}
publishes() { # publishes <token>: the status of a junk upload with it
  curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $1" \
    -H 'content-type: application/vnd.bynk.tree-v1' --data-binary x "$url/api/$org/probe/0.0.1"
}

# 3. The older tree writes the state.
serve "$work/old"
ann="$(sign_in)"
bob="$(sign_in)"
expect 201 POST "/account/orgs/$org" "$ann" '{"block":false}' >/dev/null
expect 200 PUT "/account/orgs/$org/members/bob" "$ann" >/dev/null
kept="$(field "$(expect 201 POST "/account/orgs/$org/tokens" "$bob" '{"can":["publish"],"days":7,"note":"kept"}')" token)"
gone="$(field "$(expect 201 POST "/account/orgs/$org/tokens" "$ann" '{"can":["publish"],"days":7,"note":"gone"}')" token)"
expect 201 POST "/account/orgs/$org/trusted" "$ann" \
  '{"repository":"conformance-fixture/widgets","workflow":".github/workflows/release.yml","environment":"release","can":["publish"]}' >/dev/null
expect 201 POST /account/trusted/exchange "$(oidc upgrade-j1)" "{\"org\":\"$org\"}" >/dev/null
before="$(expect 200 GET "/account/orgs/$org" "$ann")"
stop
echo "check-upgrade: $base wrote a session, an organisation, tokens and a trusted publisher, and exchanged through it"

# 4. This tree reads it.
serve "$here"
after="$(expect 200 GET "/account/orgs/$org" "$ann")"
python3 - "$before" "$after" <<'PY' || fail "the organisation changed across the upgrade: $before -> $after"
import json, sys
b, a = (json.loads(x) for x in sys.argv[1:3])
key = lambda v: (v["owner"], v["members"], v["blocked"],
                 sorted((t["id"], t["note"], t["expiresAt"]) for t in v["tokens"]),
                 sorted(p["id"] for p in v["trusted"]))
assert key(b) == key(a), (key(b), key(a))
PY
[[ "$(publishes "$kept")" == 400 ]] || fail "a token minted before the upgrade isn't accepted after it"
gone_id="$(python3 -c 'import json,sys; print([t["id"] for t in json.loads(sys.argv[1])["tokens"] if t["note"] == "gone"][0])' "$after")"
expect 200 DELETE "/account/orgs/$org/tokens/$gone_id" "$ann" >/dev/null
[[ "$(publishes "$gone")" == 401 ]] || fail "a token revoked after the upgrade still publishes"
expect 403 POST /account/trusted/exchange "$(oidc upgrade-j1)" "{\"org\":\"$org\"}" >/dev/null
expect 201 POST /account/trusted/exchange "$(oidc upgrade-j2)" "{\"org\":\"$org\"}" >/dev/null
echo "check-upgrade: this tree reads it all: the session, the organisation, a live token, a revoke, the publisher, a spent token"
