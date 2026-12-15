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
#   8. The lifecycle (slice S3), through the daily sweep (`bynk dev`'s cron, a tick
#      at a time): an owner removed from GitHub (their tokens end, their
#      management is refused, members and publishing carry on, and a current owner
#      adopts the name through `verify`, which removes a trusted publisher outside
#      the account); an uninstalled App (management refused, tokens kept inside
#      the grace, a reinstall under a new installation id and `verify` restore
#      it); a rename (the login is refreshed by id, the name stays); a deleted
#      account, and its name registered anew (nothing inherited); GitHub failing
#      (nothing changes); a tick checks at most ten organisations, and a pass
#      run twice changes nothing; the operator's `bind` and `owner` routes and
#      their refusals. The 24-hour freshness and the seven-day grace need a
#      clock, so tests/lifecycle.bynk proves those.
#   9. The bounds (slice S4): the twenty-name limit (`429 claim_limit` before
#      GitHub is asked), raised only by an operator, and the list of 100 with
#      `truncated`.
#  10. Teams (slice S5): an owner names GitHub teams (refused for a member, a
#      team of another organisation, GitHub failing, the App gone, an unbound
#      name, a fourth team); a team member mints, checked live by ids with no
#      membership added, and a person who left the team, is pending or is not in
#      the organisation can't; GitHub failing at each call refuses the mint and
#      mints nothing; a renamed team is followed by its id; the sweep ends the
#      tokens of a person who left their team, or whose team was deleted, and no
#      one else's; removing a team ends the tokens it minted.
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
    --persist-to "$persist" --test-scheduled \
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
  python3 -c 'import json,sys; print(",".join("%s:%s:%s" % (o["name"], o["role"], str(o["blocked"]).lower()) for o in json.loads(sys.argv[1])["orgs"]))' "$(expect 200 GET /_/account/orgs "$1")"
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

# 9. The lifecycle (slice S3), through the daily sweep. `bynk dev` serves each
# cron at `/__scheduled?cron=<expression>`; one tick checks at most ten
# organisations, a pass starts a day after the last, so GitHub is changed for
# every scenario first and the pass is run once. The 24-hour freshness before
# management and the seven-day grace for an uninstalled App need a clock:
# tests/lifecycle.bynk proves those.
tick() { curl -s -o /dev/null "$url/__scheduled?cron=47+*+*+*+*"; }
mint() { # mint <org> <token>: a publish token, as `secret id`
  python3 -c 'import json,sys; m=json.loads(sys.argv[1]); print(m["token"], m["info"]["id"])' "$(expect 201 POST "/_/account/orgs/$1/tokens" "$2" '{"can":["publish"],"days":30,"note":"e2e"}')"
}
publish_status() { # publish_status <org> <token>: the publish API's answer to a token that gets no further than its checks
  curl -s -o /dev/null -w '%{http_code}' -X PUT -H "authorization: Bearer $2" -H 'content-type: application/vnd.bynk.tree-v1' \
    -H "cf-connecting-ip: 10.7.$RANDOM.1" --data 'not a tree' "$url/_/api/$1/probe/1.0.0"
}
works() { [[ "$(publish_status "$1" "$2")" != 401 ]] || fail "$1: a token that should publish was refused"; }
ended() { [[ "$(publish_status "$1" "$2")" == 401 ]] || fail "$1: a token that should have ended still publishes"; }
gh_view() { # gh_view <org> <token>: `state login id verifiedAt` of the binding
  python3 -c 'import json,sys; g=json.loads(sys.argv[1])["github"]["value"]; print(g["state"], g["login"], g["id"], g["verifiedAt"])' "$(expect 200 GET "/_/account/orgs/$1" "$2")"
}
gh_state() { read -r s _ <<<"$(gh_view "$@")"; echo "$s"; }
gh_login() { read -r _ l _ <<<"$(gh_view "$@")"; echo "$l"; }
code_of() { field "$1" error; }
repo_ids() { python3 -c 'import json,sys; print(",".join(sorted(p["repository"] for p in json.loads(sys.argv[1])["trusted"])))' "$(expect 200 GET "/_/account/orgs/$1" "$2")"; }
hits_now() { seen_count calls; }

