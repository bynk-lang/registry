#!/usr/bin/env bash
# Organisation claims through the GitHub App, end to end (design
# 2026-12-13-github-claims.md, slice S2): serve the registry under `bynk dev`
# with a fake GitHub that is also a fake GitHub App (scripts/fake-github.py:
# the installation, the token endpoint and the membership endpoint, an App JWT
# it verifies as RS256 with `openssl`), and walk Section 8's claim list:
#
#   1. Claims that succeed: an organisation's owner (bound by the organisation's
#      id, an installation token minted for the claim, the membership asked for
#      by organisation id), the same claim repeated, a blocking claim, an owner
#      who has been renamed since signing in.
#   2. Refusals that change nothing, each with its status: a member, a pending
#      owner, a billing manager, a stranger (`403 not_owner`); no App, or a
#      suspended one (`409 app_not_installed`); a membership answer about
#      another organisation or another person (`409 github_changed`); GitHub
#      failing at each of the three calls, or answering `403` or `429` (`502
#      github`, never `not_owner`); a name held, a reserved name, a name no login
#      maps to, an owner named by a person (refused before GitHub is asked);
#      the eleventh check of an hour (`429`, GitHub not asked).
#   3. Ids, not names: a renamed organisation, a deleted one re-registered under
#      its old name, and an organisation's account that already holds a name.
#   4. Two owners of one organisation claiming at once: one binding, and the
#      reservation survives the loser's `taken`.
#   5. `bind`: an owner of an unbound organisation binds it; refusals as for a
#      claim, `409 already_bound` twice over, an operator's `forbidden`.
#   6. The App's secrets fail closed: `GITHUB_APP_ID` and `GITHUB_APP_PRIVATE_KEY`
#      unset, empty, blank or unparseable (an id that isn't digits; a key that is
#      not base64, not PKCS#8, not RSA, or the PEM itself): organisation claims
#      answer `503 github_app_unavailable`, nothing is signed or sent to GitHub,
#      and a claim of one's own login still works.
#   7. Nothing GitHub-shaped leaks: the private key (in any form it was given),
#      every installation token and every JWT the fake saw are in no answer
#      and no log.
#
#   BYNK=<path to bynk> scripts/check-claims.sh
#
# Needs the admission module (scripts/admission-module.sh), curl, openssl and
# python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
work="$(mktemp -d)"
# `bynk dev` runs under `setsid`, so stopping it takes its whole tree (wrangler,
# workerd) with it: a server left behind answers the next stretch's requests.
cleanup() {
  [[ -z "${dev_pid:-}" ]] || kill -- "-$dev_pid" 2>/dev/null || true
  [[ -z "${fake_pid:-}" ]] || kill "$fake_pid" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
export BYNK_HOME="$work/home"

[[ -f "$here/src/registry/bynk_registry_core.wasm" ]] || {
  echo "the admission module isn't built: run scripts/admission-module.sh" >&2
  exit 1
}

fail() {
  echo "check-claims: $*" >&2
  echo "--- bynk dev log ---" >&2
  tail -60 "$work/dev.log" >&2 || true
  exit 1
}
field() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"
}

# 1. The App's key, made as GitHub hands one out (a PKCS#1 PEM) and converted as
# the README says, and a fake GitHub that knows its public half.
app_id=424242
openssl genrsa -traditional -out "$work/app.pem" 2048 2>/dev/null
grep -q 'BEGIN RSA PRIVATE KEY' "$work/app.pem" || fail "openssl didn't make a PKCS#1 key"
openssl rsa -in "$work/app.pem" -pubout -out "$work/app.pub.pem" 2>/dev/null
app_key="$(openssl pkcs8 -topk8 -nocrypt -in "$work/app.pem" -outform DER | base64 -w0)"
python3 "$here/scripts/fake-github.py" "$work/fake.port" "$app_id" "$work/app.pub.pem" &
fake_pid=$!
for _ in $(seq 1 50); do [[ -s "$work/fake.port" ]] && break; sleep 0.1; done
github="http://127.0.0.1:$(cat "$work/fake.port")"

