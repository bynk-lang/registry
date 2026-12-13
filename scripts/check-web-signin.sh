#!/usr/bin/env bash
# Web sign-in, end to end (#35, slice 2): serve the registry under `bynk dev`
# with a fake GitHub (scripts/fake-github.py) and walk the real cookie seam,
# which the unit tests can't (a case below the `system` tier skips it, and this
# service's `system` tier doesn't build at the pinned toolchain).
#
#   1. The flow: `GET /_/account/login/github` plants the `__Host-login` state
#      cookie and redirects to the fake GitHub; the callback exchanges the code
#      (with the PKCE verifier and the client secret), sets the `__Host-session`
#      cookie, spends the state cookie and lands on `APP_HOME`. Every answer is
#      `no-store`; none carries `Vary: Cookie`; the cookies' attributes are the
#      safe ones.
#   2. The refusals: a state from another browser (login CSRF), a tampered or
#      absent state cookie, a replayed callback (GitHub's code is single use),
#      a hostile `return` path. Each lands on `?signin=failed`, sets no session,
#      and reflects nothing GitHub said.
#   3. The seam, with cookies signed by this script under the key it deployed: an
#      expired one, one valid for longer than the `ttl`, one for another actor,
#      one for a session the server doesn't hold, one with a `sub` that isn't an
#      id, and a bearer with a cookie. All `401`, none leaks.
#   4. The Origin cases on the unsafe methods (`POST …/session/renew`, `DELETE
#      …/session`): an unlisted origin, a sibling subdomain, `null`, neither
#      header, `Sec-Fetch-Site: none`: refused and nothing changed; a listed
#      origin and `same-origin` pass; a valid bearer admits what the cookie arm
#      refused.
#   5. Lifetime: renew, the five-minute throttle, a signed-out cookie replayed,
#      a cookie from before the last renewal that still works, and a key rotation
#      (`WEB_SESSION_KEY_PREV`). The 24-hour idle and the 30-day cap are held by
#      tests/web.bynk, which can move the clock.
#   6. Operator tokens and wrong routes: `401`, nothing changed.
#   7. Keys and the secret: the client secret unset, an empty, blank, short or
#      malformed `WEB_SESSION_KEY` or `LOGIN_STATE_KEY`, a bad `_PREV`: the login
#      routes answer `503`, a cookie request faults rather than being accepted,
#      nothing is set, and the secret and the keys are in no answer and no log.
#
#   BYNK=<path to bynk> scripts/check-web-signin.sh
#
# Needs the admission module (scripts/admission-module.sh), curl and python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
bynk="${BYNK:-bynk}"
work="$(mktemp -d)"
trap 'kill "${dev_pid:-}" "${fake_pid:-}" 2>/dev/null || true; wait "${dev_pid:-}" "${fake_pid:-}" 2>/dev/null || true; rm -rf "$work"' EXIT
export BYNK_HOME="$work/home"

[[ -f "$here/src/registry/bynk_registry_core.wasm" ]] || {
  echo "the admission module isn't built: run scripts/admission-module.sh" >&2
  exit 1
}

fail() {
  echo "check-web-signin: $*" >&2
  echo "--- bynk dev log ---" >&2
  tail -60 "$work/dev.log" >&2 || true
  exit 1
}
field() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])[sys.argv[2]])' "$1" "$2"
}

# Two keys (32 random bytes, base64url, as go-live.sh makes them), one for each
# cookie, and a second pair for a rotation.
key() { python3 -c 'import base64,secrets; print(base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode())'; }
web_key="$(key)"; login_key="$(key)"; web_key2="$(key)"
client_secret="s3cret-$(python3 -c 'import secrets; print(secrets.token_hex(12))')"
home="https://packages.bynk-lang.dev"
listed="$home"

# 1. A fake GitHub on a free port, and an empty registry to serve.
python3 "$here/scripts/fake-github.py" "$work/fake.port" &
fake_pid=$!
for _ in $(seq 1 50); do [[ -s "$work/fake.port" ]] && break; sleep 0.1; done
github="http://127.0.0.1:$(cat "$work/fake.port")"

"$bynk" registry init "$work/reg" --id bynk-fixture --key-out "$work/root.key" >/dev/null
public="$("$bynk" registry delegate "$work/reg" --key "$work/root.key" --delegate-out "$work/online.key" 2>&1 | grep -o 'ed25519:[A-Za-z0-9+/=]*' | head -1)"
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