# The scenarios, each bound through the App, each with an owner's token.
# lapse-a: the owner leaves GitHub; a member, a trusted publisher inside the
# account and one outside it, and a second current owner who adopts.
fake repo '{"id":777,"owner":5901}'
fake repo '{"id":888,"owner":9999}'
case_org 5901 lapse-a 9901 admin
a_owner="$P_TOKEN"; a_owner_id="$P_ID"
expect 201 POST /_/account/orgs/lapse-a "$a_owner" '{"block":false}' >/dev/null
person; a_member="$P_TOKEN"; a_member_login="$P_LOGIN"
expect 200 PUT "/_/account/orgs/lapse-a/members/$a_member_login" "$a_owner" >/dev/null
read -r a_owner_tok _ < <(mint lapse-a "$a_owner")
read -r a_member_tok _ < <(mint lapse-a "$a_member")
expect 201 POST /_/account/orgs/lapse-a/trusted "$a_owner" '{"repository":"conformance-fixture/widgets","workflow":".github/workflows/release.yml","can":["publish"]}' >/dev/null
expect 201 POST /_/account/orgs/lapse-a/trusted "$a_owner" '{"repository":"conformance-fixture/gadgets","workflow":".github/workflows/release.yml","can":["publish"]}' >/dev/null
[[ "$(repo_ids lapse-a "$a_owner")" == "conformance-fixture/gadgets,conformance-fixture/widgets" ]] || fail "lapse-a's trusted publishers aren't both listed"
person; a_adopter="$P_TOKEN"; a_adopter_id="$P_ID"; a_adopter_login="$P_LOGIN"; member 5901 "$a_adopter_id" admin
# lapse-b: the App is uninstalled.
case_org 5902 lapse-b 9902 admin; b_owner="$P_TOKEN"
expect 201 POST /_/account/orgs/lapse-b "$b_owner" '{"block":false}' >/dev/null
read -r b_tok _ < <(mint lapse-b "$b_owner")
# lapse-c: renamed on GitHub.
case_org 5903 lapse-c 9903 admin; c_owner="$P_TOKEN"
expect 201 POST /_/account/orgs/lapse-c "$c_owner" '{"block":false}' >/dev/null
# lapse-d: deleted on GitHub, and its name registered anew.
case_org 5904 lapse-d 9904 admin; d_owner="$P_TOKEN"
expect 201 POST /_/account/orgs/lapse-d "$d_owner" '{"block":false}' >/dev/null
read -r d_tok _ < <(mint lapse-d "$d_owner")
# lapse-e: GitHub fails at the membership while its owner has in fact left.
case_org 5905 lapse-e 9905 admin; e_owner="$P_TOKEN"; e_id="$P_ID"
expect 201 POST /_/account/orgs/lapse-e "$e_owner" '{"block":false}' >/dev/null
read -r e_tok _ < <(mint lapse-e "$e_owner")
# lapse-g: a personal name, its person renamed.
person; g_token="$P_TOKEN"; g_id="$P_ID"; g_login="$P_LOGIN"
expect 201 POST "/_/account/orgs/$g_login" "$g_token" '{"block":false}' >/dev/null
# lapse-f: untouched, the last in the directory.
case_org 5906 lapse-f 9906 admin; f_owner="$P_TOKEN"
expect 201 POST /_/account/orgs/lapse-f "$f_owner" '{"block":false}' >/dev/null
read -r f_tok _ < <(mint lapse-f "$f_owner")
read -r f_state f_login f_id f_verified <<<"$(gh_view lapse-f "$f_owner")"
[[ "$f_state" == current ]] || fail "lapse-f starts as $f_state"
works lapse-a "$a_owner_tok"; works lapse-a "$a_member_tok"; works lapse-b "$b_tok"; works lapse-d "$d_tok"; works lapse-e "$e_tok"

# lapse-t (slice S5, teams): its owner names GitHub teams; people in them mint
# without being members, checked live by ids; GitHub failing refuses the mint;
# a renamed team is followed by its id. Before the pass one person leaves a team
# and another's team is deleted: the pass ends exactly their tokens.
token_count() { python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["tokens"]))' "$(expect 200 GET "/_/account/orgs/$1" "$2")"; }
team_ids() { python3 -c 'import json,sys; print(",".join(str(t["id"]) for t in sorted(json.loads(sys.argv[1])["teams"], key=lambda t: t["id"])))' "$(expect 200 GET "/_/account/orgs/$1" "$2")"; }
team_slugs() { python3 -c 'import json,sys; print(",".join(t["slug"] for t in sorted(json.loads(sys.argv[1])["teams"], key=lambda t: t["id"])))' "$(expect 200 GET "/_/account/orgs/$1" "$2")"; }
member_count() { python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["members"]))' "$(expect 200 GET "/_/account/orgs/$1" "$2")"; }
in_team() { # in_team <org id> <team id> [role] [state]: a fresh person, in the organisation and the team: `P_*`
  person
  member "$1" "$P_ID" member
  fake teammember "{\"team\":$2,\"user\":$P_ID,\"role\":\"${3:-member}\",\"state\":\"${4:-active}\"}"
}
team_refused() { # team_refused <status> <code> <why>: a fresh member of the release team can't mint, and nothing is minted
  local before got
  in_team 5907 7701
  before="$(token_count lapse-t "$t_owner")"
  got="$(call POST /_/account/orgs/lapse-t/tokens "$P_TOKEN" '{"can":["publish"],"days":1,"note":"e2e"}')"
  [[ "$(head -1 <<<"$got")" == "$1" && "$(field "$(tail -n +2 <<<"$got")" error)" == "$2" ]] || fail "a team member's mint with $3 wasn't $1 $2: $got"
  [[ "$(token_count lapse-t "$t_owner")" == "$before" ]] || fail "a refused team mint ($3) minted a token"
}
org 5907 lapse-t 9907
person; t_owner="$P_TOKEN"; t_owner_id="$P_ID"; member 5907 "$t_owner_id" admin
expect 201 POST /_/account/orgs/lapse-t "$t_owner" '{"block":false}' >/dev/null
read -r t_owner_tok _ < <(mint lapse-t "$t_owner")
org 5908 elsewhere-co 9908
fake team '{"id":7701,"org":5907,"slug":"release"}'
fake team '{"id":7702,"org":5907,"slug":"docs"}'
fake team '{"id":7703,"org":5907,"slug":"ops"}'
fake team '{"id":7704,"org":5907,"slug":"extra"}'
fake team '{"id":7801,"org":5908,"slug":"theirs"}'
# Naming a team: refusals first, each changing nothing. The owner is held to ten
# GitHub checks an hour, so the ones that are about GitHub, not the person, are an
# operator's (who names as any owner would, and spends only the shared budget).
in_team 5907 7701; t_stay="$P_TOKEN"; t_stay_id="$P_ID"; t_stay_login="$P_LOGIN"
expect 401 PUT /_/account/orgs/lapse-t/teams/release - >/dev/null
[[ "$(code_of "$(expect 403 PUT /_/account/orgs/lapse-t/teams/release "$t_stay")")" == forbidden ]] || fail "a team member named a team"
[[ "$(code_of "$(expect 404 PUT /_/account/orgs/lapse-t/teams/theirs "$t_owner")")" == not_found ]] || fail "a team of another organisation was named"
fake teambend '{"id":7701,"org":5908}'
[[ "$(code_of "$(expect 409 PUT /_/account/orgs/lapse-t/teams/release "$operator")")" == github_changed ]] || fail "a team answering as another organisation's wasn't github_changed"
fake teambend '{"id":7701,"org":null}'
for status in 500 403 429; do
  fake teamfault "{\"id\":7701,\"at\":\"team\",\"status\":$status}"
  [[ "$(code_of "$(expect 502 PUT /_/account/orgs/lapse-t/teams/release "$operator")")" == github ]] || fail "naming with the team lookup answering $status wasn't 502 github"
  fake teamfault '{"id":7701,"at":"team","status":null}'