# 2. An empty registry with a delegate and an `api`, and one operator token.
"$bynk" registry init "$work/reg" --id bynk-fixture --key-out "$work/root.key" >/dev/null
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

# `serve [ID=<value|unset>] [KEY=<value|unset>]`: serve this tree on the shared
# state, with the App's id and key as given (default: the good ones). A value
# given as empty is set to empty, as `bynk deploy` sets an unset GitHub
# environment secret; `unset` is not set at all. Every stretch's log is kept, for
# the leak check.
logs=0
serve() {
  local vars=() id="$app_id" key="$app_key" v
  for v in "$@"; do
    case "$v" in
      ID=*) id="${v#ID=}" ;;
      KEY=*) key="${v#KEY=}" ;;
    esac
  done
  [[ "$id" == unset ]] || vars+=(--var "GITHUB_APP_ID:$id")
  [[ "$key" == unset ]] || vars+=(--var "GITHUB_APP_PRIVATE_KEY:$key")
  logs=$((logs + 1))
  rm -f "$work/ready.json"
  setsid "$bynk" dev "$here" --ready-json "$work/ready.json" -- \
    --persist-to "$persist" \
    --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
    --var "REGISTRY_SIGNING_PUBLIC:$public" \
    --var "REGISTRY_TOKENS:$operator_table" \
    --var "GITHUB_CLIENT_ID:fake-client" \
    --var "GITHUB_BASE:$github" \
    --var "GITHUB_API_BASE:$github" \
    "${vars[@]}" \
    >"$work/dev.$logs.log" 2>&1 &
  dev_pid=$!
  ln -sf "dev.$logs.log" "$work/dev.log"
  for _ in $(seq 1 120); do
    [[ -s "$work/ready.json" ]] && break
    kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.$logs.log" >&2; exit 1; }
    sleep 1
  done
  [[ -s "$work/ready.json" ]] || fail "bynk dev never became ready"
  url="$(grep -o 'http://[^"]*' "$work/ready.json" | sed -n 1p)"
}
stop() {
  kill -- "-$dev_pid" 2>/dev/null || true
  wait "$dev_pid" 2>/dev/null || true
  # Until nothing answers at the address any more.
  for _ in $(seq 1 60); do
    curl -s -o /dev/null --max-time 1 "$url/" || break
    sleep 0.5
  done
  dev_pid=
}

