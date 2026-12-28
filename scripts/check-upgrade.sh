#!/usr/bin/env bash
# Stored state survives an upgrade, end to end: serve an older tree of this
# service (by default `origin/main`) under `bynk dev`, have it write accounts,
# tokens, a trusted publisher and an exchange into a persisted local state,
# then serve this tree on the same state and check that its `migrate from`
# steps read all of it: the session still signs in, the organisation lists the
# same members, tokens and publisher, a token still publishes, a revoke still
# revokes, a token exchanged before the upgrade isn't exchanged again after
# it, and the publisher still exchanges. Bound claims (design
# 2026-12-13-github-claims.md, S1) arrive here: the older tree's organisations
# (claimed, blocked, with members and tokens) read as unbound and still
# publish, a person's claim of their own login then works, and an export the
# older tree wrote restores. The lifecycle (S3) then runs on that state: the
# sweep's cron, `verify`, and an operator's bind of an older organisation.
#
# The older tree may predate the `/_/` routes (#49). Each tree is driven on the
# routes it declares (`$route`: empty before, `/_` after), and when the older
# tree is the old layout, the check also states and proves what an upgrade does
# to the archives it stored under `dl/`: nothing. The upgrade doesn't move them,
# so this tree doesn't serve them, at `dl/` or at `_/dl/`. They stay in the
# bucket, orphaned, until an operator copies them to `_/dl/` (README, "Moving an
# existing registry": `go-live.sh` adds a probe package to production, so
# production has one if it has run). There is no migration on purpose; the
# check keeps that honest, and fails if it ever changes silently. It then makes
# that copy, as the operator does, and goes on from there.
#
# The publish records (#31), and the publisher (S4), are new state: `PackageIndex` gains `published`,
# which the schema lock classifies as additive, so nothing is migrated. The older
# tree recorded no time and no publisher, and this tree reads its lines and serves
# `/_/meta/` for them approximately and anonymously after the backfill (the
# archive's upload time, no publisher, none at all for a withdrawn version).
#
# What a manifest says of its package (#32) is a new field of those records, so
# `PackageIndex` has a `migrate from 2` step: an older record reads here with
# nothing known, and the backfill reads the description, licence and repository
# from each archive still stored.
#
# The package catalogue (#30) is derived, so it is not migrated either: the older
# tree publishes two versions of a package, yanks one, and blocks a second
# organisation that holds a package; this tree then has no catalogue (404) until
# the backfill, which lists the package with the right counts, leaves the blocked
# organisation's out, and gives the same document when repeated; a publish after
# the upgrade reaches the document on the next minute tick.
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
read -r -a wrangler <<< "${WRANGLER:-wrangler}"
org=upgrade-fixture
held_org=upgrade-held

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
public="$("$bynk" registry delegate "$work/reg" --key "$work/root.key" --delegate-out "$work/online.key" 2>&1 | grep -o 'ed25519:[A-Za-z0-9+/=]*' | sed -n 1p)"
python3 - "$work/reg/config.json" <<'PY'
import json, sys
p = sys.argv[1]
c = json.load(open(p))
c["dl"] = "_/dl"
c["api"] = "_/api"
open(p, "w").write(json.dumps(c, indent=2) + "\n")
PY
# An operator token that can `operate` (the people's index rebuild, the catalogue's
# backfill) and `withdraw` (the takedown, whose log this tree must read).
operator="bynk_$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
operator_table="$(python3 -c 'import hashlib,json,sys; print(json.dumps([{"sha256": hashlib.sha256(sys.argv[1].encode()).hexdigest(), "organisations": [], "can": ["operate", "withdraw"]}]))' "$operator")"
persist="$work/persist"
(cd "$work" && "$here/seed/seed.sh" "$work/reg" --bucket registry-store-store --local --persist-to "$persist")

# The web sign-in's secrets (#35), for the trees that read them: the client
# secret, and two 32-byte base64url keys.
client_secret="upgrade-$(python3 -c 'import secrets; print(secrets.token_hex(12))')"
web_key="$(python3 -c 'import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode())')"
login_key="$(python3 -c 'import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode())')"

# `serve <tree>`: serve a tree on the shared state until `stop`.
serve() {
  rm -f "$work/ready.json"
  "$bynk" dev "$1" --ready-json "$work/ready.json" -- \
    --persist-to "$persist" --test-scheduled \
    --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
    --var "REGISTRY_SIGNING_PUBLIC:$public" \
    --var "REGISTRY_TOKENS:$operator_table" \
    --var "GITHUB_CLIENT_ID:fake-client" \
    --var "GITHUB_BASE:$github" \
    --var "GITHUB_API_BASE:$github" \
    --var "GITHUB_CLIENT_SECRET:$client_secret" \
    --var "WEB_SESSION_KEY:$web_key" \
    --var "LOGIN_STATE_KEY:$login_key" \
    --var "REGISTRY_OIDC_TRUST:{\"issuer\":\"$issuer\",\"jwks\":\"$issuer/jwks\",\"audience\":\"bynk-registry\"}" \
    >"$work/dev.log" 2>&1 &
  dev_pid=$!
  # The routes this tree declares: `/_/account` and so on, or the old root.
  if grep -q '"/_/account/login"' "$1/src/registry/store/accounts.bynk"; then route=/_; else route=; fi
  # The operator and status routes moved with them, from `/_operator` and `/_status`.
  if [[ -n "$route" ]]; then operator_route=/_/operator status_route=/_/status
  else operator_route=/_operator status_route=/_status; fi
  for _ in $(seq 1 120); do
    [[ -s "$work/ready.json" ]] && break
    kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
    sleep 1
  done
  [[ -s "$work/ready.json" ]] || fail "bynk dev never became ready on $1"
  url="$(grep -o 'http://[^"]*' "$work/ready.json" | sed -n 1p)"
}
stop() {
  kill "$dev_pid" 2>/dev/null || true
  wait "$dev_pid" 2>/dev/null || true
  dev_pid=
}

