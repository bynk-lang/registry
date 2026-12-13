# GitHub web sign-in with a cookie session (#35)

**Status: Proposed.** 13 December 2026. Refs #35, #36. Design only: no service code.

The web UI (production `https://packages.bynk-lang.dev`) signs people in with
GitHub's redirect flow and keeps them signed in with a cookie. The device flow
and its 30-day `bynka_…` bearer stay as they are for the CLI.

## Decided (maintainer, 13 December)

- Option 3 of #35: a cookie session for the browser, the device flow kept.
- `SignedCookie(secret, ttl, sessions = true)`: `issue`, `expire`, `revokeAll`.
  24 hours, sliding by re-issue, with an absolute cap of about 30 days.
- CORS with credentials and exact origins is done (#41, `AppOrigins`).
- Operator tokens get `401` on the person routes (`/account/me`, `/account/orgs`).
- **This reverses track §5 R3 decision A** ("the OAuth app is public … no client secret
  exists": `github.bynk`'s doc comment and the README's "The GitHub OAuth app"). A
  client secret, `GITHUB_CLIENT_SECRET`, now exists for the web flow; the device flow
  still uses none. Slice 2 rewrites both texts.

## What the toolchain gives us (bynk v0.940.0, read at the tag)

- A cookie is a compact JWS (`bynk-emit/runtime/src/session.ts`): HMAC-SHA-256,
  `kid`, `aud` = the actor, `sub` = identity, `sid` with `sessions = true`. It is
  signed, not encrypted. Default name `__Host-session`; always `HttpOnly`,
  `Secure`, `Path=/`, **host-only** (`Domain` is not configurable); `sameSite`
  is `Lax` (default), `Strict` or `Unrestricted`
  (`site/src/content/docs/reference/actors.md`, "Signed cookies").
- **CSRF** (`csrfAllowed`, `bynk-emit/runtime/src/http.ts:1770`; ADR 0821): on
  `POST`/`PUT`/`PATCH`/`DELETE`, `Sec-Fetch-Site: same-origin` passes; `same-site`,
  `cross-site` and `none` need an `Origin` exactly equal to a credentialed `cors`
  origin; neither header is `403`. `GET` is not checked. A non-`GET` route that
  calls `issue` gets the same check (ADR 1093). The callback is a `GET` that issues,
  so it gets the compiler's `signed_cookie_issue_on_safe_method` warning and no
  CSRF check; `state` is its defence.
- `sessions = true` generates an agent keyed by identity holding live session ids
  (ADR 0998, 1006). The seam asks it on every request. A cookie never reaches the
  handler, so **a handler cannot read its age or session id**.
- A `SignedCookie` may sit in a sum with `Visitor` (ADR 0991; `reference/actors.md`, "In an actor sum"): members are tried in
  written order; a cross-site cookie-only request fails that arm and falls through.
- A response with `Set-Cookie` is forced `Cache-Control: private` unless the route
  says otherwise (`reference/http.md`, "Cookies"; ADR 0949).

Nothing needs a toolchain bump: the pin stays `v0.940.0`.

## Design

**Hosts.** UI and API are cross-origin but **same-site** (`packages.` and
`registry.bynk-lang.dev`; staging `packages-staging.` and `registry-staging.`), so
browsers treat the cookie as first-party and `fetch(…, {credentials: "include"})`
sends it under `SameSite=Lax`. No third-party-cookie rule applies.

**Actors** (one new context file, `web_session.bynk`):

- `Web`: `SignedCookie(secret = "WEB_SESSION_KEY", previous = "WEB_SESSION_KEY_PREV", ttl = 24.hours, sessions = true)`,
  identity = the GitHub numeric id. Cookie `__Host-session`, `Lax`.
- `LoginState`: `SignedCookie(cookie = "__Host-login", secret = "LOGIN_STATE_KEY",
  previous = "LOGIN_STATE_KEY_PREV", ttl = 10.minutes)`, stateless. Its `sub` carries `state`, the PKCE verifier and
  the validated return path. It binds the callback to the browser that started it.
- `WebAccount[id]` agent: `login`, `signedInAt`. Written at each sign-in. It holds
  the login (the cookie has only the id) and the absolute-cap clock.

**Routes** (all `@rateLimit(AccountLimit, key: clientIp)`, all `@cache(noStore: true)`):

| Route | Does |
|---|---|
| `GET /account/login/github` | Already signed in: redirect to `APP_HOME`. Otherwise random `state` and verifier, set the `LoginState` cookie, `302` to GitHub's `authorize` with `state` and the S256 challenge. |
| `GET /account/login/github/callback` | Needs the `LoginState` cookie and `state` equal to it, else redirect to `APP_HOME?signin=failed` (a fixed code, never GitHub's text). Exchange the code with the verifier and `GITHUB_CLIENT_SECRET`, look the user up (shared with the device flow), write `WebAccount`, `Web.issue`, `LoginState.expire`, redirect. |
| `POST /account/session/renew` | The slide. Issues a fresh cookie; see Q4. |
| `DELETE /account/session` | Bearer: today's `signOut`. Cookie: `Web.expire()` and a deleting cookie. |
| `DELETE /account/sessions` | Cookie only: `Web.revokeAll(id)`, ends every web session of this person. |

**Which routes take the cookie.** Only the account routes for people
(`/account/me`, `/account/orgs…`, `/account/session*`, and the owner-only
trusted-publisher routes). They take `by who: Web | Visitor`, and the `Visitor`
arm reads the bearer by hand as today. **Never** a cookie arm on: the publish API,
`/account/trusted/exchange`, `/_operator/*`, `/_status/*`, the read paths. Those
declare no `Web` arm, so a cookie there is never read, and the request is `401`
as today. A cookie only ever yields a `Person`; operators come only from a bearer.

**Precedence.** If a bearer is present, it decides, and an invalid one is `401`
with no fall-back to the cookie. Otherwise the cookie. Because `Web` is written
first in the sum, the handler checks `headers.bearer()` before the `Web` arm.

**Session lifetime.** `ttl = 24.hours` is the sliding window. The absolute cap is
`now - WebAccount.signedInAt < 30.days`, checked on **every** cookie request by
`principal` (a refusal is `401`, no re-issue), so the cap is exact, not at renewal.
**A cap never revives a session it refused:** a sign-in that finds the stored
`signedInAt` already past the cap calls `Web.revokeAll(id)` before `Web.issue`, so a
capped session still live in `WebSessions` (a stolen one included) stays dead.
**Sign-out** (`Web.expire()`) ends this browser's *current* session only. Renewals
don't end the old session (Q4), so a cookie the browser held before its last renewal,
or one stolen then, stays valid until it lapses, at most 24 hours. That is accepted,
and pinned by a test; "sign out everywhere" is the answer to a suspected theft (Q9).

**Redirects and secrets.**
- `GITHUB_CLIENT_SECRET` is read with `Secrets.get(...).reveal()` only inside the
  token exchange. Unset: `503 {"error": "web_sign_in_unavailable"}` from both new
  login routes, never a device-flow fallback, never logged or echoed.
- The redirect target is `APP_HOME` (a new per-environment build variable beside
  `APP_ORIGINS`) joined with an optional `return` **path**, validated (begins `/`,
  not `//`, no `\`, no control characters, at most 256 bytes) and carried in the
  signed state cookie, not re-read from the callback.
- Every answer on these routes is `no-store`, including the redirects and the
  `Set-Cookie`. No `Vary: Cookie` anywhere, and no account route is cacheable: each is
  `noStore`, and none uses `@cache(scope: public)`.

**Stored shape.** `Session` is **unchanged** (the CLI keeps its agent, so no
`migrate from 2`). New: `WebAccount` and the generated `WebSessions`, both
additive and empty at first. `bynk.schema.lock` gains them in slice 2, and
`check-upgrade.sh` gets a check that the base tree's accounts, tokens and sessions
still read and that the new agents start empty.

## OPEN QUESTIONS (for the maintainer)

1. **Is `SignedCookie`'s built-in check enough, or do we add #41's deferred custom
   header?** (a) Built-in only. (b) Built-in plus a required custom header on every
   cookie request. **Recommend (a).** The check already requires an exact credentialed
   `Origin` (or `same-origin`) on every unsafe method, refuses `null`, and a sibling
   subdomain not in `APP_ORIGINS` gets `403`. A header adds a preflight but no
   protection a browser without fetch metadata would not already get from `Origin`.
   Its cost is a second rule every client must honour. The #35 comment predates the
   seam. The gaps it leaves are the two `GET` routes, which change nothing but
   plant a state cookie, and `state` covers the callback.
2. **Cookie attributes and the API host.** (a) Keep the API on a sibling host, host-only
   `__Host-session`, `Lax`, `credentials: "include"`. (b) A UI-side proxy. (c) `Strict`.
   **Recommend (a).** Same-site makes the cookie first-party, and a proxy brings back
   #35's option-4 problem: every call arrives from the UI Worker, so one 60-a-minute
   budget is shared by everyone. `Strict` gains nothing, as only unsafe methods matter.
   Consequence: **a UI on `localhost` against the staging registry is cross-site, so
   it can't use the cookie**; it uses the device flow, or runs against `bynk dev`
   (`http://localhost:8787` is same-site with `:5173`, but `Secure` cookies on plain
   `http` need checking per browser: slice 2 verifies, and Safari may not).
3. **Where the absolute cap lives.** The handler can't see a cookie's age, and
   `revokeAll` is per identity. (a) A per-person `signedInAt` in `WebAccount`,
   reset by any new GitHub sign-in. (b) Put the sign-in time in the identity
   (`<id>.<epoch>`), which makes the cap per session but breaks `revokeAll`. (c) Ask
   `bynk-lang/bynk` for an absolute-lifetime option and wait. **Recommend (a)** now,
   and file (c) as a follow-up. Weakness: signing in on a second device restarts the
   cap for a cookie someone stole earlier. "Sign out everywhere" is the answer.
4. **How the session slides.** (a) An explicit `POST /account/session/renew`, which
   the UI calls on activity at most every 30 minutes, throttled to one per **five**
   minutes per person (else `{"renewed": false, "retryAfter": <seconds>}`, and the UI
   retries then). The throttle is per person because the handler can't see a session
   id, so the guarantee is: a device is refused only when another renewed within the
   last five minutes, and it retries after `retryAfter`, so 24 hours cannot pass with
   every attempt refused. At most 288 live sessions a day per person. The old session
   is **not** ended, so two tabs never log each other out, and it lapses within 24 hours. (b) Re-issue on
   every request. **Recommend (a).** (b) would add a session record per request and, if
   it ended the old one, log out a tab whose parallel request still carries it.
5. **Post-login target.** (a) `APP_HOME` plus a validated path (above). (b) `APP_HOME`
   only. (c) A request-supplied origin chosen from `AppOrigins`. **Recommend (a).** (c)
   suits `localhost` UIs but Q2 shows they can't hold the cookie anyway.
6. **Already signed in at `/account/login/github`.** (a) Redirect to `APP_HOME`, no GitHub
   round trip. (b) Run the flow again. **Recommend (a).** Switching account means signing
   out first.
7. **Should "sign out everywhere" also end CLI tokens?** `Session` is keyed by token
   digest, so it can't be listed per person. (a) No: web sessions only. (b) Add a
   per-person index agent. **Recommend (a)**, and say so in the README; (b) is its own issue.
8. **Where the two HMAC keys come from.** (a) `go-live.sh` generates `WEB_SESSION_KEY`
   and `LOGIN_STATE_KEY` once (32 random bytes, base64url, as tokens are) into
   `~/.bynk-registry/<env>` (mode 0700), writes them into the deploy's secrets file and
   into the GitHub environment as `REGISTRY_WEB_SESSION_KEY` and
   `REGISTRY_LOGIN_STATE_KEY`, which the deploy workflow passes as `WEB_SESSION_KEY` and
   `LOGIN_STATE_KEY`. A `--force` rerun then writes the same values back and signs nobody
   out. (b) Leave them to `bynk deploy`, which mints an unset key; but go-live's
   `--force` would replace it on every rerun and sign everyone out. **Recommend (a).**
   Never in git (E3). A deliberate rotation: move the old value to `WEB_SESSION_KEY_PREV`
   (verification only, chosen by the cookie's `kid`), set a new `WEB_SESSION_KEY`, deploy,
   and drop `_PREV` after 24 hours (30 days for a full cap). Both rows join the README's
   Secrets table in slice 1.
9. **Pre-renewal cookies outliving sign-out.** (a) Accept: sign-out ends the current
   session; older ones lapse within 24 hours. (b) Sign-out calls `Web.revokeAll(id)`, which
   also signs out every other device. (c) Renewal ends the old session (`Web.expire()`),
   so a parallel request still carrying it is refused and a tab can be logged out.
   **Recommend (a)**, with "sign out everywhere" for a suspected theft. (b) is the cheap
   way to close the window if the maintainer prefers it, at the price of surprising
   people with several devices. Either way a replay test pins the choice.

## Operator steps (outside git)

For each of staging and production: create a GitHub OAuth app (or edit the one
in use) with **callback URL** `https://<registry host>/account/login/github/callback`
and device flow still enabled, one app per environment; store its client secret as the
GitHub environment secret `REGISTRY_GITHUB_CLIENT_SECRET` (deployed as
`GITHUB_CLIENT_SECRET`); let `go-live.sh` generate the two session keys (Q8); set
`APP_HOME` in `bynk.toml`. The routes answer `503` until the secret is set, so merge before enabling.
Production last.

## Tests

Unit tests (`tests/`, `by User("ada")` at `system` tier, GitHub and secrets stubbed) and
`check-accounts.sh` end to end against `scripts/fake-github.py`, extended with the
authorise and code-exchange endpoints. Each refusal asserts the status **and** that
nothing changed (no org claimed, no token minted, no cookie set).

- **State:** tampered cookie; absent cookie; `state` not equal to the cookie's; a state
  cookie from another browser (login CSRF); the same callback replayed after
  `LoginState.expire` (the code is single-use at GitHub); a code for another client.
- **Redirect:** `return` of `//evil`, `https://evil`, `\\evil`, a control character, over
  length: all fall back to `APP_HOME`; GitHub's `error_description` is never reflected.
- **Origin:** a `POST`, `PUT` and `DELETE` from an unlisted `Origin`, from a sibling
  subdomain, from `null`, with neither header, with `Sec-Fetch-Site: none`: exactly `401`
  with nothing changed (the cookie arm fails its check, the request falls to `Visitor`,
  which has no bearer). With a valid bearer added, the bearer admits it. A listed origin
  passes. If the seam's answer ever changes, this test shows it.
- **Wrong routes:** a valid cookie on `PUT /api/…`, `POST …/yank`, `/account/trusted/exchange`,
  `/_operator/withdraw/…`, `/_status/export`: all exactly `401`, nothing changed. A guard
  script, scoped **by route**, lists the only routes that may take `Web` (`/account/me`,
  `/account/orgs…`, `/account/session*`, the owner-only `/account/orgs/<org>/trusted…`),
  fails CI on any other, and names `/account/trusted/exchange` and everything under
  `/api` and `/_operator` as forbidden, though they share files with allowed routes.
- **Precedence:** bearer and cookie both valid: the bearer's person is used; invalid
  bearer and valid cookie: `401`; operator token on `/account/me`, `/account/orgs`: `401`.
- **Lifetime:** idle past 24 hours: `401`; renew inside 24 hours keeps it; renew inside the
  five-minute throttle: `renewed: false`; past 30 days since `signedInAt`: `401` with no
  re-issue; sign-out then replaying the same cookie: `401`, but a cookie from before the last
  renewal still works until it lapses (pinned); `revokeAll` ends two sessions; past the
  cap, then sign in again: the old cookie is still `401`; two sessions renewing within
  five minutes: the second is refused with `retryAfter` and succeeds on retry.
- **Secret:** `GITHUB_CLIENT_SECRET` unset: `503` on both login routes, and the log and
  every answer lack the secret and the string "client_secret".
- **Caching:** every answer from the new routes has `Cache-Control: no-store`, none is
  `public`, none carries `Vary: Cookie`. (The runtime forces `private` on a `Set-Cookie`
  response; the check pins that `noStore` wins.)
- **Device flow unchanged:** `bynk login`, `bynka_` sign-out, and an existing `Session`
  all still work. `check-upgrade.sh`: old accounts, tokens and sessions read after the
  upgrade.

## Slices (one PR each, in merge order)

0. **Prerequisite: #33 (`GET /account/me`) merged**, written against `principal`.
1. **The GitHub web flow.** `github.bynk`: the authorise URL, PKCE, the code exchange,
   the `503` when the secret is unset. `fake-github.py` endpoints. The deploy
   workflow's `GITHUB_CLIENT_SECRET` and the two session keys, `go-live.sh`'s prompt,
   key generation and secret writes, the README's Secrets rows. *Accept:* unit tests for the URL, the exchange and the refusal;
   no route yet; the secret absent from logs. First confirm against GitHub's docs that
   the app accepts `code_challenge`/`code_verifier` (S256); if not, `state` bound to
   the browser cookie stands alone and PKCE is dropped.
2. **Cookie sign-in; reads, renew and sign-out.** `Web`, `LoginState`, `WebAccount`, the two login
   routes, `renew`, sign-out, `/account/me` (and `/account/orgs` when #34 lands) on
   `Web | Visitor`. Schema lock, `check-upgrade.sh`, README "Accounts", "The GitHub OAuth
   app" and the "no cookie" text. *Accept:* the state, redirect, lifetime, secret and
   caching tests, operator `401`, and the Origin cases (unlisted origin, sibling subdomain,
   `null`, neither header) for `renew` and the cookie `DELETE /account/session`, which are
   unsafe methods. No other state-changing route takes the cookie yet.
3. **The cookie on state-changing person routes.** Claim, blocked, members, token mint
   and revoke, trusted-publisher register and delete; `DELETE /account/sessions`; the
   guard script. README Accounts table and CORS paragraph. *Accept:* the Origin,
   wrong-route and precedence tests.
4. **Enable.** Operator steps above, staging first, with a manual sign-in on the
   staging UI; then production. No code, so no PR beyond a README line if it moved.