# `call <method> <path> <token|-> [json]`: the status, then the body, on two
# lines; every body is kept, for the leak check. The account limit is 60 a minute
# per address, so the address changes every 40 calls.
: >"$work/count"
: >"$work/all-bodies"
call() {
  local auth=() n
  echo . >>"$work/count"
  n="$(wc -l <"$work/count")"
  auth+=(-H "cf-connecting-ip: 10.9.$((n / 40)).$((n % 40 + 1))")
  [[ "$3" != "-" ]] && auth+=(-H "authorization: Bearer $3")
  if [[ $# -ge 4 ]]; then
    curl -s -o "$work/body" -w '%{http_code}' -X "$1" "${auth[@]}" -H 'content-type: application/json' --data "$4" "$url$2"
  else
    curl -s -o "$work/body" -w '%{http_code}' -X "$1" "${auth[@]}" "$url$2"
  fi
  echo
  cat "$work/body"
  cat "$work/body" >>"$work/all-bodies"
}
expect() { # expect <status> <method> <path> <token> [json]
  local want="$1"; shift
  local got; got="$(call "$@")"
  [[ "$(head -1 <<<"$got")" == "$want" ]] || fail "$2 $3: expected $want, got $got"
  tail -n +2 <<<"$got"
}
listing() { # listing <token>: `GET /_/account/orgs` as `name:role:blocked,…`
  python3 -c 'import json,sys; print(",".join("%s:%s:%s" % (o["name"], o["role"], str(o["blocked"]).lower()) for o in json.loads(sys.argv[1])))' "$(expect 200 GET /_/account/orgs "$1")"
}
fake() { # fake <what> <json>: bend the fake GitHub
  [[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST --data "$2" "$github/_fake/$1")" == 200 ]] || fail "the fake GitHub refused $1 $2"
}
sign_in() {
  local started poll answer
  started="$(expect 200 POST /_/account/login -)"
  poll="$(field "$started" poll)"
  expect 400 POST /_/account/login/poll - "{\"poll\":\"$poll\"}" >/dev/null
  answer="$(expect 200 POST /_/account/login/poll - "{\"poll\":\"$poll\"}")"
  field "$answer" token
}
sign_in_as() { fake next "{\"id\":$1}"; sign_in; }
# A fresh person (the fake's `u200` upwards) for each case, so no one is near the
# hour's limit on checks: `P_ID`, `P_LOGIN` and `P_TOKEN`.
next_u=200
person() {
  P_ID=$next_u
  P_LOGIN="u$next_u"
  next_u=$((next_u + 1))
  P_TOKEN="$(sign_in_as "$P_ID")"
}
org() { # org <id> <login> <installation|null> [suspended]: a GitHub organisation
  fake org "{\"id\":$1,\"login\":\"$2\",\"installation\":$3,\"suspended\":${4:-false}}"
}
member() { fake member "{\"org\":$1,\"user\":$2,\"role\":\"$3\",\"state\":\"${4:-active}\"}"; } # member <org> <user> <role> [state]
# A fresh person with `role` (and `state`) in a fresh organisation: `P_*` as above.
case_org() { # case_org <id> <login> <installation|null> <role|none> [state] [suspended]
  org "$1" "$2" "$3" "${6:-false}"
  person
  [[ "$4" == none ]] || member "$1" "$P_ID" "$4" "${5:-active}"
}
seen() { curl -s "$github/_fake/seen"; }
seen_count() { python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])[sys.argv[2]]))' "$(seen)" "$1"; }
error_of() { # error_of <status> <name> <token> <body> <code>: a claim refused, with its code
  local body; body="$(expect "$1" POST "/_/account/orgs/$2" "$3" "$4")"
  [[ "$(field "$body" error)" == "$5" ]] || fail "$3's claim of $2 wasn't $5: $body"
}
untouched() { # untouched <name> <token> <listing>: nothing of the name, and the person's list as it was
  expect 404 GET "/_/account/orgs/$1" "$2" >/dev/null
  [[ "$(listing "$2")" == "$3" ]] || fail "a refused claim of $1 changed the list: $(listing "$2"), not $3"
}
refused() { # refused <status> <code> <name> <token> [body]: refused, nothing changed
  local list body="${5:-}"
  [[ -n "$body" ]] || body='{"block":false}'
  list="$(listing "$4")"
  error_of "$1" "$3" "$4" "$body" "$2"
  untouched "$3" "$4" "$list"
}
refused_before_github() { # refused, and no request reached the App's endpoints
  local before after
  before="$(seen_count hits)"
  refused "$@"
  after="$(seen_count hits)"
  [[ "$before" == "$after" ]] || fail "the claim of $3 was refused only after the App's endpoints were asked ($before to $after requests)"
}

serve