# `CALL_IP`, when set, is the client address the request claims: the account
# limit is 60 a minute per address, and the checks of the index have their own.
call() { # call <method> <path> <token|-> [json]: the status, then the body
  local auth=()
  [[ "$3" != "-" ]] && auth=(-H "authorization: Bearer $3")
  [[ -n "${CALL_IP:-}" ]] && auth+=(-H "cf-connecting-ip: $CALL_IP")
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
  started="$(expect 200 POST $route/account/login -)"
  poll="$(field "$started" poll)"
  expect 400 POST $route/account/login/poll - "{\"poll\":\"$poll\"}" >/dev/null
  answer="$(expect 200 POST $route/account/login/poll - "{\"poll\":\"$poll\"}")"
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
    -H 'content-type: application/vnd.bynk.tree-v1' --data-binary x "$url$route/api/$org/probe/0.0.1"
}

# What every package here says of itself (#32).
about=$'\ndescription = "Probes the registry"\nlicense = "MIT"\nrepository = "https://example.com/probe"\n'
# A real archive for `$org/probe` 0.1.0, packed in a scratch registry.
mkdir -p "$work/probe/src"
printf '[package]\nname = "%s/probe"\nversion = "0.1.0"%s' "$org" "$about" >"$work/probe/bynk.toml"
printf 'commons probe\n\nfn value() -> String {\n  "upgrade"\n}\n' >"$work/probe/src/probe.bynk"
"$bynk" registry init "$work/pack" --id scratch --key-out "$work/pack.key" >/dev/null 2>&1
"$bynk" registry add "$work/pack" "$work/probe" --key "$work/pack.key" >/dev/null 2>&1 || fail "couldn't pack $org/probe"
archive="$(find "$work/pack" -path '*/sha256/*' -type f | sed -n 1p)"
hex="$(basename "$archive")"
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
# `pack <org> <version>`: a real archive for `<org>/probe`, its path on stdout.
pack() {
  local dir="$work/pack-$1-$2"
  mkdir -p "$dir/pkg/src"
  printf '[package]\nname = "%s/probe"\nversion = "%s"%s' "$1" "$2" "$about" >"$dir/pkg/bynk.toml"
  printf 'commons probe\n\nfn value() -> String {\n  "upgrade %s"\n}\n' "$2" >"$dir/pkg/src/probe.bynk"
  "$bynk" registry init "$dir/reg" --id scratch --key-out "$dir/key" >/dev/null 2>&1
  "$bynk" registry add "$dir/reg" "$dir/pkg" --key "$dir/key" >/dev/null 2>&1 || fail "couldn't pack $1/probe $2"
  find "$dir/reg" -path '*/sha256/*' -type f | sed -n 1p
}
put_version() { # put_version <token> <org> <version>: publish a real archive, expecting 201
  local got
  got="$(curl -s -o "$work/body" -w '%{http_code}' -X PUT -H "authorization: Bearer $1" -H 'content-type: application/vnd.bynk.tree-v1' --data-binary "@$(pack "$2" "$3")" "$url$route/api/$2/probe/$3")"
  [[ "$got" == 201 ]] || fail "publishing $2/probe $3 gave $got: $(cat "$work/body")"
}

# 3. The older tree writes the state.
serve "$work/old"
ann="$(sign_in)"
bob="$(sign_in)"
expect 201 POST "$route/account/orgs/$org" "$operator" '{"block":false,"owner":"ann"}' >/dev/null
expect 200 PUT "$route/account/orgs/$org/members/bob" "$ann" >/dev/null
kept="$(field "$(expect 201 POST "$route/account/orgs/$org/tokens" "$bob" '{"can":["publish"],"days":7,"note":"kept"}')" token)"
gone="$(field "$(expect 201 POST "$route/account/orgs/$org/tokens" "$ann" '{"can":["publish"],"days":7,"note":"gone"}')" token)"
expect 201 POST "$route/account/orgs/$org/trusted" "$ann" \
  '{"repository":"conformance-fixture/widgets","workflow":".github/workflows/release.yml","environment":"release","can":["publish"]}' >/dev/null
expect 201 POST $route/account/trusted/exchange "$(oidc upgrade-j1)" "{\"org\":\"$org\"}" >/dev/null
before="$(expect 200 GET "$route/account/orgs/$org" "$ann")"
# A blocked organisation too, with a member and a token of their own.
expect 201 POST "$route/account/orgs/$held_org" "$operator" '{"block":true,"owner":"ann"}' >/dev/null
expect 200 PUT "$route/account/orgs/$held_org/members/bob" "$ann" >/dev/null
held_token="$(field "$(expect 201 POST "$route/account/orgs/$held_org/tokens" "$bob" '{"can":["publish"],"days":7,"note":"held"}')" token)"
held_before="$(expect 200 GET "$route/account/orgs/$held_org" "$ann")"
# ... and an archive, stored where that tree keeps archives.
[[ "$(curl -s -o "$work/body" -w '%{http_code}' -X PUT -H "authorization: Bearer $kept" -H 'content-type: application/vnd.bynk.tree-v1' --data-binary "@$archive" "$url$route/api/$org/probe/0.1.0")" == 201 ]] ||
  fail "$base didn't take the archive: $(cat "$work/body")"