done
fake orgfault '{"id":5907,"at":"token","status":500}'
[[ "$(code_of "$(expect 502 PUT /_/account/orgs/lapse-t/teams/release "$operator")")" == github ]] || fail "naming with the installation token failing wasn't 502 github"
fake orgfault '{"id":5907,"at":"token","status":null}'
fake orgfault '{"id":5907,"at":"account","status":500}'
[[ "$(code_of "$(expect 502 PUT /_/account/orgs/lapse-t/teams/release "$operator")")" == github ]] || fail "naming with the organisation's account failing wasn't 502 github"
fake orgfault '{"id":5907,"at":"account","status":null}'
org 5907 lapse-t null
[[ "$(code_of "$(expect 409 PUT /_/account/orgs/lapse-t/teams/release "$operator")")" == app_not_installed ]] || fail "naming with the App uninstalled wasn't app_not_installed"
org 5907 lapse-t 9907
person; expect 201 POST /_/account/orgs/lapse-u "$operator" "{\"block\":false,\"owner\":\"$P_LOGIN\"}" >/dev/null
[[ "$(code_of "$(expect 409 PUT /_/account/orgs/lapse-u/teams/release "$P_TOKEN")")" == not_bound ]] || fail "an unbound organisation named a team"
[[ -z "$(team_ids lapse-t "$t_owner")" ]] || fail "a refused naming left a team: $(team_ids lapse-t "$t_owner")"
# Named: resolved to its id and organisation's, kept by them; again changes nothing; at most three.
named="$(expect 200 PUT /_/account/orgs/lapse-t/teams/release "$t_owner")"
[[ "$(field "$named" id)" == 7701 && "$(field "$named" slug)" == release ]] || fail "naming the release team answered wrongly: $named"
expect 200 PUT /_/account/orgs/lapse-t/teams/release "$t_owner" >/dev/null
expect 200 PUT /_/account/orgs/lapse-t/teams/docs "$t_owner" >/dev/null
expect 200 PUT /_/account/orgs/lapse-t/teams/ops "$t_owner" >/dev/null
[[ "$(code_of "$(expect 409 PUT /_/account/orgs/lapse-t/teams/extra "$t_owner")")" == teams_full ]] || fail "a fourth team wasn't teams_full"
[[ "$(team_ids lapse-t "$t_owner")" == 7701,7702,7703 ]] || fail "lapse-t's teams are $(team_ids lapse-t "$t_owner")"
# A team member mints, checked live; no one is added, and the person's list is empty.
fake seenreset '{}'
read -r t_stay_tok _ < <(mint lapse-t "$t_stay")
python3 - "$(seen)" "$t_stay_login" <<'PY' || fail "a team member's mint wasn't checked live, by ids: $(seen)"
import json, sys
s = json.loads(sys.argv[1])
calls = [tuple(c) for c in s["calls"]]
assert ("teammembership", "lapse-t", "release", sys.argv[2]) in calls, calls
assert any(c[0] == "membership" and c[1] == "5907" for c in calls), calls
assert any(c[0] == "token" for c in calls), calls
PY
works lapse-t "$t_stay_tok"
[[ "$(member_count lapse-t "$t_owner")" == 1 ]] || fail "a team member became a member of lapse-t"
[[ -z "$(listing "$t_stay")" ]] || fail "a team member's list isn't empty: $(listing "$t_stay")"
in_team 5907 7701 maintainer; read -r t_max_tok _ < <(mint lapse-t "$P_TOKEN")
in_team 5907 7701; t_leaver="$P_TOKEN"; t_leaver_id="$P_ID"; read -r t_leaver_tok _ < <(mint lapse-t "$t_leaver")
in_team 5907 7702; read -r t_docs_tok _ < <(mint lapse-t "$P_TOKEN")
in_team 5907 7703; t_ops="$P_TOKEN"; read -r t_ops_tok _ < <(mint lapse-t "$t_ops")
works lapse-t "$t_max_tok"; works lapse-t "$t_leaver_tok"; works lapse-t "$t_docs_tok"; works lapse-t "$t_ops_tok"
# A person who is not in the team, or whose membership is pending, can't, and
# neither can someone outside the organisation: all the same refusal as a stranger's.
person; member 5907 "$P_ID" member
[[ "$(code_of "$(expect 404 POST /_/account/orgs/lapse-t/tokens "$P_TOKEN" '{"can":["publish"],"days":1,"note":"x"}')")" == not_found ]] || fail "an organisation member outside the teams minted"
in_team 5907 7701 member pending
[[ "$(code_of "$(expect 404 POST /_/account/orgs/lapse-t/tokens "$P_TOKEN" '{"can":["publish"],"days":1,"note":"x"}')")" == not_found ]] || fail "a pending team member minted"
person; fake teammember "{\"team\":7701,\"user\":$P_ID}"
[[ "$(code_of "$(expect 404 POST /_/account/orgs/lapse-t/tokens "$P_TOKEN" '{"can":["publish"],"days":1,"note":"x"}')")" == not_found ]] || fail "a team member who isn't in the organisation minted"
# GitHub failing refuses the mint, whatever fails, and mints nothing.
for status in 500 403 429; do
  fake teamfault "{\"id\":7701,\"at\":\"team\",\"status\":$status}"; team_refused 502 github "the team lookup answering $status"; fake teamfault '{"id":7701,"at":"team","status":null}'
  fake teamfault "{\"id\":7701,\"at\":\"membership\",\"status\":$status}"; team_refused 502 github "the team membership answering $status"; fake teamfault '{"id":7701,"at":"membership","status":null}'