# 4. Claims that succeed. An organisation's owner claims it: bound by the
# organisation's id, one installation token minted for the claim, and the
# membership asked for by the organisation's id and the owner's current login.
kim="$(sign_in_as 113)"
org 5001 acme 9001
member 5001 113 admin
member 5001 114 member
member 5001 118 admin
fake seenreset '{}'
claimed="$(expect 201 POST /_/account/orgs/acme "$kim" '{"block":false}')"
python3 - "$claimed" <<'PY' || fail "kim's claim of acme answered wrongly: $claimed"
import json, sys
v = json.loads(sys.argv[1])
assert v["org"] == "acme" and v["owner"] == "kim" and v["blocked"] is False, v
assert v["github"] == {"kind": "Some", "value": {"kind": "org", "id": 5001, "login": "acme"}}, v
PY
python3 - "$(seen)" <<'PY' || fail "the claim didn't ask GitHub as designed: $(seen)"
import json, sys
s = json.loads(sys.argv[1])
assert [c[0] for c in s["calls"]] == ["installation", "token", "membership"], s
assert s["calls"][0][1] == "acme", s
assert s["calls"][1][1] == "9001", s
# By organisation id, with the owner's login as GitHub has it now.
assert s["calls"][2][1:] == ["5001", "kim"], s
# One token for the claim; the App's JWT signed the other two requests.
assert len(s["tokens"]) == 1 and len(s["jwts"]) == 2, s
PY
view="$(expect 200 GET /_/account/orgs/acme "$kim")"
python3 - "$view" <<'PY' || fail "acme's view has no organisation binding: $view"
import json, sys
g = json.loads(sys.argv[1])["github"]["value"]
assert (g["kind"], g["id"], g["login"], g["state"]) == ("org", 5001, "acme", "current"), g
assert g["verifiedAt"] > 0 and "installation" not in json.dumps(g), g
PY
[[ "$(listing "$kim")" == "acme:owner:false" ]] || fail "kim's organisations are $(listing "$kim")"
# Repeating it is the same answer, with no second binding.
expect 200 POST /_/account/orgs/acme "$kim" '{"block":false}' >/dev/null
# `block` under the same proof: the owner of `shut` holds its name.
case_org 5002 shut 9002 admin
[[ "$(field "$(expect 201 POST /_/account/orgs/shut "$P_TOKEN" '{"block":true}')" blocked)" == True ]] || fail "the owner's blocking claim isn't blocked"
[[ "$(listing "$P_TOKEN")" == "shut:owner:true" ]] || fail "the blocking owner's organisations are $(listing "$P_TOKEN")"
# An owner renamed since signing in claims under the login GitHub has now (the
# membership is asked for by it), and is the registry owner under it.
case_org 5003 fresh-org 9003 admin
fake rename "{\"id\":$P_ID,\"login\":\"renamed$P_ID\"}"
claimed="$(expect 201 POST /_/account/orgs/fresh-org "$P_TOKEN" '{"block":false}')"
[[ "$(field "$claimed" owner)" == "renamed$P_ID" ]] || fail "a renamed owner's claim is under a stale login: $claimed"
python3 - "$(seen)" "renamed$P_ID" <<'PY' || fail "the membership of a renamed owner wasn't asked for by their current login"
import json, sys
assert json.loads(sys.argv[1])["calls"][-1][2] == sys.argv[2]
PY
echo "check-claims: an owner claims an organisation, bound by its id, with one installation token for the claim and the membership asked for by organisation id; a repeat is the same answer; a blocking claim needs the same proof; a renamed owner claims as they are now"

# 5. Refusals that change nothing, each with its own status.
case_org 5101 r-member 9101 member;            refused 403 not_owner r-member "$P_TOKEN"
case_org 5102 r-pending 9102 admin pending;    refused 403 not_owner r-pending "$P_TOKEN"
case_org 5103 r-billing 9103 billing_manager;  refused 403 not_owner r-billing "$P_TOKEN"
case_org 5104 r-stranger 9104 none;            refused 403 not_owner r-stranger "$P_TOKEN"
refused 403 not_owner r-stranger "$P_TOKEN" '{"block":true}'
case_org 5105 r-noapp null admin;              refused 409 app_not_installed r-noapp "$P_TOKEN"
case_org 5106 r-frozen 9106 admin active true;        refused 409 app_not_installed r-frozen "$P_TOKEN"
body="$(expect 409 POST /_/account/orgs/r-noapp "$P_TOKEN" '{"block":false}')"
[[ "$(field "$body" message)" == *"isn't installed on \`r-noapp\`"* ]] || fail "the app_not_installed message is wrong: $body"
# An answer about another organisation or another person is never believed.
case_org 5107 r-orgbent 9107 admin
fake orgbend '{"id":5107,"membership_org":9999}'
refused 409 github_changed r-orgbent "$P_TOKEN"
case_org 5108 r-userbent 9108 admin
fake orgbend '{"id":5108,"membership_user":4242}'
refused 409 github_changed r-userbent "$P_TOKEN"
# GitHub failing at each of the three calls: `502 github`, never not_owner or
# not-installed; a 403 (the App lacks the permission) and a 429 are GitHub's too.
down=5200
for at in installation token membership; do
  down=$((down + 1))
  case_org "$down" "r-down-$at" "$((down + 4000))" admin
  down_id=$down
  fake orgfault "{\"id\":$down_id,\"at\":\"$at\",\"status\":500}"
  refused 502 github "r-down-$at" "$P_TOKEN"
  # Once GitHub answers again, the same claim goes through.
  fake orgfault "{\"id\":$down_id,\"at\":\"$at\",\"status\":null}"
  expect 201 POST "/_/account/orgs/r-down-$at" "$P_TOKEN" '{"block":false}' >/dev/null