# `serve [NAME=VALUE…]`: serve this tree on the shared state with the variables
# given (the signing keys and the client secret, as a deploy sets them), until
# `stop`. A variable given as `NAME=` is set to empty, as `bynk deploy` sets an
# unset GitHub environment secret.
serve() {
  local vars=()
  for v in "$@"; do vars+=(--var "${v%%=*}:${v#*=}"); done
  rm -f "$work/ready.json"
  "$bynk" dev "$here" --ready-json "$work/ready.json" -- \
    --persist-to "$persist" \
    --var "REGISTRY_SIGNING_KEY:$(base64 -w0 <"$work/online.key")" \
    --var "REGISTRY_SIGNING_PUBLIC:$public" \
    --var "REGISTRY_TOKENS:$operator_table" \
    --var "GITHUB_CLIENT_ID:fake-client" \
    --var "GITHUB_BASE:$github" \
    --var "GITHUB_API_BASE:$github" \
    "${vars[@]}" \
    >"$work/dev.log" 2>&1 &
  dev_pid=$!
  for _ in $(seq 1 120); do
    [[ -s "$work/ready.json" ]] && break
    kill -0 "$dev_pid" 2>/dev/null || { cat "$work/dev.log" >&2; exit 1; }
    sleep 1
  done
  [[ -s "$work/ready.json" ]] || fail "bynk dev never became ready"
  url="$(grep -o 'http://[^"]*' "$work/ready.json" | head -1)"
}
# `stop`: stop the server, after checking that no secret reached its log (the
# client secret and the keys, whichever this stretch deployed).
stop() {
  kill "$dev_pid" 2>/dev/null || true
  wait "$dev_pid" 2>/dev/null || true
  dev_pid=
  for secret in "$client_secret" "$web_key" "$web_key2" "$login_key"; do
    ! grep -qF -- "$secret" "$work/dev.log" || fail "a secret reached the log"
  done
}

ip=10.7.0.1
next_ip() { ip="10.7.$(( (RANDOM % 200) + 1 )).$(( (RANDOM % 200) + 1 ))"; }

# `req <method> <path> [curl args…]`: the status on stdout, the headers in
# $work/h, the body in $work/b. The account limit is 60 a minute per address, so
# every stretch claims one of its own.
req() {
  local method="$1" path="$2"; shift 2
  curl -s -D "$work/h" -o "$work/b" -w '%{http_code}' -X "$method" -H "cf-connecting-ip: $ip" "$@" "$url$path"
}
# `header <name>`: the first value of a header of the last answer, lower-cased
# name, or empty.
header() { tr -d '\r' <"$work/h" | awk -v n="$(tr 'A-Z' 'a-z' <<<"$1"):" 'tolower($1) == n { sub(/^[^:]*: */, ""); print; exit }'; }
# `setcookies`: every Set-Cookie line of the last answer.
setcookies() { tr -d '\r' <"$work/h" | awk 'tolower($1) == "set-cookie:" { sub(/^[^:]*: */, ""); print }'; }
# `cookie_value <name>`: the value of the named cookie the last answer set.
cookie_value() { setcookies | awk -F'[=;]' -v n="$1" '$1 == n { print $2; exit }'; }
# `expect <status> <what> <method> <path> [curl args…]`
expect() {
  local want="$1" what="$2"; shift 2
  local got; got="$(req "$@")"
  [[ "$got" == "$want" ]] || fail "$what: $1 $2 answered $got, not $want: $(cat "$work/b")"
}
# `no_set_cookie <what>`: the last answer set no cookie.
no_set_cookie() { [[ -z "$(setcookies)" ]] || fail "$1 set a cookie: $(setcookies)"; }
no_store() { # no_store <what>: no-store, never public, no Vary: Cookie
  local cc vary
  cc="$(header cache-control)"; vary="$(header vary)"
  [[ "$cc" == *no-store* && "$cc" != *public* ]] || fail "$1 isn't no-store: '$cc'"
  [[ "${vary,,}" != *cookie* ]] || fail "$1 varies on Cookie: '$vary'"
}
body_has_no() { # body_has_no <what> <text…>: the last body lacks each text
  local what="$1"; shift
  for t in "$@"; do ! grep -qF -- "$t" "$work/b" || fail "$what's answer contains '$t': $(cat "$work/b")"; done
}

# A signed session cookie, as the runtime verifies it: HS256, `kid` the first
# six bytes of the key's SHA-256, `aud` the actor, `sub` the identity.
sign() { # sign <key> <actor> <sub> <iat-offset> <exp-offset> [sid]
  python3 - "$@" <<'PY'
import base64, hashlib, hmac, json, sys, time
key, actor, sub, iat, exp = sys.argv[1:6]
sid = sys.argv[6] if len(sys.argv) > 6 else None
def b64(b): return base64.urlsafe_b64encode(b).rstrip(b"=").decode()
raw = base64.urlsafe_b64decode(key + "=" * (-len(key) % 4))
now = int(time.time())
head = {"alg": "HS256", "typ": "bynk+session", "kid": b64(hashlib.sha256(raw).digest()[:6])}
body = {"sub": sub, "aud": actor, "iat": now + int(iat), "exp": now + int(exp)}
if sid: body["sid"] = sid
msg = b64(json.dumps(head, separators=(",", ":")).encode()) + "." + b64(json.dumps(body, separators=(",", ":")).encode())
print(msg + "." + b64(hmac.new(raw, msg.encode(), hashlib.sha256).digest()))
PY
}