done
fake orgfault '{"id":5907,"at":"token","status":500}'; team_refused 502 github "the installation token failing"; fake orgfault '{"id":5907,"at":"token","status":null}'
fake orgfault '{"id":5907,"at":"token","status":404}'; team_refused 409 app_not_installed "the installation gone"; fake orgfault '{"id":5907,"at":"token","status":null}'
fake orgfault '{"id":5907,"at":"account","status":500}'; team_refused 502 github "the organisation's account failing"; fake orgfault '{"id":5907,"at":"account","status":null}'
fake orgfault '{"id":5907,"at":"membership","status":403}'; team_refused 502 github "the organisation membership refused"; fake orgfault '{"id":5907,"at":"membership","status":null}'
fake orgbend '{"id":5907,"membership_user":1}'; team_refused 409 github_changed "the membership answering about another person"; fake orgbend '{"id":5907}'
fake orgbend '{"id":5907,"membership_org":1}'; team_refused 409 github_changed "the membership answering about another organisation"; fake orgbend '{"id":5907}'
fake teambend '{"id":7701,"org":5908}'; team_refused 502 github "the team answering as another organisation's"; fake teambend '{"id":7701,"org":null}'
# A renamed team is followed by its id: the next mint finds it through the list
# and records the new slug; the old slug is a 404 on GitHub.
fake teamrename '{"id":7701,"slug":"shipping"}'
[[ "$(team_slugs lapse-t "$t_owner")" == release,docs,ops ]] || fail "the slugs before the rename are $(team_slugs lapse-t "$t_owner")"
fake seenreset '{}'
read -r t_stay_tok2 _ < <(mint lapse-t "$t_stay")
works lapse-t "$t_stay_tok2"
python3 - "$(seen)" "$t_stay_login" <<'PY' || fail "a renamed team wasn't followed by its id: $(seen)"
import json, sys
calls = [tuple(c) for c in json.loads(sys.argv[1])["calls"]]
assert ("team", "lapse-t", "release") in calls and ("teams", "lapse-t", "1") in calls, calls
assert ("teammembership", "lapse-t", "shipping", sys.argv[2]) in calls, calls
PY
[[ "$(team_slugs lapse-t "$t_owner")" == shipping,docs,ops ]] || fail "the renamed slug wasn't kept: $(team_slugs lapse-t "$t_owner")"
echo "check-claims: an owner names a team (refused for a member, another organisation's team, GitHub failing, the App gone, an unbound name, a fourth); a team member mints, live and by ids, with no membership; GitHub failing refuses the mint; a renamed team is followed by its id"

# GitHub changes behind the registry's back.
fake member "{\"org\":5901,\"user\":$a_owner_id,\"remove\":true}"
org 5902 lapse-b null
fake orgrename '{"id":5903,"login":"lapse-c-labs"}'
fake orgdrop '{"id":5904}'
fake member "{\"org\":5905,\"user\":$e_id,\"remove\":true}"
fake orgfault '{"id":5905,"at":"membership","status":403,"body":{"message":"Resource not accessible by integration"}}'
fake rename "{\"id\":$g_id,\"login\":\"renamed-$g_id\"}"
fake teammember "{\"team\":7701,\"user\":$t_leaver_id,\"remove\":true}"
fake team '{"id":7702,"org":5907,"remove":true}'
fake seenreset '{}'
sleep 1

# One tick checks at most ten organisations: the last in the directory is not
# yet checked, and no more than ten installations were asked about.
tick
asked="$(python3 -c 'import json,sys; print(sum(1 for c in json.loads(sys.argv[1])["calls"] if c[0] == "installation_by_id"))' "$(seen)")"
(( asked >= 1 && asked <= 10 )) || fail "one sweep tick asked about $asked installations, not between one and ten"
read -r _ _ _ f_after_one <<<"$(gh_view lapse-f "$f_owner")"
[[ "$f_after_one" == "$f_verified" ]] || fail "one sweep tick reached the last organisation of many"
for _ in 1 2 3 4 5 6 7 8; do tick; done
read -r _ _ _ f_after <<<"$(gh_view lapse-f "$f_owner")"
(( f_after > f_verified )) || fail "the sweep never reached lapse-f"
python3 - "$(seen)" <<'PY' || fail "the sweep asked GitHub in a way it should not have: $(seen)"
import json, sys
s = json.loads(sys.argv[1])
# By id, with an App JWT, and never a login-addressed lookup of an installation the id still finds.
assert any(c[0] == "installation_by_id" for c in s["calls"]), s
assert len(s["jwts"]) >= 1, s
PY
echo "check-claims: a sweep tick checks at most ten organisations, asks for each installation by its id, and a pass reaches every bound organisation"