done
case_org 5211 r-forbidden 9211 admin
fake orgfault '{"id":5211,"at":"membership","status":403,"body":{"message":"Resource not accessible by integration"}}'
refused 502 github r-forbidden "$P_TOKEN"
case_org 5212 r-limited 9212 admin
fake orgfault '{"id":5212,"at":"installation","status":429,"body":{"message":"rate limit"}}'
refused 502 github r-limited "$P_TOKEN"
case_org 5213 r-token403 9213 admin
fake orgfault '{"id":5213,"at":"token","status":403,"body":{"message":"nope"}}'
refused 502 github r-token403 "$P_TOKEN"
echo "check-claims: a member, a pending owner, a billing manager, a stranger, no App, a suspended one, answers about another organisation or person, and GitHub failing, refusing or limiting at each call are refused, and change nothing"

# Refused before GitHub's App is asked, so a flood of them costs it nothing: a
# name held, a reserved name, a name no login maps to, an owner named by a person.
expect 201 POST /_/account/orgs/held-org "$operator" '{"block":false,"owner":"ann"}' >/dev/null
case_org 5301 held-org 9301 admin;   refused_before_github 409 taken held-org "$P_TOKEN"
case_org 5302 bynk-lang 9302 admin;  refused_before_github 403 reserved bynk-lang "$P_TOKEN"
case_org 5303 7up 9303 admin;        refused_before_github 400 unmappable 7up "$P_TOKEN"
case_org 5304 owner-named 9304 admin
refused_before_github 403 forbidden owner-named "$P_TOKEN" "{\"block\":false,\"owner\":\"$P_LOGIN\"}"
# An operator claims a reserved name for its real owner, unbound.
expect 201 POST /_/account/orgs/bynk-lang "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
[[ "$(field "$(expect 200 GET /_/account/orgs/bynk-lang "$P_TOKEN")" github)" == "{'kind': 'None'}" ]] || fail "an operator's claim shows a binding"
echo "check-claims: a held name, a reserved name, a name no login maps to and an owner named by a person are refused before GitHub is asked; an operator still claims a reserved name, unbound"

# The hour's checks: ten, then `429 rate_limited` with GitHub not asked; another
# person is unaffected.
person
for i in $(seq 0 9); do
  error_of 409 "no-such-org-$i" "$P_TOKEN" '{"block":false}' app_not_installed
done
before="$(seen_count hits)"
error_of 429 no-such-org-10 "$P_TOKEN" '{"block":false}' rate_limited
[[ "$before" == "$(seen_count hits)" ]] || fail "a claim over the hour's limit still asked GitHub"
error_of 429 no-such-org-11 "$P_TOKEN" '{"block":true}' rate_limited
untouched no-such-org-10 "$P_TOKEN" ""
person
error_of 409 no-such-org-12 "$P_TOKEN" '{"block":false}' app_not_installed
echo "check-claims: a person's eleventh GitHub check of the hour is 429 rate_limited and asks GitHub nothing; another person is unaffected"