old_route="$route"
if [[ -z "$old_route" ]]; then
  [[ "$(code "$url/dl/sha256/$hex")" == 200 ]] || fail "$base doesn't serve its own archive at /dl/sha256/<hex>"
else
  [[ "$(code "$url/_/dl/sha256/$hex")" == 200 ]] || fail "$base doesn't serve its own archive at /_/dl/sha256/<hex>"
fi
# ... a second version of that package, one of the two yanked, and a second
# organisation that holds a package and is then blocked (#30).
borg=blocked-fixture
put_version "$kept" "$org" 0.2.0
yanker="$(field "$(expect 201 POST "$route/account/orgs/$org/tokens" "$ann" '{"can":["yank"],"days":7,"note":"yanker"}')" token)"
expect 200 POST "$route/api/$org/probe/0.1.0/yank" "$yanker" >/dev/null
expect 201 POST "$route/account/orgs/$borg" "$operator" '{"block":false,"owner":"ann"}' >/dev/null
bkept="$(field "$(expect 201 POST "$route/account/orgs/$borg/tokens" "$ann" '{"can":["publish"],"days":7,"note":"b"}')" token)"
put_version "$bkept" "$borg" 0.1.0
expect 200 PUT "$route/account/orgs/$borg/blocked" "$ann" '{"blocked":true}' >/dev/null
# ... and a takedown: a third version of the probe, withdrawn by the older tree,
# which logs it (the log's records have no `catalogue` there). The log is
# stored state like the rest, and this tree must read it (#30, S2).
put_version "$kept" "$org" 0.1.5
expect 200 POST "$operator_route/withdraw/$org/probe/0.1.5" "$operator" '{"reason":"upgrade check takedown"}' >/dev/null
expect 409 POST "$operator_route/withdraw/$org/probe/0.1.5" "$operator" '{"reason":"upgrade check takedown"}' >/dev/null
# The organisation, as the older tree now holds it (the tokens above are part of it).
before="$(expect 200 GET "$route/account/orgs/$org" "$ann")"
# ... and its export, as it writes one: tick the daily pass until it finishes.
for _ in $(seq 1 12); do
  curl -s -o /dev/null "$url/__scheduled?cron=17+*+*+*+*"
  status="$(curl -s "$url$status_route/export")"
  [[ "$(python3 -c 'import json,sys; s=json.loads(sys.argv[1]); print(s["phase"] == "idle" and s["last"].get("kind") != "None")' "$status")" == True ]] && break
done
[[ "$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["phase"])' "$status")" == idle ]] || fail "$base's export didn't finish: $status"
for name in "$org" "$held_org"; do
  "${wrangler[@]}" r2 object get "registry-store-backup/agents/orgs/$name.json" --local --persist-to "$persist" \
    --file "$work/export-$name.json" >/dev/null 2>&1 || fail "$base's export has no state for $name"
done
stop
echo "check-upgrade: $base wrote a session, organisations (one blocked), tokens and a trusted publisher, exchanged through it, and exported them"

# 4. This tree reads it.
serve "$here"
after="$(expect 200 GET "$route/account/orgs/$org" "$ann")"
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
expect 200 DELETE "$route/account/orgs/$org/tokens/$gone_id" "$ann" >/dev/null
[[ "$(publishes "$gone")" == 401 ]] || fail "a token revoked after the upgrade still publishes"
expect 403 POST $route/account/trusted/exchange "$(oidc upgrade-j1)" "{\"org\":\"$org\"}" >/dev/null
expect 201 POST $route/account/trusted/exchange "$(oidc upgrade-j2)" "{\"org\":\"$org\"}" >/dev/null
echo "check-upgrade: this tree reads it all: the session, the organisation, a live token, a revoke, the publisher, a spent token"

