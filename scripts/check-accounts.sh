#!/usr/bin/env bash
# Accounts, end to end (R3, #2363, decision F): serve the registry with a fake
# GitHub (scripts/fake-github.py) behind its device flow, sign two people in,
# claim organisations, add a member, mint publish tokens, and hold the service
# to the full `bynk registry conformance` run with an account-minted token.
# Then check that a revoked token, a blocked organisation and a reserved name
# are refused, and that an operator can claim a reserved name for someone.
# Last, the real client (R3.1, #2378): `bynk login`, `bynk org` and
# `bynk publish` with a token `bynk org token mint --save` kept — and, per
# organisation (R3.2, #2383), two organisations publishing on one registry.
#
#   BYNK=<path to bynk> scripts/check-accounts.sh
#
# Needs the admission module (scripts/admission-module.sh), curl and python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
work="$(mktemp -d)"
trap 'kill "${dev_pid:-}" "${fake_pid:-}" 2>/dev/null || true; wait "${dev_pid:-}" "${fake_pid:-}" 2>/dev/null || true; rm -rf "$work"' EXIT
export BYNK_HOME="$work/home"
org=conformance-fixture

[[ -f "$here/src/registry/bynk_registry_core.wasm" ]] || {
  echo "the admission module isn't built: run scripts/admission-module.sh" >&2
  exit 1
}

fail() {
  echo "check-accounts: $*" >&2
  echo "--- bynk dev log ---" >&2
  tail -60 "$work/dev.log" >&2 || true
  exit 1
}
# `field <json> <key>`: one top-level field of a JSON object.
field() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"
}

# 1. A fake GitHub on a free port, with a GitHub App: a key made as GitHub hands
# one out (PKCS#1) and converted as the README says, as a deploy sets it.
app_id=424242
openssl genrsa -traditional -out "$work/app.pem" 2048 2>/dev/null
openssl rsa -in "$work/app.pem" -pubout -out "$work/app.pub.pem" 2>/dev/null
app_key="$(openssl pkcs8 -topk8 -nocrypt -in "$work/app.pem" -outform DER | base64 -w0)"
python3 "$here/scripts/fake-github.py" "$work/fake.port" "$app_id" "$work/app.pub.pem" &
fake_pid=$!
for _ in $(seq 1 50); do [[ -s "$work/fake.port" ]] && break; sleep 0.1; done
github="http://127.0.0.1:$(cat "$work/fake.port")"

# 2. An empty registry with a delegate and an `api`, and one operator token
# that can `operate` (and nothing else).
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
operator="bynk_$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
operator_table="$(python3 -c 'import hashlib,json,sys; print(json.dumps([{"sha256": hashlib.sha256(sys.argv[1].encode()).hexdigest(), "organisations": [], "can": ["operate"]}]))' "$operator")"
persist="$work/persist"
(cd "$work" && "$here/seed/seed.sh" "$work/reg" --bucket registry-store-store --local --persist-to "$persist")

# 3. Serve it, with the fake GitHub as GitHub.
"$bynk" dev "$here" --ready-json "$work/ready.json" -- \
  --persist-to "$persist" \
  --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
  --var "REGISTRY_SIGNING_PUBLIC:$public" \
  --var "REGISTRY_TOKENS:$operator_table" \
  --var "GITHUB_CLIENT_ID:fake-client" \
  --var "GITHUB_APP_ID:$app_id" \
  --var "GITHUB_APP_PRIVATE_KEY:$app_key" \
  --var "GITHUB_BASE:$github" \
  --var "GITHUB_API_BASE:$github" \
  >"$work/dev.log" 2>&1 &
dev_pid=$!
for _ in $(seq 1 120); do
  [[ -s "$work/ready.json" ]] && break
  kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
  sleep 1
done
[[ -s "$work/ready.json" ]] || fail "bynk dev never became ready"
url="$(grep -o 'http://[^"]*' "$work/ready.json" | sed -n 1p)"