# Run twice, a pass changes nothing more: the views are as the pass left them.
views() { for o in lapse-a:"$a_member" lapse-b:"$b_owner" lapse-c:"$c_owner" lapse-d:"$d_owner" lapse-e:"$e_owner" lapse-f:"$f_owner" "$g_login":"$g_token"; do gh_view "${o%%:*}" "${o#*:}"; done; }
first_views="$(views)"
for _ in 1 2 3; do tick; done
[[ "$(views)" == "$first_views" ]] || fail "a second sweep changed what the first left: $(views) / $first_views"
echo "check-claims: a sweep run again changes nothing more"

# lapse-a: the owner has lapsed.
[[ "$(gh_state lapse-a "$a_member")" == owner_lapsed ]] || fail "lapse-a is $(gh_state lapse-a "$a_member"), not owner_lapsed"
body="$(expect 403 PUT /_/account/orgs/lapse-a/blocked "$a_owner" '{"blocked":true}')"
[[ "$(code_of "$body")" == owner_lapsed ]] || fail "the lapsed owner's management wasn't owner_lapsed: $body"
body="$(expect 403 PUT "/_/account/orgs/lapse-a/members/$a_member_login" "$a_owner")"
[[ "$(code_of "$body")" == owner_lapsed ]] || fail "the lapsed owner could add a member: $body"
ended lapse-a "$a_owner_tok"
works lapse-a "$a_member_tok"
read -r a_member_tok2 _ < <(mint lapse-a "$a_member")
works lapse-a "$a_member_tok2"
# A stranger is refused, and learns and changes nothing.
person; stranger="$P_TOKEN"
before="$(gh_view lapse-a "$a_member")"
[[ "$(code_of "$(expect 403 POST /_/account/orgs/lapse-a/verify "$stranger")")" == not_owner ]] || fail "a stranger's verify wasn't not_owner"
[[ "$(gh_view lapse-a "$a_member")" == "$before" ]] || fail "a refused verify changed lapse-a"
# The lapsed owner can't verify themselves back.
[[ "$(code_of "$(expect 403 POST /_/account/orgs/lapse-a/verify "$a_owner")")" == not_owner ]] || fail "a lapsed owner's verify wasn't not_owner"
# GitHub failing when a current owner would adopt changes nothing.
fake repofault '{"id":888,"status":500}'
[[ "$(code_of "$(expect 502 POST /_/account/orgs/lapse-a/verify "$a_adopter")")" == github ]] || fail "an adoption with GitHub down wasn't 502 github"
[[ "$(repo_ids lapse-a "$a_member")" == "conformance-fixture/gadgets,conformance-fixture/widgets" ]] || fail "a refused adoption removed a trusted publisher"
[[ "$(gh_state lapse-a "$a_member")" == owner_lapsed ]] || fail "a refused adoption changed the state"
fake repofault '{"id":888,"status":null}'
# A current owner adopts: owner, members to review, the outside publisher gone.
adopted="$(expect 200 POST /_/account/orgs/lapse-a/verify "$a_adopter")"
python3 - "$adopted" "$a_member_login" <<'PY' || fail "the adoption answered wrongly: $adopted"
import json, sys
v = json.loads(sys.argv[1])
assert v["state"] == "current" and v["adopted"] is True, v
assert sys.argv[2] in [m["login"] for m in v["review"]["members"]], v
PY
view="$(expect 200 GET /_/account/orgs/lapse-a "$a_adopter")"
python3 - "$view" "$a_adopter_login" <<'PY' || fail "lapse-a isn't the adopter's: $view"
import json, sys
v = json.loads(sys.argv[1])
assert v["owner"]["login"] == sys.argv[2], v
assert [p["repository"] for p in v["trusted"]] == ["conformance-fixture/widgets"], v
PY
[[ "$(code_of "$(expect 403 PUT /_/account/orgs/lapse-a/blocked "$a_owner" '{"blocked":false}')")" == forbidden ]] || fail "the old owner still manages lapse-a"
expect 200 PUT /_/account/orgs/lapse-a/blocked "$a_adopter" '{"blocked":false}' >/dev/null
works lapse-a "$a_member_tok"
ended lapse-a "$a_owner_tok"
echo "check-claims: a removed owner's tokens end and their management is refused, members and publishing carry on, a stranger and the lapsed owner can't verify, and a current owner adopts the name, removing the trusted publisher outside the account"