# 4c. The web sign-in (#35). `WebAccount` and `WebSessions` are new agents, so
# this tree starts with none (the schema lock records them as additions, not a
# migration), and the accounts, tokens and sessions the older tree wrote are read
# as before: ann, who signed in by the device flow before the upgrade, signs in by
# the web (the fake's first web sign-in is ann), and her cookie names the person her
# old session did, with the organisations the older tree stored. The first renew
# is allowed (nothing stored says otherwise), and her old session still reads.
web_cookie() { # web_cookie: a web sign-in, the session cookie value on stdout
  local started state_cookie location back code state
  started="$(curl -s -D "$work/h" -o /dev/null -H 'cf-connecting-ip: 10.9.9.9' "$url/_/account/login/github")"
  state_cookie="$(tr -d '\r' <"$work/h" | awk -F'[=;]' '!done && tolower($1) == "set-cookie: __host-login" { print $2; done = 1 }')"
  location="$(tr -d '\r' <"$work/h" | awk 'tolower($1) == "location:" { print $2 }')"
  curl -s -D "$work/gh" -o /dev/null "$location"
  back="$(tr -d '\r' <"$work/gh" | awk 'tolower($1) == "location:" { print $2 }')"
  code="$(sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' <<<"$back")"
  state="$(sed -n 's/.*[?&]state=\([^&]*\).*/\1/p' <<<"$back")"
  curl -s -D "$work/h" -o /dev/null -H 'cf-connecting-ip: 10.9.9.9' -H "cookie: __Host-login=$state_cookie" \
    "$url/_/account/login/github/callback?state=$state&code=$code"
  tr -d '\r' <"$work/h" | awk -F'[=;]' '!done && tolower($1) == "set-cookie: __host-session" { print $2; done = 1 }'
}
cookie_call() { # cookie_call <cookie> <method> <path> [curl args…]: status, then body
  local c="$1" m="$2" p="$3"; shift 3
  curl -s -o "$work/body" -w '%{http_code}' -X "$m" -H 'cf-connecting-ip: 10.9.9.9' -H "cookie: __Host-session=$c" "$@" "$url$p"
  echo
  cat "$work/body"
}
beforeme="$(expect 200 GET $route/account/me "$ann")"
beforeorgs="$(expect 200 GET $route/account/orgs "$ann")"
session_cookie="$(web_cookie)"
[[ -n "$session_cookie" ]] || fail "a web sign-in on the upgraded state set no session cookie"
got="$(cookie_call "$session_cookie" GET $route/account/me)"
[[ "$(head -1 <<<"$got")" == 200 ]] || fail "the web session wasn't read after the upgrade: $got"
python3 - "$beforeme" "$(tail -n +2 <<<"$got")" <<'PY' || fail "the web session names another person than the old session: $beforeme / $got"
import json, sys
b, a = (json.loads(x) for x in sys.argv[1:3])
assert (b["id"], b["login"]) == (a["id"], a["login"]), (b, a)
PY
got="$(cookie_call "$session_cookie" GET $route/account/orgs)"
[[ "$(head -1 <<<"$got")" == 200 && "$(tail -n +2 <<<"$got")" == "$beforeorgs" ]] || fail "the web session lists other organisations than the old one: $beforeorgs / $got"
got="$(cookie_call "$session_cookie" POST $route/account/session/renew -H 'origin: https://packages.bynk-lang.dev')"
[[ "$(head -1 <<<"$got")" == 200 && "$(field "$(tail -n +2 <<<"$got")" renewed)" == True ]] || fail "the first renew on empty agents wasn't allowed: $got"
got="$(cookie_call "$session_cookie" DELETE $route/account/session -H 'origin: https://packages.bynk-lang.dev')"
[[ "$(head -1 <<<"$got")" == 204 ]] || fail "the web sign-out failed: $got"
got="$(cookie_call "$session_cookie" GET $route/account/me)"
[[ "$(head -1 <<<"$got")" == 401 ]] || fail "a signed-out web session still read: $got"
expect 200 GET $route/account/me "$ann" >/dev/null
echo "check-upgrade: the web sign-in starts empty on the upgraded state, reads the same person and organisations as the old session, renews and signs out, and the old session still reads"

# The takedown log the older tree wrote reads here, with `catalogue: none` for a
# record that predates it (the migration, `Takedowns` 1 to 2), and a repeat of
# that takedown is still 409: `none` is done, not stale, so nothing is run again.
log="$(expect 200 GET $route/operator/takedowns "$operator")"
python3 - "$log" "$org" <<'PY' || fail "the takedown log across the upgrade is wrong: $log"
import json, sys
t = json.loads(sys.argv[1])["takedowns"]
assert len(t) == 1, t
r = t[0]
assert r["package"] == f"{sys.argv[2]}/probe" and r["version"] == "0.1.5" and r["archive"] == "deleted", r
assert r["catalogue"] == "none", r
PY
expect 409 POST "$route/operator/withdraw/$org/probe/0.1.5" "$operator" '{"reason":"upgrade check takedown"}' >/dev/null
echo "check-upgrade: the older tree's takedown log reads here (catalogue: none), and a repeat of that takedown is still 409"

# 5. The people's index (#34). A tree from before it has no index: this one
# starts empty, the rebuild fills it, and a repeat changes nothing. A tree that
# already keeps it (the base branch, once it has landed) wrote it as it went, so
# the same rebuild leaves it as it was.
rebuild_path=/_/operator/memberships/rebuild
listing() { # listing <token>: `name:role,…` of `GET /_/account/orgs`
  python3 -c 'import json,sys; print(",".join("%s:%s" % (o["name"], o["role"]) for o in json.loads(sys.argv[1])["orgs"]))' "$(expect 200 GET $route/account/orgs "$1")"
}
rebuild() { # rebuild: every batch, from the first; prints the entries written
  local offset=0 total=0 answer
  while :; do
    answer="$(expect 200 POST "$rebuild_path" "$operator" "{\"offset\":$offset}")"
    total=$((total + $(field "$answer" entries)))
    [[ "$(field "$answer" done)" == True ]] && break
    offset="$(field "$answer" next)"
  done
  echo "$total"
}
export CALL_IP=10.5.5.5
# Each list is read into a variable first: `listing` failing (a non-200, an
# unreadable answer) then stops the script, where inside `[[ … ]]` it would be
# an empty string that an empty expectation matches.
lists() { # lists: ann's and bob's lists, into `anns` and `bobs`
  anns="$(listing "$ann")"
  bobs="$(listing "$bob")"
}
lists
if git -C "$work/old" grep -q 'agent Memberships' -- src; then
  [[ "$anns" == "$borg:owner,$org:owner,$held_org:owner" && "$bobs" == "$org:member,$held_org:member" ]] ||
    fail "the base keeps the index, but it isn't there after the upgrade: ann $anns, bob $bobs"
  indexed=kept
