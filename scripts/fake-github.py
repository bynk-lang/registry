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

    fake-github.py <port-file>

It listens on a free localhost port and writes it to <port-file>.
"""
import base64
import hashlib
import json
import sys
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
]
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

    def control(self, what):
        length = int(self.headers.get("content-length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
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
            for user in USERS:
                if user["login"] == login:
                    return self.answer(200, user)
        self.answer(404, {"message": "Not Found"})


server = HTTPServer(("127.0.0.1", 0), Fake)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
