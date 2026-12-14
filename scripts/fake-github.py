#!/usr/bin/env python3
"""A stand-in for GitHub's OAuth device and web flows and user API (R3, #2363;
web sign-in, #35), for scripts/check-accounts.sh. Each device authorisation signs in the next user of
a fixed list: the first poll of a code is `authorization_pending`, the next
answers an access token for that user. Looking up the user `outage` or the
repository `conformance-fixture/outage` answers 500, as GitHub does when it is
down, so the checks can tell an outage from a name GitHub doesn't have.

The web flow: `GET /login/oauth/authorize` needs `client_id`, `state` and an
S256 `code_challenge`, and answers `302` to `http://localhost/callback?code=…&state=…`
(the checks read the `Location`, they don't follow it); the next user of the
list is signed in by that code. `POST /login/oauth/access_token` with a `code`
needs `client_id`, a non-empty `client_secret` and the `code_verifier` whose
S256 is the challenge; a code works once. A wrong verifier or a spent code is
`bad_verification_code`; no secret is `incorrect_client_credentials`. Neither
answer repeats what was sent.

`GET /user/{id}` answers an account by its numeric id, as GitHub does, with
its login as it is now. A script bends it through `POST /_fake/<what>` with a
JSON body naming the account's `id`:

  next      the next device authorisation signs this account in (one of
            EXTRA, or any), whoever is next in the cycle of three
  rename    `login`: the account's login from then on, for this endpoint and
            for later sign-ins; a session already made keeps the login it was
            made with, which is how a login goes stale
  outage    `on`: answer 500
  gone      `on`: answer 404, as for a deleted account
  mismatch  `as`: answer about that other id

The GitHub App (organisation claims, design 2026-12-13, S2): with an App id and
its public key (`fake-github.py <port-file> <app-id> <public-key.pem>`) the fake
answers the three calls a claim makes, and refuses an unverifiable App JWT:

  GET  /orgs/{login}/installation            App JWT: the installation of the
                                             organisation with that login, or 404
  POST /app/installations/{id}/access_tokens App JWT: a fresh installation token
                                             (201), never the same twice
  GET  /organizations/{org_id}/memberships/{login}
                                             installation token of that
                                             organisation: the person's role and
                                             state, or 404

The JWT must be RS256, signed by the key for the App id (`openssl dgst -verify`),
with `iss` the id, and at most ten minutes between `iat` and `exp`, in the
future. A script sets the world up through `POST /_fake/<what>`:

  org       `id`, `login`, `installation` (an id, or null for no App), `suspended`:
            an organisation, replacing one with that id
  member    `org`, `user`, `role` (`admin`, `member`, `billing_manager`) and `state`
            (`active`, `pending`); `remove: true` drops the membership
  orgrename `id`, `login`: the organisation's login from then on (the old one is
            a 404, as GitHub's is for a renamed account)
  orgfault  `id`, `at` (`installation`, `token`, `membership`), `status` (and an
            optional `body`): that call answers it, as GitHub does when it fails;
            a `null` status lifts it
  orgbend   `id`, and `membership_org` and/or `membership_user`: the membership
            answer names that id instead, as if the login had changed hands
  orgdrop   `id`: the organisation is deleted (its installation and the account
            answer 404)

The lifecycle's calls (design 2026-12-13, S3):

  GET  /app/installations/{id}               App JWT: the installation with that id,
                                             as `GET /orgs/{login}/installation`
                                             answers it, or 404 (so an uninstalled App,
                                             a reinstall under a new id and a deleted
                                             organisation are all a 404 here)
  GET  /repositories/{id}                    the repository with that numeric id and
                                             the id of the account that owns it, or 404

and two more controls:

  repo      `id`, `owner` (an account id): a repository, owned by that account;
            `remove: true` makes it a 404
  repofault `id`, `status`: `GET /repositories/{id}` answers that status (a `null`
            status lifts it)

Teams (design 2026-12-13, S5), with the installation token of the team's
organisation:

  GET  /orgs/{login}/teams/{slug}            the team called that in that organisation
                                             (id, slug, organisation), or 404
  GET  /orgs/{login}/teams?per_page=&page=   the organisation's teams, by id, `id` and
                                             `slug`, a page of `per_page` (at most 100)
  GET  /orgs/{login}/teams/{slug}/memberships/{username}
                                             `role` and `state`, or 404

  team        `id`, `org` (an organisation id), `slug`: a team, replacing one with
              that id; `remove: true` deletes it
  teammember  `team`, `user`, `role` (`member`, `maintainer`) and `state` (`active`,
              `pending`); `remove: true` drops the membership
  teamrename  `id`, `slug`: the team's slug from then on (the old one is a 404)
  teamfault   `id` and `at` (`team`, `membership`), or `org` and `at` (`list`), and
              `status` (and an optional `body`): that call answers it; a `null`
              status lifts it
  teambend    `id`, `org`: the team's answer names that organisation id instead

and `orgfault` takes `at` `account` too: `GET /user/{id}` for that organisation answers
that status.

`GET /_fake/seen` answers every installation token minted and every JWT that
verified, for a script to look for in answers and logs, what each verified call
was (`calls`), and every request to the three endpoints, verified or not
(`hits`); `POST /_fake/seenreset` clears it. `GET /user/{id}` answers an organisation too, by id.

    fake-github.py <port-file> [<app-id> <public-key.pem>]

It listens on a free localhost port and writes it to <port-file>.
"""
import base64
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlparse

USERS = [
    {"id": 101, "login": "ann"},
    {"id": 102, "login": "bob"},
    {"id": 103, "login": "cy"},
]
# Accounts a script signs in by name with `POST /_fake/next` ({"id": ...}: the
# next device authorisation signs this one in), without moving the cycle above.
EXTRA = [
    {"id": 104, "login": "Dee"},
    {"id": 105, "login": "7zip"},
    {"id": 106, "login": "npm"},
    {"id": 107, "login": "eve"},
    {"id": 108, "login": "fay"},
    {"id": 109, "login": "gus"},
    {"id": 110, "login": "hal"},
    {"id": 111, "login": "ivy"},
    {"id": 112, "login": "jay"},
    # Owners, members and strangers of the fake organisations (organisation claims).
    {"id": 113, "login": "kim"},
    {"id": 114, "login": "lee"},
    {"id": 115, "login": "max"},
    {"id": 116, "login": "ned"},
    {"id": 117, "login": "oz"},
    {"id": 118, "login": "pat"},
    {"id": 119, "login": "quin"},
    {"id": 120, "login": "ray"},
]
# Spare accounts, `u200` to `u499`, for scripts that need a fresh person each time.
EXTRA += [{"id": 200 + i, "login": f"u{200 + i}"} for i in range(300)]
EVERYONE = USERS + EXTRA
queued = []  # ids the next device authorisations sign in, first to last
cycled = [0]  # device authorisations that took the next of USERS
codes = {}  # device_code -> {"user": ..., "polled": int}
web_codes = {}  # web code -> {"user": ..., "challenge": str, "spent": bool}
REPOSITORIES = {
    "conformance-fixture/widgets": 777,
    "conformance-fixture/gadgets": 888,
}
faults = {}  # id -> {"outage": bool, "gone": bool, "as": int}
# The GitHub App: its id and public key (from the command line; unset, no JWT
# verifies), the organisations, their memberships and every call seen.
APP_ID = sys.argv[2] if len(sys.argv) > 2 else None
APP_KEY = sys.argv[3] if len(sys.argv) > 3 else None
orgs = {}  # id -> {"id", "login", "installation", "suspended", "faults", "bend"}
members = {}  # (org id, user id) -> {"role", "state"}
tokens = {}  # installation token -> org id
seen = {"tokens": [], "jwts": [], "calls": [], "hits": []}
repos = {}  # repository id -> owner account id (organisations and people alike)
repo_faults = {}  # repository id -> status
teams = {}  # team id -> {"id", "org", "slug", "members": {user id: {"role", "state"}}, "bend": org id or None}
team_faults = {}  # ("team" | "membership", team id) or ("list", org id) -> {"status", "body"}
OUTAGE_USER = "outage"
OUTAGE_REPOSITORY = "conformance-fixture/outage"