# Walk the redirect flow to the callback's answer. `start <return>` asks for a
# sign-in and leaves the state cookie in `$state_cookie` and the fake's code, for
# the state it was started with, in `$code` and `$state`.
start() { # start [return-path]
  local q=""
  [[ $# -ge 1 ]] && q="?return=$1"
  next_ip
  expect 302 "starting a sign-in" GET "/_/account/login/github$q"
  state_cookie="$(cookie_value __Host-login)"
  [[ -n "$state_cookie" ]] || fail "the sign-in start set no __Host-login cookie"
  local location; location="$(header location)"
  [[ "$location" == "$github/login/oauth/authorize?client_id=fake-client&state="* ]] || fail "the sign-in start went to '$location'"
  # The fake GitHub answers the redirect with a code for this state.
  curl -s -D "$work/gh" -o /dev/null "$location"
  local back; back="$(tr -d '\r' <"$work/gh" | awk 'tolower($1) == "location:" { print $2 }')"
  code="$(sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' <<<"$back")"
  state="$(sed -n 's/.*[?&]state=\([^&]*\).*/\1/p' <<<"$back")"
  [[ -n "$code" && -n "$state" ]] || fail "the fake GitHub's redirect had no code and state: '$back'"
}
# `callback <cookie|-> <state> <code>`: the callback's status.
callback() {
  local c=(); [[ "$1" != "-" ]] && c=(-H "cookie: __Host-login=$1")
  next_ip
  req GET "/_/account/login/github/callback?state=$2&code=$3" "${c[@]}"
}
# `signed_in`: a full, honest sign-in; the session cookie value in `$session`.
signed_in() {
  start "$@"
  [[ "$(callback "$state_cookie" "$state" "$code")" == 302 ]] || fail "the callback answered $(cat "$work/b")"
  session="$(cookie_value __Host-session)"
  [[ -n "$session" ]] || fail "the callback set no __Host-session cookie: $(setcookies)"
}
# `as_cookie <session> <method> <path> [curl args…]`: a request carrying it.
as_cookie() {
  local c="$1"; shift
  local method="$1" path="$2"; shift 2
  req "$method" "$path" -H "cookie: __Host-session=$c" "$@"
}

# ---------------------------------------------------------------------------
# A. A deployment with both keys and the client secret.
serve "WEB_SESSION_KEY=$web_key" "LOGIN_STATE_KEY=$login_key" "GITHUB_CLIENT_SECRET=$client_secret"

# 1. Starting a sign-in.
start
setcookies | grep -q '^__Host-login=' || fail "no __Host-login cookie"
for attr in 'HttpOnly' 'Secure' 'Path=/' 'SameSite=Lax'; do
  setcookies | grep -q "$attr" || fail "the state cookie lacks $attr: $(setcookies)"
done
! setcookies | grep -qi 'domain=' || fail "the state cookie has a Domain: $(setcookies)"
no_store "the sign-in start"
expect 302 "the start's answer" GET /_/account/login/github
location="$(header location)"
for bad in "$client_secret" client_secret "code_verifier" "scope"; do
  [[ "$location" != *"$bad"* ]] || fail "the authorise URL contains '$bad': $location"
done
[[ "$location" == *"code_challenge_method=S256"* && "$location" == *"code_challenge="* ]] || fail "no S256 challenge: $location"
echo "check-web-signin: a sign-in starts with a state cookie, a state and an S256 challenge, no-store"

# 2. A full sign-in: the cookies, the landing, who, and what is never sent.
start /orgs
first_state_cookie="$state_cookie" first_code="$code" first_state="$state"
expect 302 "the callback" GET "/_/account/login/github/callback?state=$state&code=$code" -H "cookie: __Host-login=$state_cookie"
no_store "the callback"
[[ "$(header location)" == "$home/orgs" ]] || fail "the callback landed on '$(header location)', not $home/orgs"
session="$(cookie_value __Host-session)"
[[ -n "$session" ]] || fail "the callback set no session: $(setcookies)"
setcookies | grep '^__Host-session=' | grep -q 'HttpOnly' || fail "the session cookie isn't HttpOnly"
setcookies | grep '^__Host-session=' | grep -q 'Secure' || fail "the session cookie isn't Secure"
setcookies | grep '^__Host-session=' | grep -q 'Path=/' || fail "the session cookie isn't Path=/"
setcookies | grep '^__Host-session=' | grep -qi 'samesite=lax' || fail "the session cookie isn't SameSite=Lax"
! setcookies | grep '^__Host-session=' | grep -qi 'domain=' || fail "the session cookie has a Domain"
[[ -z "$(cookie_value __Host-login)" ]] || setcookies | grep '^__Host-login=' | grep -qE 'Max-Age=0|expires=' || fail "the state cookie wasn't spent: $(setcookies)"
echo "check-web-signin: the callback signs the person in, spends the state cookie and lands on the return path"

next_ip
expect 200 "who the cookie names" GET /_/account/me -H "cookie: __Host-session=$session"
me="$(cat "$work/b")"
# The fake GitHub signs the next of ann, bob and cy in for each authorisation.
my_id="$(field "$me" id)"; my_login="$(field "$me" login)"
case "$my_id:$my_login" in 101:ann | 102:bob | 103:cy) ;; *) fail "the cookie named the wrong person: $me" ;; esac
no_store "/_/account/me with a cookie"
no_set_cookie "/_/account/me"
body_has_no "/_/account/me" "$session" "$client_secret" "$web_key"
expect 200 "the cookie's orgs" GET /_/account/orgs -H "cookie: __Host-session=$session"
no_store "/_/account/orgs with a cookie"