# 6. Ids, not names. `acme` (5001) is renamed on GitHub: its owners can't claim
# the new name (the account already holds `acme`), and the registry's `acme` is
# bound to 5001 still. Someone else registers a new `acme` (6001) with the App:
# `taken`, before GitHub is asked. The old one is deleted: the same.
fake orgrename '{"id":5001,"login":"acme-labs"}'
refused 409 already_bound acme-labs "$kim"
person; member 5001 "$P_ID" admin
refused 409 already_bound acme-labs "$P_TOKEN"
org 6001 acme 9601
person; member 6001 "$P_ID" admin
refused_before_github 409 taken acme "$P_TOKEN"
fake orgdrop '{"id":5001}'
refused_before_github 409 taken acme "$P_TOKEN"
python3 - "$(expect 200 GET /_/account/orgs/acme "$kim")" <<'PY' || fail "acme moved after a rename and a re-registration"
import json, sys
v = json.loads(sys.argv[1])
assert v["owner"]["login"] == "kim" and v["github"]["value"]["id"] == 5001, v
PY
echo "check-claims: a renamed organisation can't claim a second name, and a recreated one can't take the old name: the binding is by id"

# 7. Two owners of one organisation claiming at once: one binding, and the
# loser's \`taken\` leaves the winner's reservation alone.
case_org 5600 twin 9600 admin
first_token="$P_TOKEN"; first_id="$P_ID"
person; member 5600 "$P_ID" admin
second_token="$P_TOKEN"; second_id="$P_ID"
pids=()
for who in first second; do
  token_var="${who}_token"
  curl -s -o "$work/$who.body" -w '%{http_code}' -X POST -H "authorization: Bearer ${!token_var}" -H 'content-type: application/json' \
    -H "cf-connecting-ip: 10.8.$RANDOM.1" --data '{"block":false}' "$url/_/account/orgs/twin" >"$work/$who.status" &
  pids+=($!)
done
wait "${pids[@]}"
statuses="$(sort "$work/first.status" "$work/second.status" | tr '\n' ' ')"
[[ "$statuses" == "201 409 " ]] || fail "two owners claiming at once answered $statuses, not one 201 and one 409"
cat "$work/first.body" "$work/second.body" >>"$work/all-bodies"
if [[ "$(cat "$work/first.status")" == 201 ]]; then
  winner="$first_token"; loser="$second_token"; loser_body="$work/second.body"
else
  winner="$second_token"; loser="$first_token"; loser_body="$work/first.body"
fi
[[ "$(field "$(cat "$loser_body")" error)" == taken ]] || fail "the loser's answer wasn't taken: $(cat "$loser_body")"
python3 - "$(expect 200 GET /_/account/orgs/twin "$winner")" <<'PY' || fail "the winner of the race isn't bound to twin"
import json, sys
v = json.loads(sys.argv[1])
assert v["github"]["value"]["id"] == 5600, v
PY
expect 404 GET /_/account/orgs/twin "$loser" >/dev/null
# The reservation is still the winner's: the organisation renamed, neither owner
# may claim the new name, since the account holds `twin` (a deleted reservation
# would let the new claim through).
fake orgrename '{"id":5600,"login":"twin-two"}'
error_of 409 twin-two "$winner" '{"block":false}' already_bound
error_of 409 twin-two "$loser" '{"block":false}' already_bound
expect 404 GET /_/account/orgs/twin-two "$winner" >/dev/null
echo "check-claims: two owners of one organisation claiming at once leave one binding, and the loser's taken leaves the reservation intact"

