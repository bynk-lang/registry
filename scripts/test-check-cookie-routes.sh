#!/usr/bin/env bash
# Proves the cookie guard (scripts/check-cookie-routes.sh) catches what it is
# for (#35, slice 3). The real tree must pass. Then, on a copy of it, one change
# at a time, the guard must fail: a `Web` arm on each kind of route the cookie
# must never reach (the publish API and its yank, the trusted exchange, an
# operator route (bind, transfer and the claim limit's raise among them), a status route, a public read), on a route that is merely not
# on the list (the start of a device-flow sign-in), a second cookie actor, an entry on
# the list for a route that no longer takes the cookie, and a route whose `by`
# clause the guard can't read.
#
#   scripts/test-check-cookie-routes.sh
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
guard="$here/scripts/check-cookie-routes.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

"$guard" "$here/src" >/dev/null || { echo "test-check-cookie-routes: the real tree fails the guard" >&2; exit 1; }

# `caught <what> <file> <route> <by clause> [text the guard's answer must hold]`:
# copy the tree, give the route (its `on METHOD("path")` text) that `by` clause,
# and expect the guard to fail.
caught() {
  local what="$1" file="$2" route="$3" by="$4" msg="${5:-}"
  rm -rf "$work/src"; cp -r "$here/src" "$work/src"
  python3 -I - "$work/src/$file" "$route" "$by" <<'PY'
import re, sys
p, route, by = sys.argv[1:4]
s = open(p).read()
assert s.count(route) == 1, f"{route!r} occurs {s.count(route)} times in {p}"
i = s.index(route)
m = re.compile(r"\bby\s+(?:\w+\s*:\s*)?[^\n{]*?(?=\s*(?:\bgiven\b|\{|\n))").search(s, i)
assert m, f"no by clause after {route!r}"
open(p, "w").write(s[:m.start()] + by + s[m.end():])
PY
  if out="$("$guard" "$work/src" 2>&1)"; then
    echo "test-check-cookie-routes: the guard let through: $what" >&2
    exit 1
  fi
  [[ -z "$msg" || "$out" == *"$msg"* ]] || {
    echo "test-check-cookie-routes: $what: the guard failed, but not as expected (wanted '$msg'):" >&2
    echo "$out" >&2
    exit 1
  }
  echo "test-check-cookie-routes: caught: $what"
}

caught "a cookie arm on publish"                  registry/store/publish.bynk   'on PUT("/_/api/:org/:package/:version")'       'by v: Web | Visitor' "this route never may"
caught "a cookie arm on yank"                     registry/store/publish.bynk   'on POST("/_/api/:org/:package/:version/yank")' 'by v: Web | Visitor' "this route never may"
caught "a cookie arm on unyank"                   registry/store/publish.bynk   'on POST("/_/api/:org/:package/:version/unyank")' 'by v: Visitor | Web' "this route never may"
caught "a cookie arm on the trusted exchange"     registry/store/trusted.bynk   'on POST("/_/account/trusted/exchange")'         'by w: Web | Workload' "this route never may"
caught "a cookie arm on an operator route"        registry/store/operator.bynk  'on POST("/_/operator/withdraw/:org/:package/:version")' 'by v: Web | Visitor' "this route never may"
caught "a cookie arm on an operator's bind"       registry/store/operator.bynk  'on POST("/_/operator/orgs/:org/bind")'           'by v: Web | Visitor' "this route never may"
caught "a cookie arm on an operator's transfer"   registry/store/operator.bynk  'on POST("/_/operator/orgs/:org/owner")'          'by v: Visitor | Web' "this route never may"
caught "a cookie arm on the claim-limit route"    registry/store/operator.bynk  'on PUT("/_/operator/accounts/:login/claim-limit")' 'by v: Web | Visitor' "this route never may"
caught "a cookie arm on an operator listing"      registry/store/operator.bynk  'on GET("/_/operator/takedowns")'                'by v: Web | Visitor' "this route never may"
caught "a cookie arm on a status route"           registry/store/export.bynk    'on GET("/_/status/export")'                     'by v: Web | Visitor' "this route never may"
caught "a cookie arm on a public read"            registry/store/files.bynk     'on GET("/_/dl/sha256/:hex")'                    'by v: Web | Visitor' "this route never may"
caught "a cookie arm on a route not on the list"  registry/store/accounts.bynk  'on POST("/_/account/login")'                      'by v: Web | Visitor' "is not in the allowed list"
caught "the state cookie on a route it isn't for" registry/store/accounts.bynk  'on GET("/_/account/me")'                         'by who: LoginState | Visitor' "the list allows only"
caught "a cookie arm on a sign-in poll"          registry/store/accounts.bynk  'on POST("/_/account/login/poll")'               'by v: Web | Visitor' "is not in the allowed list"
caught "a listed route that stops taking it"      registry/store/accounts.bynk  'on PUT("/_/account/orgs/:org/blocked")'         'by v: Visitor' "takes no cookie any more"
caught "a listed verify that stops taking it"     registry/store/accounts.bynk  'on POST("/_/account/orgs/:org/verify")'          'by v: Visitor' "takes no cookie any more"
caught "a listed read that stops taking it"       registry/store/accounts.bynk  'on GET("/_/account/orgs/:org")'                  'by v: Visitor' "takes no cookie any more"
caught "a route whose actors the guard can't read" registry/store/accounts.bynk 'on GET("/_/account/orgs/:org")'                  'by' "no readable"

# A new cookie actor, named by a route that isn't on the list.
rm -rf "$work/src"; cp -r "$here/src" "$work/src"
cat >> "$work/src/registry/store/accounts.bynk" <<'BYNK'

actor Other {
	auth = SignedCookie(cookie = "__Host-other", secret = "OTHER_KEY", ttl = 1.hour),
	identity = WebId
}
BYNK
python3 -I - "$work/src/registry/store/accounts.bynk" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
i = s.index('on POST("/_/account/login")')
m = re.compile(r"\bby\s+(?:\w+\s*:\s*)?[^\n{]*?(?=\s*(?:\bgiven\b|\{|\n))").search(s, i)
open(p, "w").write(s[:m.start()] + "by v: Other | Visitor" + s[m.end():])
PY
if "$guard" "$work/src" >/dev/null 2>&1; then
  echo "test-check-cookie-routes: the guard let through a new cookie actor on an unlisted route" >&2
  exit 1
fi
echo "test-check-cookie-routes: caught: a new cookie actor on an unlisted route"

echo "test-check-cookie-routes: the guard passes the real tree and catches every violation"