# `call <method> <path> <token|-> [json]`: the status, then the body, on two lines.
# `CALL_IP`, when set, is the client address the request claims. The account
# limit is 60 a minute per address, and this script makes more account calls
# than that, so each stretch claims an address of its own (the real client, in
# 9, uses the real one).
call() {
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

# `listing <token>`: `GET /_/account/orgs` as `name:role:blocked,…`, by name.
listing() {
  python3 -c 'import json,sys; print(",".join("%s:%s:%s" % (o["name"], o["role"], str(o["blocked"]).lower()) for o in json.loads(sys.argv[1])["orgs"]))' "$(expect 200 GET /_/account/orgs "$1")"
}

export CALL_IP=10.6.6.1
# 4. Sign in through the device flow: start, poll while pending, then the token.
sign_in() {
  local started poll answer
  started="$(expect 200 POST /_/account/login -)"
  poll="$(field "$started" poll)"
  expect 400 POST /_/account/login/poll - "{\"poll\":\"$poll\"}" >/dev/null
  answer="$(expect 200 POST /_/account/login/poll - "{\"poll\":\"$poll\"}")"
  field "$answer" token
}
ann="$(sign_in)"
bob="$(sign_in)"
echo "check-accounts: ann and bob signed in through the device flow"

# 4b. Who am I (#33). A refusal of `GET /_/account/me` has the account
# service's body, not the files service's empty 404. (Under `/_/` it has three
# segments and can't be mistaken for `GET /:org/:package`; the old
# `/account/me` is checked below to be that route's 404.)
me="$(expect 200 GET /_/account/me "$ann")"
python3 - "$me" "$ann" <<'PY' || fail "/_/account/me is wrong: $me"
import json, sys, time
v = json.loads(sys.argv[1])
assert sorted(v) == ["expiresAt", "id", "login"], v
assert v["login"] == "ann" and v["id"] == 101, v
# 30 days from now, in epoch milliseconds, give or take the run.
left = v["expiresAt"] / 1000 - time.time()
assert 29 * 86400 < left <= 30 * 86400, v
assert sys.argv[2] not in sys.argv[1]
PY
[[ "$(curl -s -D - -o /dev/null -H "authorization: Bearer $ann" "$url/_/account/me" | tr -d '\r' | awk '!done && tolower($0) ~ /^cache-control:/ { sub(/^[^:]*: */, ""); print; done = 1 }')" == *no-store* ]] ||
  fail "/_/account/me isn't no-store"
for token in - "$operator" bynka_ "bynka_$(printf 'f%.0s' $(seq 64))" "bynk_$(printf 'f%.0s' $(seq 64))"; do
  refusal="$(expect 401 GET /_/account/me "$token")"
  [[ "$(field "$refusal" error)" == unauthorised ]] || fail "/_/account/me with \`$token\` wasn't the account service's 401: $refusal"
done
# The old paths are the files service's, not the account API's: whether `account`
# or not, `/account/me` is the index of a package `me` that isn't there.
for old in /account/me /account/orgs /account/session; do
  code="$(curl -s -o "$work/old.json" -w '%{http_code}' -H "authorization: Bearer $ann" "$url$old")"
  [[ "$code" == 404 ]] || fail "$old answered $code, not the files service's 404"
  ! grep -q "$(field "$me" login)" "$work/old.json" || fail "$old answered a session: $(cat "$work/old.json")"
done
[[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$url/account/login")" != 2* ]] || fail "the old POST /account/login isn't refused"
echo "check-accounts: /_/account/me names a live session; no token, an operator's, a malformed one and a publish token are 401"

# 5. Organisations. A person's claim of a name that isn't their own login needs
# the GitHub App installed on an organisation of that name (check-claims.sh walks
# every case; here the fake has no such organisation): refused, with or without
# `block`, and it leaves no trace. An operator claims for an owner, first come;
# members are added by login; a reserved name is an operator's to claim.
refused_claim() { # refused_claim <org> <token> <body>: 409 app_not_installed
  local body; body="$(expect 409 POST "/_/account/orgs/$1" "$2" "$3")"
  [[ "$(field "$body" error)" == app_not_installed ]] || fail "a person's claim of $1 wasn't app_not_installed: $body"
}
refused_owner() { # refused_owner <org> <token> <body>: naming an owner is an operator's
  local body; body="$(expect 403 POST "/_/account/orgs/$1" "$2" "$3")"
  [[ "$(field "$body" error)" == forbidden ]] || fail "a person naming an owner for $1 wasn't forbidden: $body"
}
expect 401 POST "/_/account/orgs/$org" - '{"block":false}' >/dev/null
refused_claim "$org" "$ann" '{"block":false}'
refused_claim squat "$ann" '{"block":false}'
refused_claim squat-held "$ann" '{"block":true}'
refused_claim "$org" "$bob" '{"block":false}'
refused_owner someone-else "$ann" '{"block":false,"owner":"ann"}'
# Nothing was stored: no organisation, no membership entry, for anyone.
expect 404 GET /_/account/orgs/squat "$ann" >/dev/null
expect 404 GET /_/account/orgs/squat-held "$ann" >/dev/null
expect 404 GET "/_/account/orgs/$org" "$ann" >/dev/null
[[ -z "$(listing "$ann")" && -z "$(listing "$bob")" ]] || fail "a refused claim left an entry: ann $(listing "$ann"), bob $(listing "$bob")"
# An operator must name the owner.
expect 400 POST "/_/account/orgs/$org" "$operator" '{"block":false}' >/dev/null
expect 201 POST "/_/account/orgs/$org" "$operator" '{"block":false,"owner":"ann"}' >/dev/null
expect 409 POST "/_/account/orgs/$org" "$operator" '{"block":false,"owner":"bob"}' >/dev/null
# A name already held is `taken` to a person, before GitHub is asked.
[[ "$(field "$(expect 409 POST "/_/account/orgs/$org" "$bob" '{"block":false}')" error)" == taken ]] || fail "a person's claim of a held name wasn't taken"
expect 201 POST /_/account/orgs/someone-else "$operator" '{"block":false,"owner":"ann"}' >/dev/null
expect 200 PUT "/_/account/orgs/$org/members/bob" "$ann" >/dev/null
expect 403 PUT "/_/account/orgs/$org/members/cy" "$bob" >/dev/null
# A reserved name is `reserved` to a person, before GitHub is asked.
[[ "$(field "$(expect 403 POST /_/account/orgs/npm "$ann" '{"block":false}')" error)" == reserved ]] || fail "a person's claim of npm wasn't reserved"
expect 201 POST /_/account/orgs/npm "$operator" '{"block":true,"owner":"cy"}' >/dev/null
echo "check-accounts: claims, members and reserved names behave"

# GitHub failing (the fake answers 500 for `outage`) is a 502, not the 404 or
# 400 of a name GitHub doesn't have, and nothing is granted.
expect 502 PUT "/_/account/orgs/$org/members/outage" "$ann" >/dev/null
expect 404 PUT "/_/account/orgs/$org/members/nobody-here" "$ann" >/dev/null
expect 502 POST /_/account/orgs/outage-claim "$operator" '{"block":true,"owner":"outage"}' >/dev/null
expect 400 POST /_/account/orgs/outage-claim "$operator" '{"block":true,"owner":"nobody-here"}' >/dev/null
echo "check-accounts: GitHub failing is a 502, not a missing name"

# 5b. Personal claims, bound to GitHub (design 2026-12-13-github-claims.md,
# slice S1). A person may claim the name of their own GitHub login, and only
# that: the login is fetched by id at claim time and lower-cased, never taken
# from the session. Each person below is one of the fake's extra accounts,
# signed in by id (`POST /_fake/next`).
export CALL_IP=10.6.6.9
fake() { # fake <what> <json>: bend the fake GitHub
  [[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST --data "$2" "$github/_fake/$1")" == 200 ]] || fail "the fake GitHub refused $1 $2"
}
sign_in_as() { # sign_in_as <id>: a session for that fake account
  fake next "{\"id\":$1}"
  sign_in
}
untouched() { # untouched <name> <token>: nothing of the name, for the person
  expect 404 GET "/_/account/orgs/$1" "$2" >/dev/null
  [[ -z "$(listing "$2")" ]] || fail "a refused claim of $1 left a listing: $(listing "$2")"
}
error_of() { # error_of <name> <token> <body> <status> <code>
  local body; body="$(expect "$4" POST "/_/account/orgs/$1" "$2" "$3")"
  [[ "$(field "$body" error)" == "$5" ]] || fail "$2's claim of $1 wasn't $5: $body"
}

# A mixed-case login claims its lower-cased name, bound by id.
dee="$(sign_in_as 104)"
claimed="$(expect 201 POST /_/account/orgs/dee "$dee" '{"block":false}')"
python3 - "$claimed" <<'PY' || fail "dee's claim answered wrongly: $claimed"
import json, sys
v = json.loads(sys.argv[1])
assert v["org"] == "dee" and v["owner"] == "Dee" and v["blocked"] is False, v
# An `Option` is written as the toolchain writes one: `{"kind":"Some","value":…}`.
assert v["github"] == {"kind": "Some", "value": {"kind": "user", "id": 104, "login": "Dee"}}, v
PY
view="$(expect 200 GET /_/account/orgs/dee "$dee")"
python3 - "$view" <<'PY' || fail "dee's view has no binding: $view"
import json, sys
v = json.loads(sys.argv[1])
assert v["github"]["kind"] == "Some", v
g = v["github"]["value"]
assert (g["kind"], g["id"], g["login"], g["state"]) == ("user", 104, "Dee", "current"), v
assert isinstance(g["verifiedAt"], int) and g["verifiedAt"] > 0, v
PY
[[ "$(listing "$dee")" == "dee:owner:false" ]] || fail "dee's organisations are $(listing "$dee")"
# Repeating it is the same answer; an operator's claim shows no binding.
expect 200 POST /_/account/orgs/dee "$dee" '{"block":false}' >/dev/null
[[ "$(field "$(expect 200 GET "/_/account/orgs/$org" "$ann")" github)" == "{'kind': 'None'}" ]] || fail "an operator's claim shows a binding"
# One GitHub account holds one name: renamed on GitHub, Dee can't claim a second.
fake rename '{"id":104,"login":"Dee-Two"}'
error_of dee-two "$dee" '{"block":false}' 409 already_bound
expect 404 GET /_/account/orgs/dee-two "$dee" >/dev/null
[[ "$(listing "$dee")" == "dee:owner:false" ]] || fail "dee's organisations after a refused second name are $(listing "$dee")"

# A login the registry can't name, and a reserved one: refused, nothing kept.
zip="$(sign_in_as 105)"
error_of 7zip "$zip" '{"block":false}' 400 unmappable
untouched 7zip "$zip"
npm="$(sign_in_as 106)"
error_of npm "$npm" '{"block":false}' 403 reserved
untouched npm "$npm"

# A stale session claims nothing: eve's session says `eve`; GitHub says `eve2`
# now. The old name is refused (`app_not_installed`, as any organisation's; and `taken` once an operator holds it), the
# current one is hers, under her current login.
eve="$(sign_in_as 107)"
fake rename '{"id":107,"login":"eve2"}'
refused_claim eve "$eve" '{"block":false}'
refused_claim eve "$eve" '{"block":true}'
untouched eve "$eve"
# Held by someone else meanwhile, the old name is `taken`, still not hers.
expect 201 POST /_/account/orgs/eve "$operator" '{"block":false,"owner":"ann"}' >/dev/null
error_of eve "$eve" '{"block":false}' 409 taken
python3 -c 'import json,sys; assert json.loads(sys.argv[1])["owner"]["login"] == "ann"' "$(expect 200 GET /_/account/orgs/eve "$ann")" ||
  fail "eve's stale claim moved the name"
claimed="$(expect 201 POST /_/account/orgs/eve2 "$eve" '{"block":false}')"
[[ "$(field "$claimed" owner)" == eve2 ]] || fail "eve2 is owned under a stale login: $claimed"

# (The account limit is 60 a minute per address: each stretch has its own.)
export CALL_IP=10.6.6.10
# GitHub failing is a 502 and changes nothing; so is an answer about another
# account. A deleted account is 409 github_changed.
fay="$(sign_in_as 108)"
fake outage '{"id":108,"on":true}'
error_of fay "$fay" '{"block":false}' 502 github
error_of fay "$fay" '{"block":true}' 502 github
untouched fay "$fay"
fake outage '{"id":108,"on":false}'
gus="$(sign_in_as 109)"
fake mismatch '{"id":109,"as":4242}'
error_of gus "$gus" '{"block":false}' 502 github
untouched gus "$gus"
hal="$(sign_in_as 110)"
fake gone '{"id":110,"on":true}'
error_of hal "$hal" '{"block":false}' 409 github_changed
untouched hal "$hal"
# Once GitHub answers, the same claims go through.
expect 201 POST /_/account/orgs/fay "$fay" '{"block":false}' >/dev/null

export CALL_IP=10.6.6.11
# `block` under the same proof: a person holds their own login's name, and no
# one else's; a name an operator or another person holds is 409 taken.
ivy="$(sign_in_as 111)"
[[ "$(field "$(expect 201 POST /_/account/orgs/ivy "$ivy" '{"block":true}')" blocked)" == True ]] || fail "ivy's blocking claim isn't blocked"
refused_claim someone-elses-name "$ivy" '{"block":true}'
[[ "$(listing "$ivy")" == "ivy:owner:true" ]] || fail "ivy's organisations are $(listing "$ivy")"
jay="$(sign_in_as 112)"
expect 201 POST /_/account/orgs/jay "$operator" '{"block":false,"owner":"ann"}' >/dev/null
error_of jay "$jay" '{"block":false}' 409 taken
untouched jay "$jay"
unset CALL_IP
echo "check-accounts: a person claims their own login's name, bound by id, and nothing else: another name, a stale login, an unmappable or reserved one, a name held, GitHub failing or answering about another account, a deleted account, and a second name for one account are refused, and change nothing"

# CORS (#29): the web UI's origin (`AppOrigins`, `bynk dev`'s default) may call
# the account API with credentials and `Authorization`; any other origin gets
# no grant. Preflights are answered before the rate limit: 70 of them, more
# than the account limit's 60 a minute, leave the next real request allowed.
ui="https://packages.bynk-lang.dev"
grant() { # grant <header> <curl args…>
  local name="$1"; shift
  curl -s -o /dev/null -D - "$@" | tr -d '\r' | awk -v n="$name" '!done && tolower($0) ~ "^"n":" { sub(/^[^:]*: */, ""); print; done = 1 }'
}
preflight=(-X OPTIONS -H "origin: $ui" -H 'access-control-request-method: PUT' -H 'access-control-request-headers: authorization, content-type')
[[ "$(curl -s -o /dev/null -w '%{http_code}' "${preflight[@]}" "$url/_/account/orgs/$org/members/bob")" == 204 ]] ||
  fail "the UI's preflight isn't 204"
[[ "$(grant access-control-allow-origin "${preflight[@]}" "$url/_/account/orgs/$org/members/bob")" == "$ui" ]] ||
  fail "the UI's preflight isn't granted its origin"
[[ "$(grant access-control-allow-credentials "${preflight[@]}" "$url/_/account/orgs/$org/members/bob")" == true ]] ||
  fail "the UI's preflight doesn't allow credentials"
allowed="$(grant access-control-allow-headers "${preflight[@]}" "$url/_/account/orgs/$org/members/bob")"
[[ "${allowed,,}" == *authorization* && "${allowed,,}" == *content-type* ]] ||
  fail "the UI's preflight allows headers \`$allowed\`, not authorization and content-type"
[[ "$(grant access-control-allow-origin -H "origin: $ui" -H "authorization: Bearer $ann" "$url/_/account/orgs/$org")" == "$ui" ]] ||
  fail "the UI's read of an organisation isn't granted its origin"
[[ "$(grant vary -H "origin: $ui" -H "authorization: Bearer $ann" "$url/_/account/orgs/$org")" == *[Oo]rigin* ]] ||
  fail "the account API's grant doesn't vary on origin"
[[ -z "$(grant access-control-allow-origin -X OPTIONS -H 'origin: https://elsewhere.example' -H 'access-control-request-method: PUT' "$url/_/account/orgs/$org/members/bob")" ]] ||
  fail "another origin's preflight was granted"
[[ -z "$(grant access-control-allow-origin -H 'origin: https://elsewhere.example' -H "authorization: Bearer $ann" "$url/_/account/orgs/$org")" ]] ||
  fail "another origin's read was granted"
# One client IP of their own, so the limit's count for it is only preflights.
for _ in $(seq 1 70); do
  curl -s -o /dev/null -H 'cf-connecting-ip: 10.8.8.8' "${preflight[@]}" "$url/_/account/orgs/$org/members/bob"
done
after="$(curl -s -o /dev/null -w '%{http_code}' -H 'cf-connecting-ip: 10.8.8.8' -H "authorization: Bearer $ann" "$url/_/account/orgs/$org")"
[[ "$after" == 200 ]] || fail "after 70 preflights the next request was $after, not 200: preflights count against the account limit"
echo "check-accounts: the web UI's origin may call the account API with credentials; others may not, and preflights aren't rate limited"

# 6. Tokens: bob, a member, mints the run's token; ann mints a narrow one for
# another organisation (auth.scope).
full="$(field "$(expect 201 POST "/_/account/orgs/$org/tokens" "$bob" '{"can":["publish","yank"],"days":7,"note":"conformance"}')" token)"
narrow="$(field "$(expect 201 POST /_/account/orgs/someone-else/tokens "$ann" '{"can":["publish"],"days":7,"note":"narrow"}')" token)"
view="$(expect 200 GET "/_/account/orgs/$org" "$bob")"
python3 -c 'import json,sys; v=json.loads(sys.argv[1]); assert [m["login"] for m in v["members"]] == ["ann","bob"], v; assert len(v["tokens"]) == 1, v' "$view" ||
  fail "the organisation's view is wrong: $view"

# 6b. The list of a person's organisations (#34). A refusal of
# `/_/account/orgs` must be the account service's, not an empty 404. It sits
# beside `/_/account/orgs/<org>`, which keeps its meaning.
[[ "$(listing "$ann")" == "$org:owner:false,eve:owner:false,jay:owner:false,someone-else:owner:false" ]] || fail "ann's organisations are $(listing "$ann")"
[[ "$(listing "$bob")" == "$org:member:false" ]] || fail "bob's organisations are $(listing "$bob")"
for token in - "$operator" bynka_ "bynka_$(printf 'f%.0s' $(seq 64))" "bynk_$(printf 'f%.0s' $(seq 64))"; do
  refusal="$(expect 401 GET /_/account/orgs "$token")"
  [[ "$(field "$refusal" error)" == unauthorised ]] || fail "/_/account/orgs with \`$token\` wasn't the account service's 401: $refusal"
done
[[ "$(curl -s -D - -o /dev/null -H "authorization: Bearer $ann" "$url/_/account/orgs" | tr -d '\r' | awk '!done && tolower($0) ~ /^cache-control:/ { sub(/^[^:]*: */, ""); print; done = 1 }')" == *no-store* ]] ||
  fail "/_/account/orgs isn't no-store"
[[ "$(field "$(expect 200 GET "/_/account/orgs/$org" "$ann")" name)" == "$org" ]] || fail "/_/account/orgs/<org> lost its meaning"
# A member added and removed: listed while a member, gone once removed, and an
# organisation they were never in never appears.
expect 200 PUT /_/account/orgs/someone-else/members/bob "$ann" >/dev/null
[[ "$(listing "$bob")" == "$org:member:false,someone-else:member:false" ]] || fail "bob after being added: $(listing "$bob")"
expect 200 DELETE /_/account/orgs/someone-else/members/102 "$ann" >/dev/null
[[ "$(listing "$bob")" == "$org:member:false" ]] || fail "bob after being removed: $(listing "$bob")"
echo "check-accounts: /_/account/orgs lists a person's organisations, follows adds and removals, and refuses everything but a person's session"

# 7. Hold it to the protocol with the account-minted token.
BYNK_REGISTRY_CONFORMANCE_TOKEN="$full" NARROW="$narrow" \
  "$bynk" registry conformance "$url" --org "$org" --key "$root" --narrow-token-env NARROW ||
  fail "the conformance run failed with an account-minted token"

export CALL_IP=10.6.6.2
# 8. Revoking the token stops it; a blocked organisation refuses publishes;
# signing out ends the session.
id="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["tokens"][0]["id"])' "$view")"
# A stranger (cy, signed in) is told the organisation isn't there.
cy="$(sign_in)"
expect 404 DELETE "/_/account/orgs/$org/tokens/$id" "$cy" >/dev/null
# The operator claimed `npm` for cy: it is cy's, listed as theirs and blocked.
[[ "$(listing "$cy")" == "npm:owner:true" ]] || fail "cy's organisations are $(listing "$cy")"
expect 200 DELETE "/_/account/orgs/$org/tokens/$id" "$ann" >/dev/null
status="$(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $full" -H 'content-type: application/vnd.bynk.tree-v1' --data-binary x "$url/_/api/$org/probe/0.0.1")"
[[ "$status" == 401 ]] || fail "a revoked token was answered $status, not 401"
expect 201 POST /_/account/orgs/held "$operator" '{"block":true,"owner":"ann"}' >/dev/null
# A blocked organisation is flagged to its owner, and never listed to anyone else.
[[ "$(listing "$ann")" == "$org:owner:false,eve:owner:false,held:owner:true,jay:owner:false,someone-else:owner:false" ]] || fail "ann with a blocked organisation: $(listing "$ann")"
[[ "$(listing "$bob")" == "$org:member:false" ]] || fail "bob sees a blocked organisation he isn't in: $(listing "$bob")"
held="$(field "$(expect 201 POST /_/account/orgs/held/tokens "$ann" '{"can":["publish"],"days":1,"note":""}')" token)"
status="$(curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $held" -H 'content-type: application/vnd.bynk.tree-v1' --data-binary x "$url/_/api/held/probe/0.0.1")"
[[ "$status" == 403 ]] || fail "a blocked organisation answered $status, not 403"
expect 200 GET /_/account/me "$bob" >/dev/null
expect 204 DELETE /_/account/session "$bob" >/dev/null
expect 401 GET "/_/account/orgs/$org" "$bob" >/dev/null
expect 401 GET /_/account/me "$bob" >/dev/null
echo "check-accounts: revoked tokens, blocked names and signed-out sessions (/_/account/me too) are refused"