# 3. The refusals of a sign-in: nothing is set, nothing of GitHub's is repeated.
failed="$home/?signin=failed"
refused() { # refused <what> [spent]: the last callback landed on ?signin=failed with no session
  [[ "$(header location)" == "$failed" ]] || fail "$1 landed on '$(header location)'"
  [[ -z "$(cookie_value __Host-session)" ]] || fail "$1 set a session: $(setcookies)"
  no_store "$1"
  body_has_no "$1" "$client_secret" "EVIL"
}
# The same callback again: the state cookie is still validly signed for ten
# minutes, but GitHub's code is spent.
callback "$first_state_cookie" "$first_state" "$first_code" >/dev/null
refused "a replayed callback"
# Another browser's state (login CSRF): a code for B's flow, A's cookie.
start; a_cookie="$state_cookie"; a_state="$state"; a_code="$code"
start; b_cookie="$state_cookie"; b_state="$state"; b_code="$code"
callback "$a_cookie" "$b_state" "$b_code" >/dev/null
refused "another browser's state"
callback "$b_cookie" "$a_state" "$a_code" >/dev/null
refused "a state from another flow"
# A tampered cookie, no cookie, a cookie signed under another key.
tampered="${a_cookie%?}$([[ "${a_cookie: -1}" == A ]] && echo B || echo A)"
callback "$tampered" "$a_state" "$a_code" >/dev/null
refused "a tampered state cookie"
callback - "$a_state" "$a_code" >/dev/null
refused "no state cookie"
other_key_cookie="$(sign "$(key)" LoginState "$a_state.$(printf 'B%.0s' $(seq 1 43)).$(printf '' )" 0 600)"
callback "$other_key_cookie" "$a_state" "$a_code" >/dev/null
refused "a state cookie signed under another key"
# A missing state, a missing code, GitHub's `error` (with text that is never repeated).
next_ip
req GET "/_/account/login/github/callback?code=$a_code" -H "cookie: __Host-login=$a_cookie" >/dev/null
refused "a callback with no state"
req GET "/_/account/login/github/callback?state=$a_state" -H "cookie: __Host-login=$a_cookie" >/dev/null
refused "a callback with no code"
req GET "/_/account/login/github/callback?state=$a_state&error=access_denied&error_description=EVIL%20text" -H "cookie: __Host-login=$a_cookie" >/dev/null
refused "a callback carrying GitHub's error"
# The state cookie can't be used as a session, nor the session as a state cookie.
as_cookie "$first_state_cookie" GET /_/account/me >/dev/null
[[ "$(as_cookie "$first_state_cookie" GET /_/account/me)" == 401 ]] || fail "a state cookie was accepted as a session"
callback "$session" "$a_state" "$a_code" >/dev/null
refused "a session cookie as the state cookie"
# A hostile return path is dropped, never followed.
for ret in '//evil.example' 'https://evil.example' '%2F%2Fevil.example' '/%5Cevil.example' 'javascript:alert(1)' "$(printf '/x%.0s' $(seq 1 200))"; do
  signed_in "$ret"
  loc="$(header location)"
  [[ "$loc" == "$home/" || "$loc" == "$home"/* && "$loc" != *evil* && "$loc" != *javascript* ]] || fail "return=$ret landed on '$loc'"
  [[ ${#loc} -le 300 ]] || fail "an over-long return path was followed: ${#loc}"
done
echo "check-web-signin: a replayed callback, another browser's state, a tampered, absent or foreign state cookie, GitHub's error and a hostile return path all land on ?signin=failed or the home, with no session"

# 4. The seam, with cookies this script signs under the deployed key.
signed_in
good="$session"
sub="$(field "$(as_cookie "$good" GET /_/account/me >/dev/null; cat "$work/b")" id)"
cases=(
  "an expired cookie|$(sign "$web_key" Web "$sub" -7200 -3600 any-sid)"
  "a cookie valid for longer than the ttl|$(sign "$web_key" Web "$sub" 0 90000 any-sid)"
  "a cookie for another actor|$(sign "$web_key" LoginState "$sub" 0 3600 any-sid)"
  "a cookie for a session the server doesn't hold|$(sign "$web_key" Web "$sub" 0 3600 never-issued)"
  "a cookie with no session id|$(sign "$web_key" Web "$sub" 0 3600)"
  "a cookie whose sub isn't an id|$(sign "$web_key" Web "ann" 0 3600 any-sid)"
  "a cookie whose sub has a leading zero|$(sign "$web_key" Web "0101" 0 3600 any-sid)"
  "a cookie signed under another key|$(sign "$(key)" Web "$sub" 0 3600 any-sid)"
  "a cookie issued in the future|$(sign "$web_key" Web "$sub" 3600 7200 any-sid)"
)
for c in "${cases[@]}"; do
  what="${c%%|*}"; value="${c#*|}"
  next_ip
  [[ "$(as_cookie "$value" GET /_/account/me)" == 401 ]] || fail "$what was accepted: $(cat "$work/b")"
  no_set_cookie "$what"
done
# Two session cookies (cookie tossing) are refused, even if one is good.
next_ip
[[ "$(req GET /_/account/me -H "cookie: __Host-session=$good; __Host-session=$good")" == 401 ]] || fail "a doubled session cookie was accepted"
# A bearer decides: with a good cookie and a bad bearer, 401; with a good bearer, its person.
next_ip
[[ "$(as_cookie "$good" GET /_/account/me -H "authorization: Bearer bynka_00ff")" == 401 ]] || fail "an invalid bearer fell back to the cookie"
[[ "$(as_cookie "$good" GET /_/account/me -H "authorization: Bearer $operator")" == 401 ]] || fail "an operator token with a cookie wasn't 401"
[[ "$(req GET /_/account/me -H "authorization: Bearer $operator")" == 401 ]] || fail "an operator token wasn't 401 on /_/account/me"
[[ "$(req GET /_/account/orgs -H "authorization: Bearer $operator")" == 401 ]] || fail "an operator token wasn't 401 on /_/account/orgs"
[[ "$(as_cookie "$good" GET /_/account/orgs -H "authorization: Bearer $operator")" == 401 ]] || fail "an operator token with a cookie wasn't 401 on /_/account/orgs"
expect 200 "the good cookie, after all those" GET /_/account/me -H "cookie: __Host-session=$good"
echo "check-web-signin: forged, expired, over-long, foreign, unheld, malformed and doubled cookies are 401; a bearer decides; an operator is 401"

# 5. The Origin cases on the unsafe methods.
for method_path in "POST /_/account/session/renew" "DELETE /_/account/session"; do
  set -- $method_path
  m="$1"; p="$2"
  tag="$m $p"
  # `renew` issues a cookie, so the seam checks the route itself before the body
  # runs (a login CSRF check, ADR 1093): `403`. `DELETE …/session` only reads the
  # cookie, so a request the cookie arm refuses falls to the anonymous arm and,
  # with no bearer, is the handler's `401`. Either way nothing changes.
  if [[ "$m" == POST ]]; then want=403; else want=401; fi
  while IFS='|' read -r what hdrs; do
    next_ip
    IFS=' ' read -r -a extra <<<"$hdrs"
    args=()
    for h in "${extra[@]}"; do [[ -n "$h" ]] && args+=(-H "$h"); done
    got="$(as_cookie "$good" "$m" "$p" "${args[@]}")"
    [[ "$got" == "$want" ]] || fail "$tag from $what answered $got, not $want: $(cat "$work/b")"
    no_set_cookie "$tag from $what"
    no_store "$tag from $what"
  done <<EOF
an unlisted origin|origin:https://evil.example sec-fetch-site:cross-site
a sibling subdomain|origin:https://other.bynk-lang.dev sec-fetch-site:same-site
a sibling of the UI|origin:https://app.packages.bynk-lang.dev sec-fetch-site:same-site
the origin null|origin:null sec-fetch-site:cross-site
neither header|
fetch metadata none|sec-fetch-site:none
an unlisted origin and no fetch metadata|origin:https://evil.example
an http scheme of the listed origin|origin:http://packages.bynk-lang.dev
the listed origin with a port|origin:https://packages.bynk-lang.dev:8443
EOF
done
# Nothing changed: the cookie still works, and the refused sign-out ended nothing.
expect 200 "the cookie after the refused unsafe requests" GET /_/account/me -H "cookie: __Host-session=$good"
echo "check-web-signin: renew (403, the seam's check of a route that issues) and sign-out (401) from an unlisted origin, a sibling subdomain, null, no headers, fetch metadata none, another scheme or port: refused, nothing changed"

# 6. Renew and the throttle, from a listed origin and from the same origin.
next_ip
expect 200 "renew from a listed origin" POST /_/account/session/renew -H "cookie: __Host-session=$good" -H "origin: $listed" -H 'sec-fetch-site: cross-site'
no_store "renew"
[[ "$(field "$(cat "$work/b")" renewed)" == True ]] || fail "renew didn't renew: $(cat "$work/b")"
renewed="$(cookie_value __Host-session)"
[[ -n "$renewed" && "$renewed" != "$good" ]] || fail "renew set no fresh session cookie: $(setcookies)"
# A second renew inside five minutes: refused with when to retry, and no cookie.
next_ip
expect 200 "a renew inside five minutes" POST /_/account/session/renew -H "cookie: __Host-session=$renewed" -H 'sec-fetch-site: same-origin'
answer="$(cat "$work/b")"
[[ "$(field "$answer" renewed)" == False ]] || fail "a renew inside the throttle renewed: $answer"
retry="$(field "$answer" retryAfter)"
[[ "$retry" -gt 0 && "$retry" -le 300 ]] || fail "retryAfter is $retry, not in (0, 300]"
no_set_cookie "a throttled renew"
# Renewals don't end the session before: both cookies read.
expect 200 "the cookie from before the renew" GET /_/account/me -H "cookie: __Host-session=$good"
expect 200 "the renewed cookie" GET /_/account/me -H "cookie: __Host-session=$renewed"
# A bearer is no way to renew.
next_ip
[[ "$(as_cookie "$renewed" POST /_/account/session/renew -H "origin: $listed" -H "authorization: Bearer $operator")" == 401 ]] || fail "renew took a bearer"
no_set_cookie "renew with a bearer"

# 7. Sign-out ends this session only; the cookie from before the last renewal lives on (pinned).
next_ip
expect 204 "sign-out" DELETE /_/account/session -H "cookie: __Host-session=$renewed" -H "origin: $listed" -H 'sec-fetch-site: cross-site'
no_store "sign-out"
setcookies | grep '^__Host-session=' | grep -qE 'Max-Age=0|expires=' || fail "sign-out didn't delete the cookie: $(setcookies)"
expect 401 "the signed-out cookie replayed" GET /_/account/me -H "cookie: __Host-session=$renewed"
expect 200 "a cookie from before the last renewal, pinned" GET /_/account/me -H "cookie: __Host-session=$good"
# A bearer-less, cookie-less sign-out is 401, and a bearer sign-out is the device flow's, unchanged.
expect 401 "a sign-out with nothing" DELETE /_/account/session -H "origin: $listed"
echo "check-web-signin: renew slides, the throttle answers retryAfter, renewals don't end the session before, sign-out ends this session only"

# 8. The device flow is unchanged beside it.
started="$(req POST /_/account/login >/dev/null; cat "$work/b")"
poll="$(field "$started" poll)"
expect 400 "the first poll" POST /_/account/login/poll -H 'content-type: application/json' --data "{\"poll\":\"$poll\"}"
expect 200 "the second poll" POST /_/account/login/poll -H 'content-type: application/json' --data "{\"poll\":\"$poll\"}"
token="$(field "$(cat "$work/b")" token)"
expect 200 "the device-flow token" GET /_/account/me -H "authorization: Bearer $token"
expect 204 "the device-flow sign-out" DELETE /_/account/session -H "authorization: Bearer $token"
no_set_cookie "a bearer sign-out"
expect 401 "the signed-out device-flow token" GET /_/account/me -H "authorization: Bearer $token"
# A valid bearer admits what the cookie arm refused, from an unlisted origin.
started="$(req POST /_/account/login >/dev/null; cat "$work/b")"
poll="$(field "$started" poll)"
req POST /_/account/login/poll -H 'content-type: application/json' --data "{\"poll\":\"$poll\"}" >/dev/null
req POST /_/account/login/poll -H 'content-type: application/json' --data "{\"poll\":\"$poll\"}" >/dev/null
token="$(field "$(cat "$work/b")" token)"
expect 204 "a bearer sign-out from an unlisted origin" DELETE /_/account/session -H "authorization: Bearer $token" -H 'origin: https://evil.example' -H 'sec-fetch-site: cross-site'
echo "check-web-signin: the device flow and its bearer sign-out are unchanged"

# 9. A cookie reaches no other route: wrong routes are 401 and change nothing.
signed_in
good="$session"
next_ip
for line in \
  "PUT /_/api/acme/probe/0.0.1 application/vnd.bynk.tree-v1" \
  "POST /_/api/acme/probe/0.0.1/yank application/json" \
  "POST /_/account/trusted/exchange application/json {\"org\":\"acme\"}" \
  "POST /_/operator/catalogue/backfill application/json {\"phase\":\"\",\"cursor\":\"\",\"offset\":0,\"failures\":0}" \
  "POST /_/account/orgs/$my_login application/json" \
  "PUT /_/account/orgs/$my_login/blocked application/json" \
  "PUT /_/account/orgs/$my_login/members/bob application/json" \
  "DELETE /_/account/orgs/$my_login/members/102 application/json" \
  "POST /_/account/orgs/$my_login/tokens application/json" \
  "GET /_/account/orgs/$my_login application/json"; do
  set -- $line
  data='{"block":false,"blocked":true,"can":["publish"],"days":1,"note":"x"}'
  [[ $# -ge 4 ]] && data="$4"
  got="$(as_cookie "$good" "$1" "$2" -H "origin: $listed" -H 'sec-fetch-site: same-origin' -H "content-type: $3" --data "$data")"
  [[ "$got" == 401 ]] || fail "a cookie on $1 $2 answered $got, not 401: $(cat "$work/b")"
  no_set_cookie "a cookie on $1 $2"
done
# Nothing was claimed, blocked, minted or published.
expect 404 "the person's organisation, after the cookie's attempts" GET "/_/account/orgs/$my_login" -H "authorization: Bearer $operator"
expect 200 "the cookie's organisations, still none" GET /_/account/orgs -H "cookie: __Host-session=$good"
[[ "$(cat "$work/b")" == "[]" ]] || fail "the cookie's attempts left an organisation: $(cat "$work/b")"
echo "check-web-signin: a cookie on the publish API, trusted exchange, operator and the other account routes is 401, and nothing was claimed"

# 10. A rotation: the old key moves to _PREV, a new one signs, and the old cookie still reads.
stop
serve "WEB_SESSION_KEY=$web_key2" "WEB_SESSION_KEY_PREV=$web_key" "LOGIN_STATE_KEY=$login_key" "GITHUB_CLIENT_SECRET=$client_secret"
next_ip
expect 200 "a cookie signed under the previous key" GET /_/account/me -H "cookie: __Host-session=$good"
signed_in
fresh="$session"
expect 200 "a cookie under the new key" GET /_/account/me -H "cookie: __Host-session=$fresh"
stop
serve "WEB_SESSION_KEY=$web_key2" "WEB_SESSION_KEY_PREV=" "LOGIN_STATE_KEY=$login_key" "GITHUB_CLIENT_SECRET=$client_secret"
next_ip
expect 401 "a cookie under a key that was dropped" GET /_/account/me -H "cookie: __Host-session=$good"
expect 200 "a cookie under the new key, an empty _PREV" GET /_/account/me -H "cookie: __Host-session=$fresh"
echo "check-web-signin: a rotation: the previous key verifies, a dropped one doesn't, an empty _PREV is no key"
stop

# B. No client secret: both login routes are 503, with nothing set and no device-flow fallback.
for unset in "" "GITHUB_CLIENT_SECRET=" "GITHUB_CLIENT_SECRET=   "; do
  if [[ -n "$unset" ]]; then serve "WEB_SESSION_KEY=$web_key" "LOGIN_STATE_KEY=$login_key" "$unset"; else serve "WEB_SESSION_KEY=$web_key" "LOGIN_STATE_KEY=$login_key"; fi
  next_ip
  expect 503 "the start without a client secret ('$unset')" GET /_/account/login/github
  [[ "$(field "$(cat "$work/b")" error)" == web_sign_in_unavailable ]] || fail "the 503 had the wrong code: $(cat "$work/b")"
  no_set_cookie "the 503"
  no_store "the 503"
  body_has_no "the 503" poll userCode verificationUri client_secret
  expect 503 "the callback without a client secret ('$unset')" GET "/_/account/login/github/callback?state=$(printf 'A%.0s' $(seq 1 43))&code=y" -H "cookie: __Host-login=$(sign "$login_key" LoginState "$(printf 'A%.0s' $(seq 1 43)).$(printf 'B%.0s' $(seq 1 43))." 0 600)"
  no_set_cookie "the callback's 503"
  stop
done
echo "check-web-signin: without the client secret both login routes are 503 web_sign_in_unavailable, setting nothing, with no device-flow fallback"

# C. A key that is empty, blank, short or malformed fails closed. `bynk deploy`
# deploys an unset GitHub secret as empty and never replaces it, so each form
# here is a state a deploy can leave behind.
short="$(python3 -c 'import base64; print(base64.urlsafe_b64encode(b"x" * 31).rstrip(b"=").decode())')"
for bad in "" "   " "$short" "not base64url!" "${web_key}="; do
  serve "WEB_SESSION_KEY=$bad" "LOGIN_STATE_KEY=$login_key" "GITHUB_CLIENT_SECRET=$client_secret"
  signed="$(sign "$web_key" Web 101 0 3600 any-sid)"
  # The callback is 503 before the single-use code is spent.
  start_ok=0
  next_ip
  if [[ "$(req GET /_/account/login/github)" == 302 ]]; then
    sc="$(cookie_value __Host-login)"
    loc="$(header location)"
    curl -s -D "$work/gh" -o /dev/null "$loc"
    back="$(tr -d '\r' <"$work/gh" | awk 'tolower($1) == "location:" { print $2 }')"
    st="$(sed -n 's/.*[?&]state=\([^&]*\).*/\1/p' <<<"$back")"; cd2="$(sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' <<<"$back")"
    [[ "$(callback "$sc" "$st" "$cd2")" == 503 ]] || fail "a callback with WEB_SESSION_KEY='$bad' answered $(cat "$work/b")"
    no_set_cookie "a callback with a bad WEB_SESSION_KEY"
  else
    fail "the start with only WEB_SESSION_KEY='$bad' bad should still start (the state key is fine)"
  fi
  # A cookie request faults at the seam: never accepted, never 2xx, nothing set.
  next_ip
  got="$(as_cookie "$signed" GET /_/account/me)"
  # The seam faults on a bad key (and logs which), rather than let a cookie through.
  [[ "$got" == 500 ]] || fail "a cookie under WEB_SESSION_KEY='$bad' answered $got, not the seam's 500"
  # Whatever the status, a bad key never yields a signed-in answer: not on /me, not on /orgs.
  next_ip
  got="$(as_cookie "$signed" GET /_/account/orgs)"
  [[ "$got" == 500 ]] || fail "orgs with a cookie under WEB_SESSION_KEY='$bad' answered $got, not the seam's 500"
  body_has_no "orgs under a bad WEB_SESSION_KEY" '"name"' '"role"' "$web_key"
  no_set_cookie "a cookie under a bad WEB_SESSION_KEY"
  body_has_no "a cookie under a bad WEB_SESSION_KEY" "$web_key"
  # The bearer routes don't depend on it.
  next_ip
  expect 401 "an anonymous /me, whatever the web key" GET /_/account/me
  stop
done
for bad in "" "   " "$short" "not base64url!" "${login_key}="; do
  serve "WEB_SESSION_KEY=$web_key" "LOGIN_STATE_KEY=$bad" "GITHUB_CLIENT_SECRET=$client_secret"
  next_ip
  expect 503 "the start with LOGIN_STATE_KEY='$bad'" GET /_/account/login/github
  [[ "$(field "$(cat "$work/b")" error)" == web_sign_in_unavailable ]] || fail "the 503 had the wrong code: $(cat "$work/b")"
  no_set_cookie "the start with a bad LOGIN_STATE_KEY"
  body_has_no "the start with a bad LOGIN_STATE_KEY" "$client_secret"
  stop
done
for bad in "   " "$short" "not base64url!" "$web_key"; do
  serve "WEB_SESSION_KEY=$web_key" "WEB_SESSION_KEY_PREV=$bad" "LOGIN_STATE_KEY=$login_key" "GITHUB_CLIENT_SECRET=$client_secret"
  next_ip
  got="$(as_cookie "$(sign "$web_key" Web 101 0 3600 any-sid)" GET /_/account/me)"
  [[ "$got" == 500 ]] || fail "a cookie with WEB_SESSION_KEY_PREV='$bad' answered $got, not the seam's 500"
  stop
done
echo "check-web-signin: an empty, blank, short, malformed or padded key fails closed: the login routes are 503, a cookie is never accepted"

echo "check-web-signin: no secret reached a log, and every check passed"