else
  [[ -z "$anns" && -z "$bobs" ]] ||
    fail "the index isn't empty after an upgrade from a tree without one: ann $anns, bob $bobs"
  indexed=empty
fi
# The owner index (#87) is the same kind of state: a tree without it has none, so
# the names ann owns count for nothing until the rebuild, and the rebuild fills it.
# `owned` in an operator's claim-limit answer is read from that index.
ann_name="$(field "$(expect 200 GET $route/account/me "$ann")" login)"
owned_count() { # owned_count: how many names ann owns, as the claim limit counts them
  field "$(expect 200 PUT "$route/operator/accounts/$ann_name/claim-limit" "$operator" '{"limit":20}')" owned
}
if git -C "$work/old" grep -q 'agent Owned' -- src; then
  [[ "$(owned_count)" == 3 ]] || fail "the base keeps the owner index, but it isn't there after the upgrade"
  owned_index=kept
else
  [[ "$(owned_count)" == 0 ]] || fail "the owner index isn't empty after an upgrade from a tree without one"
  owned_index=empty
fi
expect 401 POST "$rebuild_path" - '{"offset":0}' >/dev/null
expect 401 POST "$rebuild_path" "$ann" '{"offset":0}' >/dev/null
expect 400 POST "$rebuild_path" "$operator" '{"offset":-1}' >/dev/null
written="$(rebuild)"
[[ "$written" == 5 ]] || fail "the rebuild wrote $written entries, not the organisations' five"
lists
[[ "$anns" == "$borg:owner,$org:owner,$held_org:owner" && "$bobs" == "$org:member,$held_org:member" ]] ||
  fail "after the rebuild: ann $anns, bob $bobs"
[[ "$(owned_count)" == 3 ]] || fail "after the rebuild ann owns $(owned_count) names by the owner index, not three"
[[ "$(rebuild)" == 5 ]] || fail "a repeat of the rebuild wasn't the same"
[[ "$(owned_count)" == 3 ]] || fail "a repeat of the rebuild changed the owner index: $(owned_count)"
lists
[[ "$anns" == "$borg:owner,$org:owner,$held_org:owner" && "$bobs" == "$org:member,$held_org:member" ]] ||
  fail "a repeat of the rebuild changed the lists: ann $anns, bob $bobs"
unset CALL_IP
echo "check-upgrade: the people's index was $indexed and the owner index $owned_index across the upgrade; the rebuild fills both, and repeating it changes nothing"

# 4b. Bound claims (S1). Every organisation the older tree made is unbound:
# claimed or blocked, members and tokens kept, and it still publishes (the
# blocked one refuses, as it did).
unbound() { # unbound <view>: the view's `github` is the absence of one
  python3 -c 'import json,sys; g=json.loads(sys.argv[1])["github"]; assert g == {"kind": "None"}, g' "$1"
}
unbound "$after"
held_after="$(expect 200 GET "$route/account/orgs/$held_org" "$ann")"
unbound "$held_after"
python3 - "$held_before" "$held_after" <<'PY' || fail "the blocked organisation changed across the upgrade: $held_before -> $held_after"
import json, sys
b, a = (json.loads(x) for x in sys.argv[1:3])
key = lambda v: (v["owner"], v["members"], v["blocked"], sorted((t["id"], t["note"]) for t in v["tokens"]))
assert key(b) == key(a) and a["blocked"] is True and len(a["members"]) == 2 and len(a["tokens"]) == 1, (key(b), key(a))
PY
[[ "$(publishes "$kept")" == 400 ]] || fail "an unbound organisation's token no longer publishes"
[[ "$(publishes "$held_token")" == 403 ]] || fail "a blocked, unbound organisation's token wasn't refused as blocked"
echo "check-upgrade: the older tree's organisations (claimed, blocked, with members and tokens) read as unbound, and publish as before"
# A person claims their own login, now (cy, the third of the fake's people).
export CALL_IP=10.7.7.7
cy="$(sign_in)"
# Another name is an organisation's, which needs the GitHub App: this check
# configures none, so it is refused as unavailable (check-claims.sh has the App).
[[ "$(field "$(expect 503 POST "$route/account/orgs/$org-two" "$cy" '{"block":false}')" error)" == github_app_unavailable ]] ||
  fail "a person's claim of another name wasn't github_app_unavailable after the upgrade"