# lapse-b: the App is gone.
[[ "$(gh_state lapse-b "$b_owner")" == app_missing ]] || fail "lapse-b is $(gh_state lapse-b "$b_owner"), not app_missing"
[[ "$(code_of "$(expect 409 PUT /_/account/orgs/lapse-b/blocked "$b_owner" '{"blocked":true}')")" == app_not_installed ]] || fail "management with the App gone wasn't app_not_installed"
[[ "$(code_of "$(expect 409 POST /_/account/orgs/lapse-b/tokens "$b_owner" '{"can":["publish"],"days":1,"note":"x"}')")" == app_not_installed ]] || fail "minting with the App gone wasn't app_not_installed"
works lapse-b "$b_tok"
# Still gone: the owner's verify says so, and records nothing more than the sweep did.
[[ "$(code_of "$(expect 409 POST /_/account/orgs/lapse-b/verify "$b_owner")")" == app_not_installed ]] || fail "verify with the App gone wasn't app_not_installed"
# Reinstalled under a new installation id: found through the organisation's login.
org 5902 lapse-b 9952
fake seenreset '{}'
python3 - "$(expect 200 POST /_/account/orgs/lapse-b/verify "$b_owner")" <<'PY' || fail "verify after a reinstall answered wrongly"
import json, sys
v = json.loads(sys.argv[1])
assert v["state"] == "current" and v["adopted"] is False, v
PY
python3 - "$(seen)" <<'PY' || fail "a reinstall wasn't found through the organisation's login: $(seen)"
import json, sys
c = json.loads(sys.argv[1])["calls"]
assert ["installation_by_id", "9902"] in c and ["installation", "lapse-b"] in c, c
assert ["token", "9952"] in c, c
PY
expect 200 PUT /_/account/orgs/lapse-b/blocked "$b_owner" '{"blocked":false}' >/dev/null
works lapse-b "$b_tok"
echo "check-claims: an uninstalled App freezes management but not publishing, a reinstall under a new installation id is found through the login, and verify restores management"

# lapse-c: a rename is refreshed by id; the registry name stays.
[[ "$(gh_state lapse-c "$c_owner")" == current && "$(gh_login lapse-c "$c_owner")" == lapse-c-labs ]] || fail "lapse-c isn't current as lapse-c-labs: $(gh_view lapse-c "$c_owner")"
org 6903 lapse-c 9963
person; member 6903 "$P_ID" admin
refused_before_github 409 taken lapse-c "$P_TOKEN"
echo "check-claims: a renamed organisation keeps its registry name, shows its new login, and the old login's new owner gets taken"

# lapse-d: deleted. Management and publishing carry on; nothing can adopt it, and a
# new GitHub organisation by its old name inherits nothing.
[[ "$(gh_state lapse-d "$d_owner")" == gone ]] || fail "lapse-d is $(gh_state lapse-d "$d_owner"), not gone"
works lapse-d "$d_tok"
expect 200 PUT /_/account/orgs/lapse-d/blocked "$d_owner" '{"blocked":false}' >/dev/null
[[ "$(code_of "$(expect 409 POST /_/account/orgs/lapse-d/verify "$d_owner")")" == account_gone ]] || fail "verify of a deleted account wasn't account_gone"
org 6904 lapse-d 9964
person; member 6904 "$P_ID" admin; newcomer="$P_TOKEN"
refused_before_github 409 taken lapse-d "$newcomer"
before="$(hits_now)"
[[ "$(code_of "$(expect 409 POST /_/account/orgs/lapse-d/verify "$newcomer")")" == account_gone ]] || fail "the new owner of a re-registered name could verify"
[[ "$before" == "$(hits_now)" ]] || fail "verify of a deleted account asked GitHub"
[[ "$(gh_state lapse-d "$d_owner")" == gone ]] || fail "lapse-d is no longer gone"
echo "check-claims: a deleted account is gone: management and publishing carry on, no one adopts it, and a re-registered name inherits nothing"

# lapse-e: GitHub failed at the sweep, so nothing was found, though the owner has left.
[[ "$(gh_state lapse-e "$e_owner")" == current ]] || fail "lapse-e changed while GitHub was failing: $(gh_state lapse-e "$e_owner")"
works lapse-e "$e_tok"
expect 200 PUT /_/account/orgs/lapse-e/blocked "$e_owner" '{"blocked":false}' >/dev/null
echo "check-claims: a sweep in which GitHub fails changes nothing: no lapse, no ended token"

# lapse-f untouched, lapse-g's personal login refreshed.
[[ "$(gh_state lapse-f "$f_owner")" == current ]]; works lapse-f "$f_tok"
[[ "$(gh_login "$g_login" "$g_token")" == "renamed-$g_id" ]] || fail "a renamed person's name isn't refreshed: $(gh_view "$g_login" "$g_token")"
echo "check-claims: an untouched organisation stays current, and a person's own name shows their login now"

# lapse-t: the pass asked about the people who minted through a team, and ended
# the tokens of the one who left it and of the one whose team was deleted, and no
# one else's; the owner's own token and the team members still in their teams stay.
ended lapse-t "$t_leaver_tok"; ended lapse-t "$t_docs_tok"
works lapse-t "$t_stay_tok"; works lapse-t "$t_stay_tok2"; works lapse-t "$t_max_tok"; works lapse-t "$t_ops_tok"; works lapse-t "$t_owner_tok"
[[ "$(member_count lapse-t "$t_owner")" == 1 ]] || fail "the sweep changed lapse-t's members"
[[ "$(code_of "$(expect 404 POST /_/account/orgs/lapse-t/tokens "$t_leaver" '{"can":["publish"],"days":1,"note":"x"}')")" == not_found ]] || fail "a person who left the team minted"
echo "check-claims: the sweep ended the tokens of a person who left their team and of one whose team was deleted, and nobody else's"
# Removing a team ends the tokens minted through it, as removing a member does.
expect 200 DELETE /_/account/orgs/lapse-t/teams/7703 "$t_owner" >/dev/null
ended lapse-t "$t_ops_tok"; works lapse-t "$t_stay_tok"; works lapse-t "$t_owner_tok"
[[ "$(code_of "$(expect 404 POST /_/account/orgs/lapse-t/tokens "$t_ops" '{"can":["publish"],"days":1,"note":"x"}')")" == not_found ]] || fail "a member of a removed team minted"
[[ "$(code_of "$(expect 403 DELETE /_/account/orgs/lapse-t/teams/7701 "$t_stay")")" == forbidden ]] || fail "a team member removed a team"
[[ "$(code_of "$(expect 404 DELETE /_/account/orgs/lapse-t/teams/7703 "$t_owner")")" == not_found ]] || fail "a removed team was removed twice"
[[ "$(team_ids lapse-t "$t_owner")" == 7701,7702 ]] || fail "lapse-t's teams are $(team_ids lapse-t "$t_owner")"
# A team member revokes what they minted, and nothing of anyone else's.
[[ "$(code_of "$(expect 404 DELETE "/_/account/orgs/lapse-t/tokens/$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' "$t_owner_tok")" "$t_stay")")" == not_found ]] || fail "a team member revoked the owner's token"
expect 200 DELETE "/_/account/orgs/lapse-t/tokens/$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' "$t_stay_tok")" "$t_stay" >/dev/null
ended lapse-t "$t_stay_tok"; works lapse-t "$t_stay_tok2"
echo "check-claims: removing a team ends the tokens it minted; a team member revokes what they minted and no one else's"