unset CALL_IP
# 9. The real client (R3.1, #2378): sign in with `bynk login` (the fake signs
# in ann again), have an operator claim the organisations (the client's own
# claim is refused: no App on that organisation), add a member, mint a token straight
# into the credentials file, and `bynk publish` with it.
export XDG_CONFIG_HOME="$work/config"
client_org=client-org
labs_org=client-labs
# A `<org>/greeting` package, with both organisations routed to the service.
greeting() {
  local dir="$work/client/$1"
  mkdir -p "$dir/src"
  printf '[package]\nname = "%s/greeting"\nversion = "0.1.0"\n\n[registries.first-party]\nindex = "%s/"\norganisations = ["%s", "%s"]\nkey = "%s"\n' \
    "$1" "$url" "$client_org" "$labs_org" "$root" >"$dir/bynk.toml"
  printf 'commons greeting\n\nfn greet(name: String) -> String {\n  "hello \\(name)"\n}\n' >"$dir/src/greeting.bynk"
}
greeting "$client_org"
greeting "$labs_org"
pkg="$work/client/$client_org"
(cd "$pkg" && "$bynk" login --registry first-party) 2>"$work/login.err" ||
  fail "bynk login failed: $(cat "$work/login.err")"
grep -q 'as ann' "$work/login.err" || fail "bynk login didn't sign ann in: $(cat "$work/login.err")"
# The client's claim, as a person, is refused and claims nothing.
(cd "$pkg" && "$bynk" org claim "$client_org") 2>"$work/claim.err" && fail "bynk org claim worked for a person"
grep -q app_not_installed "$work/claim.err" || fail "bynk org claim's refusal isn't app_not_installed: $(cat "$work/claim.err")"
expect 404 GET "/_/account/orgs/$client_org" "$ann" >/dev/null
expect 201 POST "/_/account/orgs/$client_org" "$operator" "{\"block\":false,\"owner\":\"ann\"}" >/dev/null
(cd "$pkg" && "$bynk" org member add "$client_org" bob) || fail "bynk org member add failed"
(cd "$pkg" && "$bynk" org token mint "$client_org" --days 1 --note client --save) || fail "bynk org token mint --save failed"
(cd "$pkg" && "$bynk" org show "$client_org") >"$work/show.txt" || fail "bynk org show failed"
grep -q 'members: ann (#101), bob (#102)' "$work/show.txt" || fail "bynk org show is wrong: $(cat "$work/show.txt")"
(cd "$pkg" && "$bynk" publish) || fail "bynk publish with the saved token failed"
# R3.2 (#2383): a second organisation's token goes in its own slot, and each
# package publishes with its organisation's token — no variable, no `--force`.
expect 201 POST "/_/account/orgs/$labs_org" "$operator" "{\"block\":false,\"owner\":\"ann\"}" >/dev/null
(cd "$pkg" && "$bynk" org token mint "$labs_org" --days 1 --note client --save) || fail "bynk org token mint $labs_org --save failed"
grep -q "^\[registries.first-party.organisations.$labs_org\]" "$XDG_CONFIG_HOME/bynk/credentials.toml" ||
  fail "the $labs_org token isn't in its own slot"
(cd "$work/client/$labs_org" && "$bynk" publish) || fail "bynk publish for $labs_org with its own saved token failed"
(cd "$pkg" && "$bynk" logout --registry first-party) || fail "bynk logout failed"
(cd "$pkg" && "$bynk" org show "$client_org") 2>/dev/null && fail "bynk org show worked after logout"
echo "check-accounts: the real client signed in (its own claim refused), had its organisations claimed by an operator, minted saved tokens for two organisations, published for each and signed out"

# The root belongs to organisations (#49): the names the service's old routes
# used are ordinary, claimable organisations.
for name in account api dl; do
  expect 201 POST "/_/account/orgs/$name" "$operator" '{"block":false,"owner":"ann"}' >/dev/null
  [[ "$(field "$(expect 200 GET "/_/account/orgs/$name" "$ann")" name)" == "$name" ]] || fail "$name wasn't claimed"
done
echo "check-accounts: account, api and dl are claimable like any other name (by an operator)"