# 8. `bind`: an owner of an unbound organisation binds it, by the same proof.
person; legacy_owner="$P_TOKEN"; legacy_id="$P_ID"; legacy_login="$P_LOGIN"
org 5700 legacy 9700; member 5700 "$legacy_id" admin
expect 201 POST /_/account/orgs/legacy "$operator" "{\"block\":false,\"owner\":\"$legacy_login\"}" >/dev/null
expect 401 POST /_/account/orgs/legacy/bind - >/dev/null
bound="$(expect 200 POST /_/account/orgs/legacy/bind "$legacy_owner")"
python3 - "$bound" "$legacy_login" <<'PY' || fail "the bind answered wrongly: $bound"
import json, sys
v = json.loads(sys.argv[1])
assert v["org"] == "legacy" and v["owner"] == sys.argv[2], v
assert v["github"] == {"kind": "Some", "value": {"kind": "org", "id": 5700, "login": "legacy"}}, v
PY
python3 - "$(expect 200 GET /_/account/orgs/legacy "$legacy_owner")" <<'PY' || fail "legacy isn't bound after the bind"
import json, sys
assert json.loads(sys.argv[1])["github"]["value"]["id"] == 5700
PY
# One way: bound already is `409 already_bound`, and GitHub isn't asked.
before="$(seen_count hits)"
[[ "$(field "$(expect 409 POST /_/account/orgs/legacy/bind "$legacy_owner")" error)" == already_bound ]] || fail "a second bind wasn't already_bound"
[[ "$before" == "$(seen_count hits)" ]] || fail "a bind that was refused as already bound asked GitHub"
# Refusals, each leaving the organisation unbound.
unbound() { python3 -c 'import json,sys; assert json.loads(sys.argv[1])["github"] == {"kind": "None"}, sys.argv[1]' "$(expect 200 GET "/_/account/orgs/$1" "$2")" || fail "$1 is bound after a refused bind"; }
bind_refused() { # bind_refused <status> <code> <name> <token>
  local body; body="$(expect "$1" POST "/_/account/orgs/$3/bind" "$4")"
  [[ "$(field "$body" error)" == "$2" ]] || fail "bind of $3 wasn't $2: $body"
}
# A registry owner who is only a member of the GitHub organisation.
case_org 5701 legacy-member 9701 member
expect 201 POST /_/account/orgs/legacy-member "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
bind_refused 403 not_owner legacy-member "$P_TOKEN"; unbound legacy-member "$P_TOKEN"
# Not the registry's owner (a stranger, and a member the owner added), and no such name.
person; stranger="$P_TOKEN"
bind_refused 403 forbidden legacy-member "$stranger"
bind_refused 404 not_found no-legacy "$stranger"
# The App isn't installed on the organisation the owner owns.
case_org 5702 legacy-noapp null admin
expect 201 POST /_/account/orgs/legacy-noapp "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
bind_refused 409 app_not_installed legacy-noapp "$P_TOKEN"; unbound legacy-noapp "$P_TOKEN"
# GitHub failing.
case_org 5703 legacy-down 9703 admin
expect 201 POST /_/account/orgs/legacy-down "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
fake orgfault '{"id":5703,"at":"token","status":500}'
bind_refused 502 github legacy-down "$P_TOKEN"; unbound legacy-down "$P_TOKEN"
fake orgfault '{"id":5703,"at":"token","status":null}'
expect 200 POST /_/account/orgs/legacy-down/bind "$P_TOKEN" >/dev/null
# A reserved name is an operator's to bind, and an operator can't bind as a person.
person
expect 201 POST /_/account/orgs/bynk-held "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
bind_refused 403 reserved bynk-held "$P_TOKEN"; unbound bynk-held "$P_TOKEN"
bind_refused 403 forbidden legacy-member "$operator"
# A personal name binds to its owner's login with no App.
person
expect 201 POST "/_/account/orgs/$P_LOGIN" "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
before="$(seen_count hits)"
python3 - "$(expect 200 POST "/_/account/orgs/$P_LOGIN/bind" "$P_TOKEN")" "$P_ID" <<'PY' || fail "a personal bind answered wrongly"
import json, sys
g = json.loads(sys.argv[1])["github"]["value"]
assert g["kind"] == "user" and g["id"] == int(sys.argv[2]), g
PY
[[ "$before" == "$(seen_count hits)" ]] || fail "a personal bind asked the App's endpoints"
# One account, one name: the organisation renamed, its new name can't be bound.
fake orgrename '{"id":5700,"login":"legacy-new"}'
expect 201 POST /_/account/orgs/legacy-new "$operator" "{\"block\":false,\"owner\":\"$legacy_login\"}" >/dev/null
bind_refused 409 already_bound legacy-new "$legacy_owner"; unbound legacy-new "$legacy_owner"
echo "check-claims: an owner binds an unbound organisation (or their own login's name) by the same proof as a claim; refusals leave it unbound; bound is one way, one name to an account"