claimed="$(expect 201 POST "$route/account/orgs/cy" "$cy" '{"block":false}')"
python3 - "$claimed" <<'PY' || fail "cy's claim after the upgrade answered wrongly: $claimed"
import json, sys
v = json.loads(sys.argv[1])
assert v["github"] == {"kind": "Some", "value": {"kind": "user", "id": 103, "login": "cy"}}, v
PY
python3 -c 'import json,sys; g=json.loads(sys.argv[1])["github"]["value"]; assert g["id"] == 103 and g["state"] == "current", g' "$(expect 200 GET "$route/account/orgs/cy" "$cy")"
unbound "$(expect 200 GET "$route/account/orgs/$org" "$ann")"
unset CALL_IP
echo "check-upgrade: a person's claim of their own login works on the upgraded state, bound; the older organisations stay unbound"
# 4c. The lifecycle (S3) on the upgraded state. `Organisation` gains `ownerLapsed`
# and a failure note, and a `BindingSweep` agent is new: the schema lock classes
# them as additions, so nothing is migrated, and a name the older tree made
# reads as not lapsed. The sweep's cron runs over the state (an unbound
# organisation asks GitHub nothing; cy's own login is refreshed by id), `verify`
# has nothing to do for an unbound name, and an operator binds the older
# organisation by id, after which its owner verifies it and its token still
# publishes.
export CALL_IP=10.7.7.8
curl -s -o /dev/null "$url/__scheduled?cron=47+*+*+*+*"
unbound "$(expect 200 GET "$route/account/orgs/$org" "$ann")"
python3 -c 'import json,sys; g=json.loads(sys.argv[1])["github"]["value"]; assert g["state"] == "current" and g["login"] == "cy", g' "$(expect 200 GET "$route/account/orgs/cy" "$cy")"
[[ "$(field "$(expect 409 POST "$route/account/orgs/$org/verify" "$ann")" error)" == not_bound ]] ||
  fail "verify of an organisation the older tree made wasn't not_bound"
ann_id="$(field "$(expect 200 GET $route/account/me "$ann")" id)"
ann_login="$(field "$(expect 200 GET $route/account/me "$ann")" login)"
# A fresh organisation (the older ones are restored below, so stay as they were).
expect 201 POST "$route/account/orgs/upgrade-s3" "$operator" "{\"block\":false,\"owner\":\"$ann_login\"}" >/dev/null
[[ "$(field "$(expect 200 POST "$route/operator/orgs/upgrade-s3/bind" "$operator" "{\"kind\":\"user\",\"id\":$ann_id}")" org)" == upgrade-s3 ]] ||
  fail "an operator couldn't bind an organisation by id"
python3 -c 'import json,sys; g=json.loads(sys.argv[1])["github"]["value"]; assert g["id"] == int(sys.argv[2]) and g["state"] == "current", g' "$(expect 200 GET "$route/account/orgs/upgrade-s3" "$ann")" "$ann_id"
[[ "$(field "$(expect 200 POST "$route/account/orgs/upgrade-s3/verify" "$ann")" state)" == current ]] || fail "the owner's verify of an operator-bound organisation wasn't current"
unset CALL_IP
echo "check-upgrade: the sweep runs over the upgraded state, verify finds an older organisation unbound, an operator binds a new organisation by id, and its owner verifies it"
# An export the older tree wrote restores: onto its own organisation (the very
# state: a repeat), and under a new name (a new organisation, unbound).
restore() { # restore <name> <file>: the status of restoring the file as <name>
  python3 -c 'import json,sys; d=json.load(open(sys.argv[2])); d["name"]=sys.argv[1]; print(json.dumps(d))' "$1" "$2" >"$work/restore-body.json"
  curl -s -o "$work/restore-answer.json" -w '%{http_code}' -X PUT -H "authorization: Bearer $operator" \
    -H 'content-type: application/json' --data "@$work/restore-body.json" "$url$route/operator/orgs/$1"
}
[[ "$(restore "$held_org" "$work/export-$held_org.json")" == 200 ]] ||
  fail "restoring $base's export of $held_org onto itself wasn't the very state: $(cat "$work/restore-answer.json")"
[[ "$(restore "$org" "$work/export-$org.json")" == 200 ]] ||
  fail "restoring $base's export of $org onto itself wasn't the very state: $(cat "$work/restore-answer.json")"
[[ "$(restore "$held_org-copy" "$work/export-$held_org.json")" == 201 ]] ||
  fail "restoring $base's export under a new name failed: $(cat "$work/restore-answer.json")"
copy="$(expect 200 GET "$route/account/orgs/$held_org-copy" "$ann")"
unbound "$copy"
python3 -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["blocked"] is True and [m["login"] for m in v["members"]] == ["ann","bob"], v' "$copy"
echo "check-upgrade: an export written by $base restores, as unbound"

# 6. Archives. An upgrade from the old layout doesn't move what the older tree
# stored under `dl/`: it is not served at the old path (the root is for
# organisations) and not at the new one (nothing copied it). From a tree that
# already has `_/dl/`, nothing changes.
if [[ -z "$old_route" ]]; then
  [[ "$(code "$url/dl/sha256/$hex")" == 404 ]] || fail "an archive stored under dl/ is still served at /dl/sha256/<hex>"
  [[ "$(code "$url/_/dl/sha256/$hex")" == 404 ]] || fail "an archive stored under dl/ is served at /_/dl/sha256/<hex>: the upgrade migrated it, so say so (README, #49)"
  echo "check-upgrade: archives stored under dl/ by $base are left in the bucket, served at neither dl/ nor _/dl/: the upgrade doesn't migrate them"
  # ... until an operator copies them (README, "Moving an existing registry"):
  # each live archive, under its new key, is served there. The catalogue's
  # backfill below needs this, since it dates a version by its stored archive.
  moved="$(curl -s "$url/$org/probe" "$url/$borg/probe" | python3 -c '