class Fake(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def form(self):
        length = int(self.headers.get("content-length") or 0)
        return {k: v[0] for k, v in parse_qs(self.rfile.read(length).decode()).items()}

    def app_control(self, what, body):
        org = orgs.get(body.get("id"))
        if what in ("team", "teammember", "teamrename", "teamfault", "teambend"):
            return self.team_control(what, body)
        if what == "repo":
            if body.get("remove"):
                repos.pop(body["id"], None)
            else:
                repos[body["id"]] = body["owner"]
            return self.answer(200, {"ok": True})
        if what == "repofault":
            if body.get("status") is None:
                repo_faults.pop(body["id"], None)
            else:
                repo_faults[body["id"]] = body["status"]
            return self.answer(200, {"ok": True})
        if what == "org":
            orgs[body["id"]] = {
                "id": body["id"], "login": body["login"],
                "installation": body.get("installation"),
                "suspended": bool(body.get("suspended")),
                "faults": {}, "bend": {},
            }
        elif what == "member":
            key = (body["org"], body["user"])
            if body.get("remove"):
                members.pop(key, None)
            else:
                members[key] = {"role": body.get("role", "member"), "state": body.get("state", "active")}
        elif org is None:
            return self.answer(404, {"message": "no such fake organisation"})
        elif what == "orgrename":
            org["login"] = body["login"]
        elif what == "orgfault":
            if body.get("status") is None:
                org["faults"].pop(body["at"], None)
            else:
                org["faults"][body["at"]] = {"status": body["status"], "body": body.get("body", {"message": "fault"})}
        elif what == "orgbend":
            org["bend"] = {k: body[k] for k in ("membership_org", "membership_user") if k in body}
        elif what == "orgdrop":
            del orgs[body["id"]]
        else:
            return self.answer(404, {"message": "no such control"})
        self.answer(200, {"ok": True})

    def team_control(self, what, body):
        if what == "team":
            if body.get("remove"):
                teams.pop(body["id"], None)
            else:
                old = teams.get(body["id"], {})
                teams[body["id"]] = {
                    "id": body["id"], "org": body["org"], "slug": body["slug"],
                    "members": old.get("members", {}), "bend": None,
                }
        elif what == "teammember":
            team = teams.get(body["team"])
            if team is None:
                return self.answer(404, {"message": "no such fake team"})
            if body.get("remove"):
                team["members"].pop(body["user"], None)
            else:
                team["members"][body["user"]] = {
                    "role": body.get("role", "member"), "state": body.get("state", "active"),
                }
        elif what == "teamrename":
            teams[body["id"]]["slug"] = body["slug"]
        elif what == "teambend":
            teams[body["id"]]["bend"] = body.get("org")
        elif what == "teamfault":
            key = ("list", body["org"]) if body["at"] == "list" else (body["at"], body["id"])
            if body.get("status") is None:
                team_faults.pop(key, None)
            else:
                team_faults[key] = {"status": body["status"], "body": body.get("body", {"message": "fault"})}
        self.answer(200, {"ok": True})

    def team_get(self):
        """GET /orgs/{login}/teams[/{slug}[/memberships/{username}]], installation token."""
        url = urlparse(self.path)
        parts = url.path.split("/")
        if not (len(parts) in (4, 5, 7) and parts[1] == "orgs" and parts[3] == "teams"):
            return False
        if len(parts) == 7 and parts[5] != "memberships":
            return False
        seen["hits"].append(self.path)
        token = (self.headers.get("authorization") or "").removeprefix("Bearer ")
        org_id = tokens.get(token)
        if org_id is None:
            return self.answer(401, {"message": "Bad credentials"})
        org = next((o for o in orgs.values() if o["login"] == parts[2]), None)
        if org is None or org["id"] != org_id:
            return self.answer(404, {"message": "Not Found"})
        if len(parts) == 4:
            query = {k: v[0] for k, v in parse_qs(url.query).items()}
            page, per = int(query.get("page", 1)), min(int(query.get("per_page", 30)), 100)
            seen["calls"].append(["teams", parts[2], str(page)])
            fault = team_faults.get(("list", org["id"]))
            if fault:
                return self.answer(fault["status"], fault["body"])
            mine = sorted((t for t in teams.values() if t["org"] == org["id"]), key=lambda t: t["id"])
            return self.answer(200, [{"id": t["id"], "slug": t["slug"]} for t in mine[(page - 1) * per:page * per]])
        team = next((t for t in teams.values() if t["org"] == org["id"] and t["slug"] == parts[4]), None)
        if len(parts) == 5:
            seen["calls"].append(["team", parts[2], parts[4]])
            fault = team_faults.get(("team", team["id"])) if team else None
            if fault:
                return self.answer(fault["status"], fault["body"])
            if team is None:
                return self.answer(404, {"message": "Not Found"})
            return self.answer(200, {
                "id": team["id"], "slug": team["slug"], "name": team["slug"],
                "organization": {"id": team["bend"] or org["id"], "login": org["login"]},
            })
        seen["calls"].append(["teammembership", parts[2], parts[4], parts[6]])
        fault = team_faults.get(("membership", team["id"])) if team else None
        if fault:
            return self.answer(fault["status"], fault["body"])
        user = next((u for u in EVERYONE if u["login"].lower() == parts[6].lower()), None)
        m = team["members"].get(user["id"]) if team and user else None
        if m is None:
            return self.answer(404, {"message": "Not Found"})
        return self.answer(200, {
            "url": f"https://api.github.com/teams/{team['id']}/memberships/{parts[6]}",
            "role": m["role"], "state": m["state"],
        })

    def verified_jwt(self):
        """The App JWT in `Authorization`, if it verifies; else None (and why)."""
        auth = self.headers.get("authorization") or ""
        if not auth.startswith("Bearer ") or APP_ID is None or APP_KEY is None:
            return None
        jwt = auth.removeprefix("Bearer ")
        parts = jwt.split(".")
        if len(parts) != 3:
            return None
        def decode(x):
            return base64.urlsafe_b64decode(x + "=" * (-len(x) % 4))
        try:
            header, claims = json.loads(decode(parts[0])), json.loads(decode(parts[1]))
            signature = decode(parts[2])
        except Exception:
            return None
        if header.get("alg") != "RS256" or str(claims.get("iss")) != APP_ID:
            return None
        now = time.time()
        if not (claims["iat"] <= now + 5 and claims["exp"] > now and claims["exp"] - claims["iat"] <= 600):
            return None
        with tempfile.TemporaryDirectory() as d:
            data, sig = os.path.join(d, "data"), os.path.join(d, "sig")
            open(data, "wb").write((parts[0] + "." + parts[1]).encode())
            open(sig, "wb").write(signature)
            ok = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", APP_KEY, "-signature", sig, data],
                capture_output=True,
            ).returncode == 0
        if ok:
            seen["jwts"].append(jwt)
        return jwt if ok else None

    def app_get(self):
        """GET /orgs/{login}/installation, GET /organizations/{id}/memberships/{login}."""
        parts = self.path.split("/")
        if len(parts) == 5 and parts[1] == "orgs" and parts[3] == "installation" and parts[4] == "":
            parts = parts[:4]
        if (len(parts) == 4 and parts[1] == "orgs" and parts[3] == "installation") or (
                len(parts) == 5 and parts[1] == "organizations" and parts[3] == "memberships"):
            seen["hits"].append(self.path)
        if len(parts) == 4 and parts[1] == "orgs" and parts[3] == "installation":
            if self.verified_jwt() is None:
                return self.answer(401, {"message": "A JSON web token could not be decoded"})
            org = next((o for o in orgs.values() if o["login"] == parts[2]), None)
            seen["calls"].append(["installation", parts[2]])
            if org is not None and "installation" in org["faults"]:
                f = org["faults"]["installation"]
                return self.answer(f["status"], f["body"])
            if org is None or org["installation"] is None:
                return self.answer(404, {"message": "Not Found"})
            return self.answer(200, {
                "id": org["installation"],
                "account": {"id": org["id"], "login": org["login"], "type": "Organization"},
                "target_type": "Organization",
                "repository_selection": "selected",
                "suspended_at": "2026-12-14T09:00:00Z" if org["suspended"] else None,
            })
        if len(parts) == 5 and parts[1] == "organizations" and parts[3] == "memberships":
            token = (self.headers.get("authorization") or "").removeprefix("Bearer ")
            org_id = tokens.get(token)
            if org_id is None:
                return self.answer(401, {"message": "Bad credentials"})
            seen["calls"].append(["membership", parts[2], parts[4]])
            org = orgs.get(org_id)
            if str(org_id) != parts[2] or org is None:
                return self.answer(404, {"message": "Not Found"})
            if "membership" in org["faults"]:
                f = org["faults"]["membership"]
                return self.answer(f["status"], f["body"])
            user = next((u for u in EVERYONE if u["login"].lower() == parts[4].lower()), None)
            m = members.get((org_id, user["id"])) if user else None
            if m is None:
                return self.answer(404, {"message": "Not Found"})
            return self.answer(200, {
                "state": m["state"], "role": m["role"],
                "organization": {"id": org["bend"].get("membership_org", org["id"]), "login": org["login"]},
                "user": {"id": org["bend"].get("membership_user", user["id"]), "login": user["login"]},
            })
        return False

    def installation_by_id(self):
        """GET /app/installations/{id}: App JWT; the installation with that id, or 404."""
        parts = self.path.split("/")
        if not (len(parts) == 4 and parts[1] == "app" and parts[2] == "installations"):
            return False
        seen["hits"].append(self.path)
        if self.verified_jwt() is None:
            return self.answer(401, {"message": "A JSON web token could not be decoded"})
        org = next((o for o in orgs.values() if str(o["installation"]) == parts[3]), None)
        seen["calls"].append(["installation_by_id", parts[3]])
        if org is not None and "installation" in org["faults"]:
            f = org["faults"]["installation"]
            return self.answer(f["status"], f["body"])
        if org is None:
            return self.answer(404, {"message": "Not Found"})
        return self.answer(200, {
            "id": org["installation"],
            "account": {"id": org["id"], "login": org["login"], "type": "Organization"},
            "target_type": "Organization",
            "repository_selection": "selected",
            "suspended_at": "2026-12-14T09:00:00Z" if org["suspended"] else None,
        })

    def repository_by_id(self):
        """GET /repositories/{id}: the repository and the id of its owner."""
        parts = self.path.split("/")
        if not (len(parts) == 3 and parts[1] == "repositories" and parts[2].isdigit()):
            return False
        rid = int(parts[2])
        seen["calls"].append(["repository", str(rid)])
        if rid in repo_faults:
            return self.answer(repo_faults[rid], {"message": "fault"})
        if rid not in repos:
            return self.answer(404, {"message": "Not Found"})
        return self.answer(200, {"id": rid, "owner": {"id": repos[rid]}})

    def app_post(self):
        """POST /app/installations/{id}/access_tokens."""
        parts = self.path.split("/")
        if len(parts) == 5 and parts[1] == "app" and parts[2] == "installations" and parts[4] == "access_tokens":
            seen["hits"].append(self.path)
            length = int(self.headers.get("content-length") or 0)
            self.rfile.read(length)
            if self.verified_jwt() is None:
                return self.answer(401, {"message": "A JSON web token could not be decoded"})
            org = next((o for o in orgs.values() if str(o["installation"]) == parts[3]), None)
            seen["calls"].append(["token", parts[3]])
            if org is not None and "token" in org["faults"]:
                f = org["faults"]["token"]
                return self.answer(f["status"], f["body"])
            if org is None:
                return self.answer(404, {"message": "Not Found"})
            if org["suspended"]:
                return self.answer(403, {"message": "This installation has been suspended"})
            token = f"ghs_fake{len(seen['tokens'])}x{org['id']}"
            tokens[token] = org["id"]
            seen["tokens"].append(token)
            return self.answer(201, {
                "token": token, "expires_at": "2099-01-01T00:00:00Z",
                "permissions": {"members": "read"},
            })
        return False

    def control(self, what):
        length = int(self.headers.get("content-length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
        if what == "seenreset":
            seen.update({"tokens": [], "jwts": [], "calls": [], "hits": []})
            return self.answer(200, {"ok": True})
        if what in ("org", "member", "orgrename", "orgfault", "orgbend", "orgdrop", "repo", "repofault",
                    "team", "teammember", "teamrename", "teamfault", "teambend"):
            return self.app_control(what, body)
        user = next((u for u in EVERYONE if u["id"] == body.get("id")), None)
        if user is None:
            return self.answer(404, {"message": "no such fake user"})
        if what == "next":
            queued.append(user["id"])
        elif what == "rename":
            user["login"] = body["login"]
        elif what in ("outage", "gone"):
            faults.setdefault(user["id"], {})[what] = bool(body.get("on"))
        elif what == "mismatch":
            faults.setdefault(user["id"], {})["as"] = body.get("as")
        else:
            return self.answer(404, {"message": "no such control"})
        self.answer(200, {"ok": True})

    def do_POST(self):
        if self.path.startswith("/_fake/"):
            return self.control(self.path.removeprefix("/_fake/"))
        if self.path.startswith("/app/") and self.app_post() is not False:
            return
        form = self.form()
        if self.path == "/login/device/code":
            if not form.get("client_id"):
                return self.answer(400, {"error": "unauthorized_client"})
            n = len(codes)
            code = f"dc{n}"
            if queued:
                wanted = queued.pop(0)
                user = next(u for u in EVERYONE if u["id"] == wanted)
            else:
                user = USERS[cycled[0] % len(USERS)]
                cycled[0] += 1
            codes[code] = {"user": dict(user), "polled": 0}
            return self.answer(200, {
                "device_code": code,
                "user_code": f"FAKE-{n:04d}",
                "verification_uri": "https://github.com/login/device",
                "expires_in": 900,
                "interval": 1,
            })
        if self.path == "/login/oauth/access_token" and "code" in form:
            if not form.get("client_id") or not form.get("client_secret"):
                return self.answer(200, {"error": "incorrect_client_credentials"})
            entry = web_codes.get(form["code"])
            verifier = form.get("code_verifier", "")
            challenge = base64.urlsafe_b64encode(
                hashlib.sha256(verifier.encode()).digest()
            ).rstrip(b"=").decode()
            if entry is None or entry["spent"] or challenge != entry["challenge"]:
                return self.answer(200, {"error": "bad_verification_code"})
            entry["spent"] = True
            token = "web_" + form["code"]
            codes[token] = {"user": entry["user"], "polled": 0}
            return self.answer(200, {"access_token": "gho_" + token, "token_type": "bearer"})
        if self.path == "/login/oauth/access_token":
            entry = codes.get(form.get("device_code", ""))
            if entry is None:
                return self.answer(200, {"error": "expired_token"})
            entry["polled"] += 1
            if entry["polled"] == 1:
                return self.answer(200, {"error": "authorization_pending"})
            return self.answer(200, {"access_token": "gho_" + form["device_code"], "token_type": "bearer"})
        self.answer(404, {"message": "Not Found"})

    def do_GET(self):
        if self.path == "/_fake/seen":
            return self.answer(200, seen)
        if self.path.startswith("/orgs/") and "/teams" in self.path and self.team_get() is not False:
            return
        if self.path.startswith(("/orgs/", "/organizations/")) and self.app_get() is not False:
            return
        if self.path.startswith("/app/") and self.installation_by_id() is not False:
            return
        if self.path.startswith("/repositories/") and self.repository_by_id() is not False:
            return
        if self.path.startswith("/login/oauth/authorize"):
            query = {k: v[0] for k, v in parse_qs(urlparse(self.path).query).items()}
            if (not query.get("client_id") or not query.get("state")
                    or not query.get("code_challenge")
                    or query.get("code_challenge_method") != "S256"):
                return self.answer(400, {"message": "bad authorize request"})
            n = len(web_codes)
            code = f"wc{n}"
            web_codes[code] = {
                "user": USERS[n % len(USERS)],
                "challenge": query["code_challenge"],
                "spent": False,
            }
            self.send_response(302)
            self.send_header("location", f"http://localhost/callback?code={code}&state={query['state']}")
            self.send_header("content-length", "0")
            self.end_headers()
            return
        if self.path == "/user":
            token = (self.headers.get("authorization") or "").removeprefix("Bearer ")
            entry = codes.get(token.removeprefix("gho_"))
            if entry is None:
                return self.answer(401, {"message": "Bad credentials"})
            return self.answer(200, entry["user"])
        if self.path.startswith("/user/"):
            wanted = self.path.removeprefix("/user/")
            user = next((u for u in EVERYONE if str(u["id"]) == wanted), None)
            if user is None:
                org = orgs.get(int(wanted)) if wanted.isdigit() else None
                if org is not None and "account" in org["faults"]:
                    f = org["faults"]["account"]
                    return self.answer(f["status"], f["body"])
                if org is not None:
                    return self.answer(200, {"id": org["id"], "login": org["login"], "type": "Organization"})
                return self.answer(404, {"message": "Not Found"})
            fault = faults.get(user["id"], {})
            if fault.get("outage"):
                return self.answer(500, {"message": "Server Error"})
            if fault.get("gone"):
                return self.answer(404, {"message": "Not Found"})
            if fault.get("as") is not None:
                return self.answer(200, {"id": fault["as"], "login": user["login"]})
            return self.answer(200, user)
        if self.path.startswith("/repos/"):
            name = self.path.removeprefix("/repos/")
            if name == OUTAGE_REPOSITORY:
                return self.answer(500, {"message": "Server Error"})
            if name in REPOSITORIES:
                return self.answer(200, {"id": REPOSITORIES[name], "full_name": name})
            return self.answer(404, {"message": "Not Found"})
        if self.path.startswith("/users/"):
            login = self.path.removeprefix("/users/")
            if login == OUTAGE_USER:
                return self.answer(500, {"message": "Server Error"})
            for user in EVERYONE:
                if user["login"].lower() == login.lower():
                    return self.answer(200, user)
        self.answer(404, {"message": "Not Found"})


server = HTTPServer(("127.0.0.1", 0), Fake)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