# 9. A claim by cookie is the web sign-in's, and `check-cookie-routes.sh` holds
# the list of routes that take one; a bearer decides when one is sent (tests/web.bynk).

# 10. The App's secrets fail closed: nothing is signed or sent, organisation
# claims are 503, and a claim of one's own login still works.
stop
ed_key="$(openssl genpkey -algorithm ed25519 -outform DER 2>/dev/null | base64 -w0)"
pem8_key="$(openssl pkcs8 -topk8 -nocrypt -in "$work/app.pem" -outform PEM | base64 -w0)"
public_key="$(openssl rsa -in "$work/app.pub.pem" -pubin -outform DER 2>/dev/null | base64 -w0)"
org 5800 unavailable 9800
variant() { # variant <label> <serve args…>: organisation claims 503, nothing sent to GitHub's App endpoints
  local label="$1" before list; shift
  serve "$@"
  before="$(seen_count hits)"
  person; member 5800 "$P_ID" admin
  list="$(listing "$P_TOKEN")"
  error_of 503 unavailable "$P_TOKEN" '{"block":false}' github_app_unavailable
  error_of 503 unavailable "$P_TOKEN" '{"block":true}' github_app_unavailable
  untouched unavailable "$P_TOKEN" "$list"
  [[ "$before" == "$(seen_count hits)" ]] || fail "$label: something was sent to GitHub's App endpoints"
  # A claim of one's own login needs no App.
  person
  expect 201 POST "/_/account/orgs/$P_LOGIN" "$P_TOKEN" '{"block":false}' >/dev/null
  stop
}
main_seen="$(seen)"
fake seenreset '{}'
variant "key unset" KEY=unset
variant "key empty" KEY=
variant "key blank" "KEY=   "
variant "key not base64" 'KEY=not base64 !!'
variant "key base64 of junk" "KEY=$(printf 'garbage, not a key' | base64 -w0)"
variant "key the PEM, base64 again (the conversion without DER)" "KEY=$pem8_key"
variant "key an Ed25519 key" "KEY=$ed_key"
variant "key the public half" "KEY=$public_key"
variant "id unset" ID=unset
variant "id empty" ID=
variant "id blank" "ID=   "
variant "id not digits" ID=abc
variant "id with a space" "ID=12 34"
[[ "$(seen_count jwts)" == 0 && "$(seen_count hits)" == 0 && "$(seen_count tokens)" == 0 ]] || fail "an unusable App sent something: $(seen)"
echo "check-claims: with the App's id or key unset, empty, blank or unparseable, organisation claims are 503 github_app_unavailable, nothing is signed or sent to GitHub, and a claim of one's own login still works"

# 11. Nothing GitHub-shaped leaked: the key (every form given), every
# installation token and every JWT the fake saw are in no answer and no log.
python3 - "$work" "$app_key" "$pem8_key" "$(cat "$work/app.pem")" "$main_seen" <<'PY' || fail "a secret reached an answer or a log"
import glob, json, re, sys
work, *keys, seen = sys.argv[1:]
seen = json.loads(seen)
haystack = open(f"{work}/all-bodies").read() + "".join(open(p).read() for p in glob.glob(f"{work}/dev.*.log"))
needles = [k for k in keys if k] + seen["tokens"] + seen["jwts"]
# The key is looked for by pieces too, in each form.
for k in keys:
    needles += [k[i:i + 40] for i in range(0, len(k) - 40, 40)]
needles += ["BEGIN RSA PRIVATE KEY", "BEGIN PRIVATE KEY", "ghs_fake", "eyJhbGciOiJSUzI1NiI"]
assert seen["tokens"], "the fake minted no tokens: the leak check proves nothing"
for n in needles:
    assert n not in haystack, f"{n[:12]}… is in an answer or a log"
PY
echo "check-claims: the private key, every installation token and every App JWT are in no answer and no log"