import base64, json, sys
print("\n".join(sorted({base64.b64decode(l["checksum"][len("sha256-"):]).hex()
                        for l in map(json.loads, filter(str.strip, sys.stdin)) if not l.get("withdrawn")})))')"
  grep -qx "$hex" <<<"$moved" || fail "the index doesn't list the archive $hex"
  stop
  for old_hex in $moved; do
    "${wrangler[@]}" r2 object get "registry-store-store/dl/sha256/$old_hex" --local --persist-to "$persist" \
      --file "$work/moved" >/dev/null 2>&1 || fail "$base stored no archive dl/sha256/$old_hex"
    "${wrangler[@]}" r2 object put "registry-store-store/_/dl/sha256/$old_hex" --local --persist-to "$persist" \
      --file "$work/moved" >/dev/null 2>&1 || fail "can't copy dl/sha256/$old_hex to _/dl/"
  done
  serve "$here"
  for old_hex in $moved; do
    [[ "$(code "$url/_/dl/sha256/$old_hex")" == 200 ]] || fail "an archive copied to _/dl/ isn't served there: $old_hex"
  done
  echo "check-upgrade: the archives an operator copies from dl/ to _/dl/ are served there"
else
  [[ "$(code "$url/_/dl/sha256/$hex")" == 200 ]] || fail "an archive stored under _/dl/ isn't served after the upgrade"
  echo "check-upgrade: an archive stored under _/dl/ by $base is served after the upgrade"
fi

# What the older tree records of a publish, read from its files (#31). There are
# three kinds of base, and each must produce exactly its own result:
#   - no records (before S3): nothing was recorded, so the backfill makes
#     approximate, anonymous records;
#   - records but no publisher (S3): precise times, `by` None;
#   - records and a publisher (S4 onwards): precise times, and `by` is what the
#     grant recorded. The fixture publishes only with tokens a member minted
#     (`kept`), so every version the older tree took is `member` of $org. An
#     operator token that published would be `{"kind":"operator"}`, which this
#     fixture never does.
# The publisher marker is the grant's own field: S4 added `by: Option[Publisher]`
# to the grant in account_tokens.bynk, and nothing else in the store declares it
# there, so a base has that line exactly when its grants record who minted them.
if [[ -f "$work/old/src/registry/store/publish_records.bynk" ]]; then old_records=yes; else old_records=no; fi
if grep -qF 'by: Option[Publisher]' "$work/old/src/registry/store/account_tokens.bynk"; then old_publisher=yes; else old_publisher=no; fi
[[ "$old_publisher" == no || "$old_records" == yes ]] || fail "$base records a publisher but no publish records: the base kind isn't one this check knows"

# 7. The package catalogue (#30). The older tree wrote no rows and no document,
# so this tree has none until an operator backfills; the backfill gives the
# right document, a repeat gives the same one, and a publish after the upgrade
# reaches it on the next tick. (Run last: it publishes.)
export CALL_IP=10.6.6.6
[[ "$(code "$url/_/catalogue.json")" == 404 ]] || fail "this tree serves a catalogue before any backfill"
backfill_path=/_/operator/catalogue/backfill
backfill() { # backfill: run the whole backfill to its end; prints the last answer
  local position='{"phase":"packages","cursor":"","offset":0,"failures":0}' answer
  for _ in $(seq 1 10); do
    answer="$(expect 200 POST "$backfill_path" "$operator" "$position")"
    [[ "$(field "$answer" done)" == True ]] && break
    position="$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["next"]))' "$answer")"
  done
  [[ "$(field "$answer" ready)" == True && "$(field "$answer" failures)" == 0 ]] || fail "the backfill didn't finish ready: $answer"
  echo "$answer"
}
expect 401 POST "$backfill_path" - '{"phase":"packages","cursor":"","offset":0,"failures":0}' >/dev/null
expect 401 POST "$backfill_path" "$ann" '{"phase":"packages","cursor":"","offset":0,"failures":0}' >/dev/null
[[ "$(code "$url/_/catalogue.json")" == 404 ]] || fail "a refused backfill made the catalogue servable"
backfill >/dev/null
doc="$(curl -s "$url/_/catalogue.json")"
python3 - "$doc" "$org" "$borg" "$old_records" "$old_publisher" <<'PY' || fail "the catalogue after the backfill is wrong: $doc"
import json, sys
d = json.loads(sys.argv[1])
org, borg, old_records, old_publisher = sys.argv[2:6]
names = [p["name"] for p in d["packages"]]
assert names == [f"{org}/probe"], names  # the blocked organisation's package is left out
p = d["packages"][0]
# 0.1.0 yanked, 0.1.5 withdrawn (which is yanked too), 0.2.0 live.
assert (p["versions"], p["yanked"], p["withdrawn"], p["latest"], p["allYanked"]) == (3, 2, 1, "0.2.0", False), p
assert d["version"] == 1 and d["count"] == 1 and d["next"] is None, d
# What the manifest says (#32), which the backfill read from the archive if the
# older tree didn't keep it.
says = {"description": "Probes the registry", "license": "MIT", "repository": "https://example.com/probe"}
assert {k: p.get(k) for k in says} == says, p
# The entry's publish time is the approximate one the backfill read from the
# archive (#31): the older tree recorded none, and a backfill invents no publisher.
pub = p["published"]
# From a tree that already records, its time is precise. A backfill and a base
# without a publisher give none; a base that records one gives its member.
assert isinstance(pub["at"], int) and pub.get("approximate") == (True if old_records == "no" else None), pub
if old_publisher == "yes":
    assert pub.get("by") == {"kind": "member", "org": org}, pub
else:
    assert "by" not in pub, pub
