#!/usr/bin/env bash
# The cookie guard (#35, slice 3): fails if a web session cookie can reach a
# route outside the list below, by route, not by file. The trusted exchange, the
# publish API, the operator and status routes and the public reads never take
# one, though some of them share a file with routes that do; nor does any route
# not named here, so a route that gains a `Web` arm (or any other cookie actor)
# fails CI until someone decides it on purpose, here and in the README's
# "Signing in from the web UI". A stale entry (a route that no longer takes the
# cookie, or no longer exists) fails too, so the list can't drift from the code.
#
#   scripts/check-cookie-routes.sh [source dir]      (default: src)
#
# A cookie actor is any actor declared `auth = SignedCookie(…)`. A route takes it
# when the actor is named in the route's `by` clause. Needs python3.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
src="${1:-$here/src}"

exec python3 -I - "$src" <<'PY'
import re, sys, pathlib

# Route -> the cookie actors it may take. Everything else takes none.
ALLOWED = {
    # The person's reads, renewal and sign-out (slice 2).
    ("GET", "/_/account/me"): {"Web"},
    ("GET", "/_/account/orgs"): {"Web"},
    ("GET", "/_/account/orgs/:org"): {"Web"},
    ("POST", "/_/account/session/renew"): {"Web"},
    ("DELETE", "/_/account/session"): {"Web"},
    # The sign-in: the start reads a session only to skip GitHub when there is
    # one; the callback reads the state cookie it set.
    ("GET", "/_/account/login/github"): {"Web"},
    ("GET", "/_/account/login/github/callback"): {"LoginState"},
    # The state-changing person routes (slice 3). A cookie only ever names a
    # person: an operator comes only from a bearer.
    ("DELETE", "/_/account/sessions"): {"Web"},
    ("POST", "/_/account/orgs/:org"): {"Web"},
    ("POST", "/_/account/orgs/:org/bind"): {"Web"},
    # The lifecycle's person route (GitHub claims, S3): a person re-runs the check
    # of a bound organisation, or adopts a name whose owner has lapsed. Its operator
    # counterparts, `bind` and `owner` under `/_/operator/orgs/<org>`, are bearer
    # only and are not here: they sit under the forbidden `/_/operator` prefix.
    ("POST", "/_/account/orgs/:org/verify"): {"Web"},
    # The bounds (S4) add no person route: the claim limit sits on the routes above
    # (`claim_limit` is one more refusal of a claim and of `verify`), and the list's
    # cap is a change to `GET /_/account/orgs`. The one new route, an operator's
    # `PUT /_/operator/accounts/<login>/claim-limit`, is bearer only and absent here.
    ("PUT", "/_/account/orgs/:org/blocked"): {"Web"},
    ("PUT", "/_/account/orgs/:org/members/:login"): {"Web"},
    ("DELETE", "/_/account/orgs/:org/members/:id"): {"Web"},
    ("POST", "/_/account/orgs/:org/tokens"): {"Web"},
    ("DELETE", "/_/account/orgs/:org/tokens/:id"): {"Web"},
    ("POST", "/_/account/orgs/:org/trusted"): {"Web"},
    ("DELETE", "/_/account/orgs/:org/trusted/:id"): {"Web"},
    # Teams as a source of members (GitHub claims, S5): the owner names a GitHub
    # team and removes it, as a person. A team member's mint is the `tokens` route
    # above.
    ("PUT", "/_/account/orgs/:org/teams/:slug"): {"Web"},
    ("DELETE", "/_/account/orgs/:org/teams/:id"): {"Web"},
}
# Never, whatever ALLOWED says (checked against the list itself too).
FORBIDDEN_PREFIXES = ("/_/api", "/_/operator", "/_/status", "/_/dl", "/_/meta", "/_/catalogue.json")
FORBIDDEN_EXACT = {"/_/account/trusted/exchange", "/config.json"}

def forbidden(path):
    return path in FORBIDDEN_EXACT or any(path == p or path.startswith(p + "/") for p in FORBIDDEN_PREFIXES)

root = pathlib.Path(sys.argv[1])
files = sorted(root.rglob("*.bynk"))
if not files:
    sys.exit(f"check-cookie-routes: no .bynk files under {root}")

problems = []
for (method, path), actors in ALLOWED.items():
    if forbidden(path):
        problems.append(f"the allowed list names {method} {path}, which must never take a cookie")

sources = {f: re.sub(r"//[^\n]*", "", f.read_text()) for f in files}
# Strip doc comments (`---` … `---`) too: they mention actors and routes.
for f, text in sources.items():
    sources[f] = re.sub(r"(?m)^\s*---\n.*?^\s*---\n", "", text, flags=re.S)

cookie_actors = set()
for text in sources.values():
    for m in re.finditer(r"\bactor\s+(\w+)\s*\{(.*?)\n\}", text, flags=re.S):
        if "SignedCookie" in m.group(2):
            cookie_actors.add(m.group(1))
if not cookie_actors:
    problems.append("found no SignedCookie actor: the guard can't tell what a cookie is")

route = re.compile(r'\bon\s+(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\(\s*"([^"]+)"\s*\)')
seen = {}
for f, text in sources.items():
    ms = list(route.finditer(text))
    for i, m in enumerate(ms):
        end = ms[i + 1].start() if i + 1 < len(ms) else len(text)
        region = text[m.end():end]
        # The signature runs to the handler's opening brace; the `by` clause is in it.
        sig_end = None
        depth = 0
        for j, ch in enumerate(region):
            if ch in "([":
                depth += 1
            elif ch in ")]":
                depth -= 1
            elif ch == "{" and depth == 0:
                sig_end = j
                break
        sig = region[:sig_end] if sig_end is not None else region
        by = re.search(r"\bby\s+(?:\w+\s*:\s*)?([^\n{]*?)\s*(?=\bgiven\b|\{|\n|$)", sig)
        where = f"{f.relative_to(root)}: {m.group(1)} {m.group(2)}"
        if not by or not by.group(1).strip():
            problems.append(f"{where}: no readable `by` clause, so the guard can't say who may call it")
            continue
        named = {a.strip() for a in by.group(1).split("|") if a.strip()}
        taken = named & cookie_actors
        seen[(m.group(1), m.group(2))] = taken
        key = (m.group(1), m.group(2))
        if taken:
            if forbidden(m.group(2)):
                problems.append(f"{where} takes the cookie actor(s) {sorted(taken)}, and this route never may")
            elif key not in ALLOWED:
                problems.append(f"{where} takes the cookie actor(s) {sorted(taken)} and is not in the allowed list")
            elif not taken <= ALLOWED[key]:
                problems.append(f"{where} takes {sorted(taken)}, the list allows only {sorted(ALLOWED[key])}")

for key, actors in ALLOWED.items():
    if key not in seen:
        problems.append(f"the allowed list names {key[0]} {key[1]}, which no route declares")
    elif not seen[key]:
        problems.append(f"the allowed list names {key[0]} {key[1]}, which takes no cookie any more: remove it")
    elif seen[key] != actors:
        problems.append(f"{key[0]} {key[1]} takes {sorted(seen[key])}, the list says {sorted(actors)}")

if problems:
    print("check-cookie-routes: the cookie reaches a route it must not (or the list is stale):", file=sys.stderr)
    for p in problems:
        print("  - " + p, file=sys.stderr)
    sys.exit(1)
print(f"check-cookie-routes: {sum(1 for t in seen.values() if t)} routes take a cookie, all on the list; "
      f"{len(seen)} routes read; none of the forbidden ones does")
PY