# The operator's routes: bearer only, an operator's act.
person; ob_owner_login="$P_LOGIN"
org 5950 op-bound 9950
expect 201 POST /_/account/orgs/op-bound "$operator" "{\"block\":false,\"owner\":\"$ob_owner_login\"}" >/dev/null
ob_owner="$P_TOKEN"
bind_op() { call POST /_/operator/orgs/op-bound/bind "$1" '{"kind":"org","id":5950}'; }
[[ "$(bind_op - | head -1)" == 401 ]] || fail "an operator bind with no credential wasn't 401"
[[ "$(bind_op "$ob_owner" | head -1)" == 401 ]] || fail "an operator bind by a person wasn't 401"
[[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'cookie: __Host-session=abc' -H 'content-type: application/json' -H "cf-connecting-ip: 10.6.$RANDOM.1" --data '{"kind":"org","id":5950}' "$url/_/operator/orgs/op-bound/bind")" == 401 ]] || fail "a cookie reached an operator bind"
[[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'cookie: __Host-session=abc' -H "authorization: Bearer $ob_owner" -H 'content-type: application/json' -H "cf-connecting-ip: 10.6.$RANDOM.2" --data '{"kind":"org","id":5950}' "$url/_/operator/orgs/op-bound/bind")" == 401 ]] || fail "a cookie beside a person's token reached an operator bind"
unbound op-bound "$ob_owner"
bound="$(expect 200 POST /_/operator/orgs/op-bound/bind "$operator" '{"kind":"org","id":5950}')"
python3 - "$bound" <<'PY' || fail "the operator's bind answered wrongly: $bound"
import json, sys
v = json.loads(sys.argv[1])
assert v["org"] == "op-bound" and v["github"] == {"kind": "org", "id": 5950, "login": "op-bound"}, v
PY
[[ "$(gh_state op-bound "$ob_owner")" == current ]] || fail "an operator-bound organisation isn't current"
[[ "$(code_of "$(expect 409 POST /_/operator/orgs/op-bound/bind "$operator" '{"kind":"org","id":5950}')")" == already_bound ]] || fail "a second operator bind wasn't already_bound"
# A transfer: the new owner, the old owner's tokens ended, the members kept.
person; tr_owner="$P_TOKEN"; tr_login="$P_LOGIN"
expect 201 POST /_/account/orgs/op-owner "$operator" "{\"block\":false,\"owner\":\"$ob_owner_login\"}" >/dev/null
read -r tr_tok _ < <(mint op-owner "$ob_owner")
works op-owner "$tr_tok"
[[ "$(call POST /_/operator/orgs/op-owner/owner - "{\"owner\":\"$tr_login\"}" | head -1)" == 401 ]] || fail "a transfer with no credential wasn't 401"
[[ "$(call POST /_/operator/orgs/op-owner/owner "$ob_owner" "{\"owner\":\"$tr_login\"}" | head -1)" == 401 ]] || fail "a transfer by a person wasn't 401"
[[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'cookie: __Host-session=abc' -H 'content-type: application/json' -H "cf-connecting-ip: 10.6.$RANDOM.3" --data "{\"owner\":\"$tr_login\"}" "$url/_/operator/orgs/op-owner/owner")" == 401 ]] || fail "a cookie reached an operator transfer"
moved="$(expect 200 POST /_/operator/orgs/op-owner/owner "$operator" "{\"owner\":\"$tr_login\"}")"
[[ "$(field "$moved" owner)" == "$tr_login" ]] || fail "the transfer answered wrongly: $moved"
python3 - "$(expect 200 GET /_/account/orgs/op-owner "$tr_owner")" "$tr_login" <<'PY' || fail "op-owner isn't the new owner's"
import json, sys
assert json.loads(sys.argv[1])["owner"]["login"] == sys.argv[2]
PY
ended op-owner "$tr_tok"
expect 403 PUT /_/account/orgs/op-owner/blocked "$ob_owner" '{"blocked":true}' >/dev/null
expect 404 POST /_/operator/orgs/no-such-org/owner "$operator" "{\"owner\":\"$tr_login\"}" >/dev/null
echo "check-claims: the operator's bind and owner routes are bearer-only for an operator (no credential, a person's token and a cookie are 401), bind once, and transfer a name, ending the old owner's tokens"

# 10. A claim by cookie is the web sign-in's, and `check-cookie-routes.sh` holds
# the list of routes that take one; a bearer decides when one is sent (tests/web.bynk).

# 10a. Bounds (slice S4, decision 9): a person owns at most 20 names. The names
# are made by an operator's claim for the person (a person's own claims are held
# to ten checks an hour, so twenty of them would not fit), which the limit holds
# to as well. At the limit a claim is `429 claim_limit`, refused before GitHub is
# asked; no one but an operator raises it, and a person, a cookie and no
# credential are all refused on that route; raised, the person claims more, and
# the 101st name is cut from `GET /_/account/orgs`, which says so.
person
lim_token="$P_TOKEN"; lim_login="$P_LOGIN"
for i in $(seq 1 20); do
  expect 201 POST "/_/account/orgs/$(printf 'lim-%03d' "$i")" "$operator" "{\"block\":false,\"owner\":\"$lim_login\"}" >/dev/null
done
[[ "$(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["orgs"]))' "$(expect 200 GET /_/account/orgs "$lim_token")")" == 20 ]] || fail "the twenty claims for $lim_login aren't all listed"
# The 21st: by the person (their own login's name), refused before GitHub; by an operator, too.
refused_before_github 429 claim_limit "$lim_login" "$lim_token"
body="$(expect 429 POST /_/account/orgs/lim-021 "$operator" "{\"block\":false,\"owner\":\"$lim_login\"}")"
[[ "$(field "$body" error)" == claim_limit ]] || fail "an operator's 21st claim for $lim_login wasn't claim_limit: $body"
# No one raises their own limit: a person's token, and no credential, are 401 on the route (a cookie is, tests/claim_limit.bynk and check-web-signin).
expect 401 PUT "/_/operator/accounts/$lim_login/claim-limit" "$lim_token" '{"limit":500}' >/dev/null
expect 401 PUT "/_/operator/accounts/$lim_login/claim-limit" - '{"limit":500}' >/dev/null
refused_before_github 429 claim_limit "$lim_login" "$lim_token"
# A limit is a whole number from 1 to 500, of a user GitHub has.
expect 400 PUT "/_/operator/accounts/$lim_login/claim-limit" "$operator" '{"limit":0}' >/dev/null
over="$(expect 400 PUT "/_/operator/accounts/$lim_login/claim-limit" "$operator" '{"limit":501}')"
[[ "$over" == *"500"* ]] || fail "the refusal of 501 doesn't name 500: $over"
expect 400 PUT "/_/operator/accounts/no-such-user-anywhere/claim-limit" "$operator" '{"limit":30}' >/dev/null
refused_before_github 429 claim_limit "$lim_login" "$lim_token"
# An operator raises it to 21: the person's own login's name is the 21st, and the next is refused.
set_to="$(expect 200 PUT "/_/operator/accounts/$lim_login/claim-limit" "$operator" '{"limit":21}')"
python3 - "$set_to" "$lim_login" <<'PY' || fail "raising the limit answered wrongly: $set_to"
import json, sys
v = json.loads(sys.argv[1])
assert v["login"] == sys.argv[2] and v["limit"] == 21 and v["owned"] == 20, v
PY
expect 201 POST "/_/account/orgs/$lim_login" "$lim_token" '{"block":false}' >/dev/null
body="$(expect 429 POST /_/account/orgs/lim-021 "$operator" "{\"block\":false,\"owner\":\"$lim_login\"}")"
[[ "$(field "$body" error)" == claim_limit ]] || fail "the claim beyond the raised limit wasn't claim_limit: $body"
# Up to 100 names listed, not truncated; the 101st is cut by name, and flagged.
expect 200 PUT "/_/operator/accounts/$lim_login/claim-limit" "$operator" '{"limit":500}' >/dev/null
for i in $(seq 21 99); do
  expect 201 POST "/_/account/orgs/$(printf 'lim-%03d' "$i")" "$operator" "{\"block\":false,\"owner\":\"$lim_login\"}" >/dev/null
done
listed="$(expect 200 GET /_/account/orgs "$lim_token")"
python3 - "$listed" <<'PY' || fail "100 owned names weren't listed whole: $listed"
import json, sys
v = json.loads(sys.argv[1])
assert len(v["orgs"]) == 100 and v["truncated"] is False, (len(v["orgs"]), v["truncated"])
assert [o["name"] for o in v["orgs"]] == sorted(o["name"] for o in v["orgs"])
PY
expect 201 POST /_/account/orgs/lim-100 "$operator" "{\"block\":false,\"owner\":\"$lim_login\"}" >/dev/null
listed="$(expect 200 GET /_/account/orgs "$lim_token")"
python3 - "$listed" "$lim_login" <<'PY' || fail "101 owned names weren't cut at 100 and flagged: $listed"
import json, sys
v = json.loads(sys.argv[1])
names = [o["name"] for o in v["orgs"]]
# The first 100 by name: the person's own login's name is last by name, so it is the one cut.
assert len(names) == 100 and v["truncated"] is True, (len(names), v["truncated"])
assert names == sorted(names) and sys.argv[2] not in names and names[0] == "lim-001" and names[-1] == "lim-100", names
PY
[[ "$(expect 200 GET /_/account/orgs "$lim_token")" == "$listed" ]] || fail "the capped list isn't the same on a repeat"
echo "check-claims: a person owns at most 20 names (a 21st claim is 429 claim_limit, before GitHub, for them and for an operator), only an operator raises it (a person and no credential are 401), and GET /_/account/orgs lists 100 and says truncated for a 101st"

# 11. The App's secrets fail closed: nothing is signed or sent, organisation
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

# 12. Nothing GitHub-shaped leaked: the key (every form given), every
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