PY
# The older tree published with no record of when or by whom. Its lines read
# here, and the backfill gave each version an approximate, anonymous record: the
# time its archive was stored, no publisher, no yank time it can't know, and no
# time at all for the withdrawn version, whose archive is gone (#31).
meta="$url/_/meta/$org/probe"
[[ "$(code "$meta")" == 200 ]] || fail "this tree doesn't serve the older tree's package's publish records after the backfill"
meta_doc="$(curl -s "$meta")"
python3 - "$meta_doc" "$old_records" "$old_publisher" "$org" <<'PY' || fail "the approximate publish records are wrong: $meta_doc"
import json, sys
m = json.loads(sys.argv[1])
approximate = sys.argv[2] == "no"
# What the base's grants recorded: a member of the organisation (every token the
# fixture publishes with was minted by one), or nothing.
by = {"kind": "member", "org": sys.argv[4]} if sys.argv[3] == "yes" else None
assert m["v"] == 1 and sorted(m["versions"]) == ["0.1.0", "0.1.5", "0.2.0"], m
for version in ("0.1.0", "0.2.0"):
    v = m["versions"][version]
    assert isinstance(v["at"], int) and v["at"] > 0 and v["approximate"] is approximate and v["by"] == by, (version, v)
    assert v["description"] == "Probes the registry" and v["license"] == "MIT" and v["repository"] == "https://example.com/probe", v
gone = m["versions"]["0.1.5"]
assert not {"description", "license", "repository"} & set(gone), gone  # a takedown takes its words down too
if approximate:
    assert gone["at"] is None and gone["approximate"] is True and gone["by"] is None, gone  # no archive, no grant: no publisher
    for v in m["versions"].values():
        assert v["yankedAt"] is None and v["withdrawnAt"] is None, v  # the older tree kept no times
else:
    # What the older tree recorded is kept, with the publisher its grants gave
    # (none before S4: decision 7).
    assert isinstance(gone["at"], int) and gone["approximate"] is False and gone["by"] == by, gone
    assert isinstance(gone["withdrawnAt"], int), gone
PY
backfill >/dev/null
[[ "$(curl -s "$url/_/catalogue.json")" == "$doc" ]] || fail "a second backfill changed the catalogue"
[[ "$(curl -s "$meta")" == "$meta_doc" ]] || fail "a second backfill changed the approximate publish records"
# A publish after the upgrade: the row is written at once and the next tick assembles it.
put_version "$kept" "$org" 0.3.0
curl -s -o /dev/null "$url/__scheduled?cron=*+*+*+*+*"
python3 - "$(curl -s "$url/_/catalogue.json")" <<'PY' || fail "a publish after the upgrade isn't in the catalogue after the tick"
import json, sys
p = json.loads(sys.argv[1])["packages"][0]
assert (p["versions"], p["latest"], p["yanked"]) == (4, "0.3.0", 2), p
# The version published after the upgrade has a precise time, and the older ones keep their approximate ones.
assert isinstance(p["published"]["at"], int) and "approximate" not in p["published"], p
PY
python3 - "$(curl -s "$meta")" "$meta_doc" "$old_publisher" "$org" <<'PY' || fail "a publish after the upgrade isn't recorded precisely beside the approximate ones"
import json, sys
now, before = json.loads(sys.argv[1])["versions"], json.loads(sys.argv[2])["versions"]
assert now["0.3.0"]["approximate"] is False and isinstance(now["0.3.0"]["at"], int), now
# The token that published it was minted by a member before the upgrade. If the
# older tree's grants recorded a publisher, the grant keeps it across the upgrade
# and the version records it; if they didn't, it has none and the version records
# none (design, decision 7).
expected = {"kind": "member", "org": sys.argv[4]} if sys.argv[3] == "yes" else None
assert now["0.3.0"]["by"] == expected, now["0.3.0"]
for version, v in before.items():
    assert now[version] == v, (version, now[version], v)
PY
# A token minted after the upgrade carries its publisher: a member of the
# organisation, from the grant, and nothing that identifies the person. The one
# minted before it records what the older tree's grant had: a member too if that
# tree recorded publishers, none if it didn't.
fresh="$(field "$(expect 201 POST "$route/account/orgs/$org/tokens" "$bob" '{"can":["publish"],"days":7,"note":"trusted publisher: evil/repo"}')" token)"
put_version "$fresh" "$org" 0.3.1
python3 - "$(curl -s "$meta")" "$fresh" "$org" "$old_publisher" <<'PY' || fail "a publish after the upgrade by a new token isn't attributed to a member, or the old grant's now is: $(curl -s "$meta")"
import hashlib, json, sys
text, token, org, old_publisher = sys.argv[1:5]
v = json.loads(text)["versions"]
assert v["0.3.1"]["by"] == {"kind": "member", "org": org}, v["0.3.1"]
old = {"kind": "member", "org": org} if old_publisher == "yes" else None
assert v["0.3.0"]["by"] == old and v["0.2.0"]["by"] == old, v
assert "evil" not in text and token not in text and hashlib.sha256(token.encode()).hexdigest() not in text, text
PY
# A repeat of the takedown the older tree logged is still 409 with the catalogue
# served: its record says `none`, which is done.
expect 409 POST "$route/operator/withdraw/$org/probe/0.1.5" "$operator" '{"reason":"upgrade check takedown"}' >/dev/null
unset CALL_IP
echo "check-upgrade: the catalogue is 404 after the upgrade, the backfill lists the package with the right counts and omits the blocked organisation's, a repeat changes nothing, and a later publish reaches it on the tick"
