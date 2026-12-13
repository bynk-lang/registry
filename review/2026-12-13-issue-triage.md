# Issue triage, 13 December 2026

_A dated snapshot for the maintainer, not the specification. Its file and line references go stale as the code changes._

Lane T1, read-only. Repository `bynk-lang/registry` at `main` = `92a3ed7` (#41, CORS). Open issues: #30, #31, #32, #33, #34, #35, #36, #39 (re-listed with `gh api`, skipping pull requests; no others). No issue was touched.

Context that changes several bodies: #27 is done (#37, #38, #40: `accounts.bynk` is now four files, `publish.bynk` four), #28 is merged (a GitHub outage is `502 github`), and #29 is closed by #41 (CORS on `files`, `account`, `trusted`; `AppOrigins` in `src/registry/store/accounts.bynk:53`; `APP_ORIGINS` in `bynk.toml:26,32`). #41 deliberately left "#35's CSRF header" for #35.

## Summary

| # | Title | Class | Needs design doc? | Size | Cross-repo |
|---|---|---|---|---|---|
| 39 | Reserve UI route names | **UPDATE** (then code) | No | S | none |
| 33 | `GET /account/me` | **UPDATE** (then code) | No | S | optional CLI follow-up |
| 35 | GitHub web sign-in, cookie session | **UPDATE** (decision is made; open points remain) | **Yes** | L | probably (`SignedCookie`, see below) |
| 34 | List a person's organisations | **KEEP** (small body edit) | Short note | M | none (CLI `org list` later) |
| 30 | Catalogue | **NEEDS-DECISION** | **Yes** | L | none |
| 31 | Publish time and publisher | **KEEP** (one correction) | Short note | M | none |
| 32 | Description, licence, repository | **KEEP** | No for the registry side | M (registry), M (bynk) | **Yes: `bynk-registry-core`** |
| 36 | Web UI tracker | **UPDATE** | n/a | n/a | n/a |

No issue is CLOSE-DONE, CLOSE-SUPERSEDED or CLOSE-OBSOLETE. #29 is already closed; #36's checkbox for it should be ticked.

---

## #39 Reserve organisation names the web UI uses as routes

**Class: UPDATE** (small), then straightforward code.

**Evidence.**
- `isReserved` is at `src/registry/paths.bynk:61-80`; it holds `bynk`, `bynk-*`, `bynklang`, `cloudflare`, `cloud-flare`, `workers`, `cloudflare-workers`, `npm`, `npmjs`, `node`, `nodejs`, `deno`, `denoland`, `registry`, `official`, `admin`, `root`. None of the nine proposed names is there, so nothing is done. The issue's statement "The list already holds `registry`, `official`, `admin` and `root`" is correct.
- Where it bites: the only caller is the claim route, `src/registry/store/accounts.bynk` (`if isReserved(org) && p != Operator` → `403 reserved`). So an operator can still claim a reserved name for its rightful owner, which is what the "ask the operators" wording in the README relies on.
- The README's reserved-names list is prose in "Names" (`README.md`, "**Names.** … `bynk` and `bynk-*`, `cloudflare`, `workers`, `npm`, `node`, `deno` and impersonations of them"). It is not a table, and it does not list `registry`, `official`, `admin`, `root` either.
- `tests/paths.bynk` (the file the issue says to update) has **no test of `isReserved` at all** (cases are for `isOrg`, `isPackage`, `isHex`, key layout). The issue says "update … the test in `tests/paths.bynk`"; there is no existing test to update.
- The issue's "Names starting with `_` … are already invalid organisation names" is right: `Org` is `[a-z][a-z0-9-]*` (`paths.bynk:8`).
- Production claim check: #39's "Checks" section already requires an operator to check production and staging first. I can't do that from here (no operator token), so it stays a pre-merge step for the maintainer.

**Proposed edit to the issue text.**
1. In "Checks", replace "Update the README's reserved-names list and the test in `tests/paths.bynk`." with: "Update the README's **Names** paragraph (it lists only some reserved names today; list the whole set or point at `isReserved`), and **add** an `isReserved` test to `tests/paths.bynk` (there is none today): each new name is reserved, a near-miss (`accounts`, `searching`) is not, and `bynk-`-prefixed names still are."
2. Add: "`isReserved` is checked only on the claim route, and an operator may still claim a reserved name. Add `scripts/check-accounts.sh` coverage: a person's claim of `account` is `403 reserved`, an operator's claim for an owner succeeds."
3. Add the decision to take: `docs`, `about`, `privacy`, `login`, `logout`, `settings` and `search` are plausible real organisation names for real people. Reserving is permanent in practice (a later release can't take a claimed name back). The maintainer has already decided; keep, but record that a name found claimed in production moves to a UI prefix for that route only.

**Obvious work?** Yes, code straight away after the pre-merge claims check. One-line list change, one test, one README edit, one e2e assertion.

**Dependencies.** None on other issues for the code. It must merge **before** the UI ships any of those routes, and before the claim check goes stale (names can be claimed meanwhile, so do the operator check on the day of merging). Not in `bynk-lang/bynk`.

**Size: S.**

**Risk.** Security-light. Fail-closed direction (more refusals). The one real risk is operational: a name already claimed. See "Decisions" 5.

---

## #33 Add `GET /account/me`

**Class: UPDATE** (the body predates the file splits and #41), then straightforward code.

**Evidence.**
- Still absent: `src/registry/store/accounts.bynk` has no `/account/me` route; the routes are login, poll, `DELETE /account/session`, and the `orgs` routes.
- The body says "`Session.who` already has the user; the expiry needs a small read on `Session`". Confirmed and now in `src/registry/store/account_tokens.bynk:123-156`: `Session` stores `user` and `expiresAt` but only `who(now)` and `end()` are exposed. A new `call` is needed, e.g. `expires()`, or change `who` to return both. Note that `Accounts.principal` (`account_tokens.bynk:211-236`) returns `Option[Principal]` and discards the expiry, so a new `Accounts` capability function (or a `Session` read) is needed, not a one-liner in the route.
- "`401` (the existing `signInFirst` answer)": `signInFirst` is now in `src/registry/store/problems.bynk` (#37), not `accounts.bynk`.
- "an operator token answers `{"operator": true}` or `401`": `principal` returns `Operator` for an operator token with `operate` (`account_tokens.bynk:222-232`), so this case is reachable and needs a decision. **Recommendation: `401`.** An operator token has no person and no expiry, and `{"operator": true}` hands a script a way to probe whether a token is an operator token. Keep the route about people.
- CORS is already done for the account service (#41): a browser on an allowed origin can already call it; `authorization` is in the allowed headers (`accounts.bynk:78-82`). The body doesn't need CORS text, but its "Part of the registry web UI" line and the issue should say that once #35 lands the route must also accept the cookie (see #35). Build `/account/me` against `Accounts.principal`'s successor now so it doesn't need rework.
- "`no-store`": a non-`@cache` `GET` is already `no-store` (README "Reading": "any other `GET` … the account API"), so nothing to add; just assert it in `check-accounts.sh`.
- Expiry type: `SignedIn.expiresAt` is epoch **milliseconds** as `Int` (`account_tokens.bynk:186-190`). The new answer should use the same unit.

**Proposed edit to the issue text.**
- Replace "(`Session.who` already has the user; the expiry needs a small read on `Session`)" with "(`Session` in `src/registry/store/account_tokens.bynk` stores `user` and `expiresAt` but exposes only `who(now)`; add a read that returns both, and a function on the `Accounts` capability that returns them, since `Accounts.principal` returns only the `Principal`)".
- Replace the operator bullet with: "an operator token answers `401`: it isn't a person, has no expiry, and the route shouldn't tell a caller what kind of token it holds."
- Replace "`signInFirst`" location: "(`problems.bynk`)". State `expiresAt` is epoch milliseconds, as in `SignedIn`.
- Add: "Once #35 lands, the route also accepts the web session cookie, and for a cookie session `expiresAt` is the sliding expiry."
- "Same `@rateLimit(AccountLimit, key: clientIp)`": fine. Add a unit test for `401` on a lapsed session and an e2e case in `scripts/check-accounts.sh`.

**Obvious work?** Yes. **Size: S.**

**Dependencies.** Independent. #35 will extend it. The CLI `login --status` mention is a cross-repository idea in `bynk-lang/bynk` (nice-to-have, not needed).

**Risk.** Low: a read of an existing session by its own bearer token. Make sure the answer is `no-store`, never returns the token or the digest, and a lapsed or signed-out session is `401` (fail closed).

---

## #35 GitHub web sign-in for the browser UI, keeping the device flow for the CLI

**Class: UPDATE.** The maintainer's decision (comment of 13 Dec, option 3, 24-hour sliding session per #36) is made, so this is no longer a question; the body is now misleading because it still frames four options and suggests option 1 or 2. Rewrite the body (and fold the comment into it) into a specification.

**Evidence.**
- The decision and its build list are in the comment ("Decision (Matthew, 13 Dec) … option 3"). #36 records "web sessions last 24 hours, sliding".
- Nothing built yet: no `github/callback`, no cookie, no secret. `GITHUB_CLIENT_SECRET` is not in the README's Secrets table (`README.md`, "### Secrets"), and "The GitHub OAuth app" paragraph still says "enable **device flow**, and leave the callback URL empty. The device flow needs no client secret, so none is created". Both are now wrong for the plan and the README text must change in the implementing PR.
- `src/registry/store/github.bynk` implements the device flow only (`start`, `poll`, `lookup`, `repository`); the user lookup after the token exchange is reused (comment: "The GitHub user lookup and `Session` agent are shared").
- Session is `SessionLasts = 30.days` fixed at sign-in (`account_tokens.bynk:208`); `Session` has no slide, so the 24 hours sliding needs a new stored field or a different expiry write (a **stored-shape change** on `Session`, hence `migrate from` and `scripts/check-upgrade.sh`; `Session` already has a `migrate from 1`, so this will be `migrate from 2`).
- The account routes read the token by hand from the bearer header (`accounts.bynk` comment at the top of `service account`; `headers.bearer()`); a cookie path means every route's `Accounts.principal(headers.bearer())` becomes `principal(headers)` or similar. That is a mechanical change across every account route, and `trusted.bynk` and `operator.bynk` callers need checking.
- CORS: #41 already sets `credentials: true` with exact origins on `account` and `trusted` (`accounts.bynk:78-82`), as the comment asks. The "CORS gets credentials" bullet in the comment is therefore **done**. Remove it from the list.
- `SignedCookie` (the Bynk actor named in the body): I did not find it used anywhere in this repository (`grep -rn SignedCookie src README.md` finds only the comment `accounts.bynk:51` mentioning "cookie session"). Whether it exists with `sessions = true` in `v0.940.0` is a **cross-repository question** for `bynk-lang/bynk`: confirm its actor semantics, how a cookie session is revoked, and whether it can read `Origin`. FINDING for the coordinator, below.

**Proposed edit to the issue text.** Replace the whole body with the decision and the build list from the comment, with these changes:
1. Drop the four-options discussion (keep one line pointing to this issue's history).
2. Mark "CORS gets credentials" as done in #41; keep "CSRF header and `Origin` check" as the remaining CORS-related item, because #41 left it for here.
3. Add **"Open points that need deciding before code"** (see the decisions section): session store design (a second `Session` kind or the same agent with a `kind` and slide), cookie name and whether the UI host is in fact same-site with the registry, post-login redirect allow-list source (`APP_ORIGINS`, or a separate `APP_HOME`), PKCE and `state` storage (signed cookie vs a short-lived agent keyed by the state digest), what the callback does when the user is already signed in, sign-out for cookie sessions (a `DELETE /account/session` that also clears the cookie), and the staging OAuth app.
4. Add the **tests list**: tampered/absent/replayed `state`; a callback with a code for another client; redirect target not on the allow-list is never followed; a cookie session without the custom header or with a foreign `Origin` is refused on every state-changing route; a bearer token is unaffected; session slides by use and lapses after 24 hours idle; sign-out kills the cookie server-side; device flow still works.
5. Add: "Update README: Secrets table (`GITHUB_CLIENT_SECRET`), 'The GitHub OAuth app' (callback URL, a client secret now exists), Accounts table (new routes), deploy secrets table, `go-live.sh`."

**Needs design doc first? Yes.** It is the largest, riskiest change in the programme: a new secret, a new credential type (a cookie) beside the bearer, a CSRF surface on every state-changing route, a stored-shape change on `Session`, and a README rewrite of a property the project advertises ("no cookie, no GitHub credential kept", `README.md` "Accounts"). A design document (route-by-route, the CSRF rule, the session model, what is `no-store`, the migration, the test plan) should be reviewed before code. It should be 2-3 pages and is the first deliverable of that lane.

**Dependencies.**
- #33 (me) should be accepted for cookie sessions as well; do #33 first.
- #34 (orgs) uses the same `principal` function: sequence after the cookie work, or write both against `principal(headers)`.
- `bynk-lang/bynk`: confirm `SignedCookie` (and `sessions = true`) exist in the pinned `v0.940.0`; if not, that is a **toolchain release first** (README: "A capability the service needs lands in `bynk-lang/bynk` first, ships in a release, and the service then bumps its pin", and the bump PR "changes that one line, and nothing else").
- An operator step outside git: the GitHub OAuth app(s), callback URLs, `GITHUB_CLIENT_SECRET` in each GitHub environment (E3: never in git).

**Size: L.**

**Risks.** Highest in the programme. Authentication and authorisation (the cookie is a second way to be authorised: every route has to accept it, and **only** the right routes: the **publish API and operator routes must not accept a cookie**; the account routes only with the CSRF defence). Edge cache: every callback and session answer must be `no-store`, never `public`; a redirect with `Set-Cookie` that is cacheable would be a session fixation. Stored state: a `Session` migration. Secrets: the client secret must never be logged or echoed (`Secrets.get(...).reveal()` only at the call). Open-redirect: allow-list only. **Fail closed**: anything that doesn't verify `state` and `Origin` is `403`. A cookie plus bearer on the same request: define precedence and test it.

---

## #34 List the organisations a signed-in person belongs to

**Class: KEEP**, with a small clarification of the body. It is still wanted (#36: "#34 unblocks a dashboard") and the design is sound.

**Evidence.**
- Absent: no `Memberships` agent or `GET /account/orgs` anywhere in `src/` (the account service has `POST/GET /account/orgs/:org` only, `accounts.bynk`).
- The body's premises hold: `Organisation` keys by name with `members` inside (`organisations.bynk:79-86`); `tokens` is `@indexed(by: mintedBy)` (line 85); `Directory` is one agent holding a `Cell[List[String]]` of all organisations (`export.bynk:20-37`).
- Where membership changes today: claim (`organisations.bynk:103`, via `accounts.bynk` claim route which also writes `Directory`), `addMember` (line 171), `removeMember` (line 179), `restore` (line 139, via `PUT /_operator/orgs/<org>`, `operator.bynk:457`, which also writes `Directory`). That is the full set of write sites the body lists. A claim by an **operator for an owner** also writes membership for the named owner, not the operator.
- Stale file reference check: the body names no files, so there is nothing to correct for #27/#38.
- A subtle point the body doesn't state: `Organisation.view(who)` returns `None` for a non-member (`organisations.bynk:295-313`), so "filter through `Organisation.view`" works as the safety net the body describes, but `view` loads **every token and trusted publisher** of each organisation. A list of 50 organisations would fan out 50 heavy reads. A lighter `Organisation.roleOf(who)` call returning `owner | member | none` plus `blocked` should be added for this.
- Removal order: when a person **loses** membership (`removeMember`), the organisation is changed first and the index entry removed second, so a failure leaves an extra entry (filtered at read) rather than a missing one. The body already states this ("Order the writes so a failure part-way leaves an extra entry rather than a missing one"); keep it.
- Export: the body says "Consider exporting it". The index is **derived** from `Organisation` state, so it should not be exported; it should be rebuilt after a restore (restore already writes `Directory`; make it write `Memberships` too). Decide, and say so in the body.
- Backfill: "from `Directory` once" is right; `Directory.list()` is cheap and the per-organisation `snapshot()` already exists (`organisations.bynk:119`, used by the export), so the backfill is a loop over those, as an operator route or an idempotent pass in the export cron. Prefer a route (`POST /_operator/memberships/rebuild`) since a cron `fetch` restriction applies to purges, not to this, but an operator route is more testable.

**Proposed edit to the issue text.**
- Add under Proposal: "Add a light `Organisation.roleOf(user)` returning owner / member / none and `blocked`; `GET /account/orgs` calls it per index entry instead of `view`, which also loads every token and trusted publisher."
- Replace "Consider exporting it, or rebuilding it after a restore from `agents/orgs/*.json`." with "Not exported (it is derived). `PUT /_operator/orgs/<org>` and the backfill rebuild it."
- Add: "The route is `GET /account/orgs` with an account token; `GET /account/orgs/<org>` keeps its meaning. Check the router distinguishes `/account/orgs` from `/account/orgs/:org`; add an e2e case."
- Add "An operator token answers `401` here, as for `/account/me` (#33)."
- Add the `check-upgrade.sh` note: a **new** agent with no migration has no old state, so no `migrate from` is needed, but the check script should prove an upgrade from the old tree leaves the index empty and the backfill fills it.

**Needs design doc?** A short one inside the PR description is enough; the shape is already specified. **Size: M** (new agent, five write sites, a read route, a backfill, tests).

**Dependencies.** None hard. Prefer after #33 so the two share the "person from session" plumbing. Soft ordering with #35: land #34 slice 1 before #35's slice (b), or write #34 against `principal(headers)` from the start, to avoid rewriting. Not in `bynk-lang/bynk` (CLI `bynk org list` is a follow-up there, to be raised by the coordinator).

**Risks.** Stored state: a new agent; the only hazard is a write order that can **miss** an entry (the claim is first-come, so a lost index write would leave the owner unable to see their own organisation in the dashboard, though the organisation still works). Authorisation: never show an organisation a person can't see, and don't leak blocked organisations' existence to non-members: the filter via the organisation is the guard, so test it (removed member, stale entry). Rate limit: the same `AccountLimit`.

---

## #30 Serve a catalogue of packages for browsing and search

**Class: NEEDS-DECISION.** The body is accurate, but its design leaves choices that change cost, security and the edge-cache behaviour, and it is the load-bearing issue for browse and search.

**Evidence.**
- Absent: no `catalogue` anywhere in `src/` or the README.
- The body's key claim "nothing lists them" is right: `Directory` lists **organisations** only (`export.bynk:20-37`); there is no organisation→packages map. `PackageIndex` is keyed `"<org>/<package>"` (`package_index.bynk:15-16`) and agents can't be enumerated. The only package enumeration today is a **bucket listing** in the export (`Store.list(None, cursor)`, `export.bynk:253`; `agents/packages/<org>/<package>.json` is written from it, around line 274).
- The route collision is real: `GET /:org/:package` (`files.bynk:58-68`) matches every two-segment path. `catalogue.json` is **one** segment, so it doesn't collide with `/:org/:package`, and no organisation can be named `catalogue.json` because `Org` is `[a-z][a-z0-9-]*` and a `.` is invalid. `/config.json` is already served the same way (`files.bynk:50`), which is a good precedent. `/_/catalogue` would also be safe (names can't start with `_`).
- The README's cache table says "any other `GET` … `no-store`" and `@cache(maxAge: 60.seconds, scope: public)` is the pattern for index files (`files.bynk:49,58`), so a catalogue route is `@cache(60s, public)` and `by Visitor`.
- CORS is done for reads (`files` service: `origins: ["*"]`, #41): a catalogue added to `files` inherits it, which is wanted.
- The export copies everything in the store bucket: if the catalogue is a bucket object (`catalogue.json`) it is copied for free; if it is an agent's state it is not (and would be rebuilt after a restore).

**The question.** Where does the catalogue live and how is it kept right?

| Option | How | Pros | Cons |
|---|---|---|---|
| A. **One `Catalogue` agent holding all rows**, written by `PackageIndex` on every change; `GET /catalogue.json` reads and renders it | One hot agent; every publish, yank and takedown calls it | Strong ordering; no listing | A single writer for the whole registry (the `Directory` comment itself notes "a single agent is no hot spot" only because claims are rare); a catalogue of N packages is one record rewritten per publish, O(N) writes; publish latency and a new failure mode for publishing (**a publish must never fail because the catalogue did**) |
| B. **Per-package projection rows plus a periodic or on-demand assembler** | `PackageIndex` writes its own summary (`_catalogue/<org>/<package>.json` in the bucket, same call as the index file); `catalogue.json` is rebuilt from that prefix on each change that matters (below), with an hourly pass only as a repair, and cached 60s | No hot agent; the summary row is written beside the index file the same way the index file already is; a stale catalogue self-heals; export copies the rows | Two-stage staleness (row, then assembly); bucket listing cost grows with N; need a cron or lazy build; objects under a new prefix need name-collision care with `dl/` and `<org>/<package>` keys |
| C. **Assemble on read from the bucket listing** (no stored catalogue) | Listing + reading every index at request time, edge-cached | Nothing to keep right; zero new state; backfill is free | O(N) reads per cache miss, per location; first request after the 60s expiry is slow and expensive; Worker CPU/subrequest limits at a few hundred packages |
| D. **Defer the registry catalogue; the UI builds its own from the export or a static snapshot** | The UI's repo owns a build-time crawl | No registry change | Not live; needs listing access that doesn't exist; contradicts #36's "registry side" scope |

**Recommendation: B**, with the row written by `PackageIndex` (the same call that rewrites the index file, so it is ordered with it and repairs itself the way "Rewriting repairs a projection a failed write left behind" does, `package_index.bynk:42`) and `catalogue.json` stored and served as is. A yank, un-yank, takedown, block or unblock must rebuild and purge `/catalogue.json` (or reach it within the README's 60-second bound); a publish may lag the usual 60 seconds. The hourly cron tick is only a repair pass, never the way a takedown reaches the catalogue. Open question for the #30 design: how the rebuild is triggered without making a publish or a yank fail, and how it stays within the purge rate limit. A row write failure must be **logged and swallowed**, never failing the publish; the row is a projection, the index file is the authority. Start with name, latest non-yanked version, version count, `allYankedOrWithdrawn`. Add #31 and #32 fields later by extending the row (the row's own JSON, additive).
- Pick `/catalogue.json` (one segment, sibling to `/config.json`, no regex collision). It needs no reservation, because `.` isn't legal in an `Org`, but a unit test should assert `!isOrg("catalogue.json")`.
- Blocked organisations: the row must carry `blocked` or the assembler must skip packages whose organisation is blocked (needs a read of `Organisation.status`). Withdrawn: a version withdrawn from a package with no live version shows `allWithdrawn`.
- Bucket keys: if rows live in the store bucket they appear in the **export** and in `GET /<org>/<package>` space: use a prefix no `Org` can start with: `_catalogue/<org>/<package>` (`_` is never a valid first character, `paths.bynk:8`). A plain `catalogue/` would collide with an organisation named `catalogue`, whose index files are `catalogue/<package>`. Verify the router never serves these keys. The design must also say how the export copies them, how a restore and `seed/seed.sh` treat them (rebuilt or copied), and settle an open question: the README says the bucket mirrors a static registry directory exactly ("A seed is a copy of such a directory, and an export is the reverse"), so are these objects an accepted exception, or should the rows live outside the store bucket? The triage leaves that to the design.

**Needs design doc first? Yes**, a short one: it is the first thing that writes a second projection from `PackageIndex`, adds a new stored object class to the bucket (affecting export, restore and `check-upgrade`), and sets the data the UI's search depends on.

**Dependencies.** #31 and #32 add fields to the row and should **follow** this issue, but design the row as extensible now. #39 should land before the UI uses names; unrelated to the catalogue itself. None in `bynk-lang/bynk` for the first slice (name, versions, yanked).

**Size: L.** (Row projection in `PackageIndex` + assembler + route + backfill + export/restore + tests + README.)

**Risks.** Publishing: the projection write sits on the publish path; a bug there blocks every publish (hence swallow-and-log, and a unit test that a failing row write still publishes). Edge cache: `public` and the same bytes for everyone (`by Visitor`); never include anything caller-dependent. Stored state: new bucket prefix and, if an agent is used, a new agent (no migration needed for a new agent, but the upgrade check must prove an old tree's state yields a correct catalogue after backfill). Untrusted text: names are validated; descriptions (later) are untrusted. Size: bound the document (paging, or a `/catalogue/<n>.json` split if N grows; state the ceiling in the design).

---

## #31 Record when each version was published, and by whom

**Class: KEEP**, with one correction: the publisher cannot be read later, so it must be captured at publish time.

**Evidence.**
- The body's premise is right: `PackageIndex` stores `lines: Cell[List[Line]]` where `Line` is `bynk-registry-core`'s type (`package_index.bynk:7,18`); its fields (`name, version, checksum, deps, npm, toolchain, yanked, withdrawn, sig`) come from the shared crate. Nothing records a time or a publisher.
- "Keep … beside each line in `PackageIndex`, not in the line": the right call. A parallel `store published: Map[String, PublishRecord]` keyed by version is additive.
- **Stored-shape change**: adding a store field to `PackageIndex` is a change to its stored shape. The body says it needs `migrate from` and `check-upgrade.sh` coverage; check whether a purely additive `store` field with a default needs a migration step in Bynk or not (the existing migrations are for type changes: `PublishToken` `migrate from 1`, `Session` `migrate from 1`, `Organisation` `migrate from 2`). The implementing lane should test it with `scripts/check-upgrade.sh` against `origin/main` first, and only write a `migrate from` if the compiler/schema lock (`bynk.schema.lock`) demands it. `bynk.schema.lock` will change in any case.
- **Correction (publisher).** The publish path authorises with `Tokens.check(headers.bearer(), org, "publish")` (`publish.bynk:39`), which returns only a denial, and `PublishToken(digest).check(org, can, now)` (`account_tokens.bynk:100`) returns `TokenCheck`; the grant holds `org`, `can`, `expiresAt`, `revoked`, **not who minted it**. Who minted it is in `Organisation.tokens[<digest>].mintedBy` and `.note`. Two problems:
  1. A **trusted-publisher** token is minted as `Operator` (`trusted.bynk:297-303`), so `mintedBy` is `0` (`account_tokens.bynk:271-274`) and the repository is only in `note` as `"trusted: <repo>@<ref>"`. A person-minted token has the person's GitHub id in `mintedBy`.
  2. Token listings are **pruned** ("lapsed tokens are dropped as new ones are listed", `organisations.bynk:213-216`), and trusted tokens last 15 minutes; so the publisher **can't be looked up after the fact**. It must be read at publish time and stored beside the line then.
  So the proposal "(the token's organisation and, for an account-minted token, `mintedBy`; for a trusted-publisher token, the repository and workflow)" needs a real design: the `Tokens.check` result (or a new `Tokens.who`) must return a `Publisher` (`Person(id) | Trusted(repository, ref) | OperatorToken(sha256 prefix?)`). Operator tokens (`REGISTRY_TOKENS`) have no `mintedBy`; decide what to record (the token's sha256 is a stored secret digest: do not expose it in a public read; record "operator").
  The note on a trusted publisher also stores the **ref**, not the workflow; the workflow is in the OIDC claims (`job_workflow_ref`) at exchange time, not at publish time. If the workflow is wanted, put it in the grant (stored-shape change on `PublishToken` / `Grant`, `migrate from`).
- Privacy: showing a GitHub login (or id) of the publisher on a public page is a **privacy decision**; today nothing public names a person (index lines don't). Whether an account's GitHub login is exposed publicly by default is a maintainer decision (see Decisions).
- The backfill caveat is right and the README agrees archives are shared by tree (`package_index.bynk:140` `shared`). Backfill from R2 object upload time gives "approximate"; there is **no** publisher for backfilled versions, so that field must be optional.
- Yank/unyank/withdraw times: "if cheap": yes, `setYanked` and `withdraw` already rewrite the file in the same call (`package_index.bynk:97,132`); and the takedown log records `at` (`README` "Takedowns").
- Where it is served: "a per-package metadata read (or a sibling of the index file)". A sibling bucket object under `_meta/<org>/<package>` (the `_` prefix keeps it clear of every `Org`; the same export and seed question as #30 applies) or, better, **only through the catalogue (#30) plus a `GET /_/meta/...`**. Choose in the design note. If it is a bucket object it is exported and cached like the rest.

**Proposed edit to the issue text.**
- Under Proposal bullet 1, replace the publisher sentence with: "The publisher must be captured **at publish time**: a trusted-publisher token is minted as `Operator` (`mintedBy: 0`, repository only in the free-text `note`) and its listing is pruned within minutes, so it can't be recovered later. Have `Tokens.check` (or a new `Tokens.publisher`) return who the token belongs to: person id, trusted repository and ref, or 'operator'; record that. Never record a token digest."
- Add: "Decide whether a person's GitHub login is shown publicly (privacy)." (Decisions, 4.)
- Add: "New fields on `PackageIndex` or `Grant` change `bynk.schema.lock`."

**Needs design doc?** A short note (the publisher capture and the privacy choice are the design). Code straight away for the timestamp part. **Size: M.**

**Dependencies.** Feeds #30's row and the UI. Independent of #32. Possibly a **cross-repository** read: if the `Clock`/`Instant` use and the `Line` type are fixed there is nothing needed in `bynk-lang/bynk`. If the maintainer wants the workflow file recorded, it is available only through the OIDC claim path in this repository (`trusted.bynk`), not `bynk-lang/bynk`.

**Risks.** Publishing path (a new write in the append call; keep it in the same call as the append so the timestamp and the line commit together, and a failed timestamp must not drop the line); stored state (schema lock); privacy; **do not put it in the signed index file or `config.json`** (protocol, #36 constraint).

---

## #32 Keep each version's description, licence and repository

**Class: KEEP.** The body is current and correctly identifies the dependency; it has not been superseded. One factual check for the maintainer is below.

**Evidence.**
- `src/registry/admission.bynk` is the adapter: `Admit.admit` returns `Admitted { checksum, deps, npm, toolchain, archive }` (consumed at `package_index.bynk:7` as `Line, Admitted`; used in `publish.bynk` (`Admit.admit`)). The shape is the shared crate's ABI, as the body says; this repository can't add fields to it (E2: no Rust here).
- README "Building": "A capability the service needs lands in `bynk-lang/bynk` first, ships in a release, and the service then bumps its pin." So step 1 of the body is **cross-repository** and the bump is its own one-line PR (`bynk-toolchain`, currently `v0.940.0`).
- #36's gap list already says "(needs a `bynk-registry-core` change and release first)".
- Length limiting and escaping: "length-limit them at admission" must happen in `bynk-registry-core` (a protocol-neutral crate used by the client and the reference server too) or in this service after admission; the latter avoids changing shared admission rules, but then an oversized description is stored first. Recommend limiting **in this service on receipt**: store only the limited value and never refuse a publish over a descriptive field (refusing would change what is publishable). The maintainer decides (Decisions, 6).
- `repository` "checked as an `https` URL before it is rendered": do it at admission-time storage (store only valid https URLs, else `None`) as well as in the UI, so a `javascript:` URL is never stored.
- Backfill: "run admission over their archives once": there is no existing route that re-runs admission on stored archives; an operator route (`POST /_operator/backfill/...`) or a one-off pass. It must be idempotent and must **never alter** an archive or an index line (integrity: "a published index line is never rewritten").
- Admission needs a toolchain-pinned version: the module is the pinned release's. An old archive that the current release's admission rejects (a stricter rule) must be skipped, not fail the pass.

**Proposed edit to the issue text.**
- Mark the first step as cross-repository: "**Blocked on bynk-lang/bynk**: link or file the issue there; this issue's code can't start until a release carries it."
- Replace "Depends on the catalogue issue for where the values are served" with "Depends on #30 (the row) and optionally #31 (the same per-version record)."
- Add: "Store the length-limited fields only; `repository` only if it parses as an `https` URL; otherwise `None`. A backfill is an operator-only, idempotent pass that skips archives the pinned admission now refuses."
- Add the field-level limits to decide: description (e.g. 500 characters), licence (an SPDX expression, e.g. 128), repository (e.g. 256).

**Needs design doc?** No for the registry half (an extension of #30/#31's row). **Yes, but small, in `bynk-lang/bynk`** for the ABI change. **Size: M** here (plus M there).

**Dependencies.** Blocks on `bynk-lang/bynk` (`bynk-registry-core` ABI change and a release), then a toolchain bump PR here. Follows #30 (or #31) for where it is stored.

**Risks.** Cross-repository ordering. Untrusted text. Don't let a registry-side limit disagree with the client's manifest reader. Stored state (the row/`PackageIndex` shape). A bad toolchain bump can stop deploys (E5 protects redeploys).

---

## #36 Registry web UI: what the registry needs

**Class: UPDATE** (tracker).

**Evidence and edits.**
- "- [ ] #29 CORS": **done**, closed by #41 → tick it. Add "(#41; the CSRF header and `Origin` check remain, under #35)".
- #35 line: "(decided 13 Dec; web sessions last 24 hours, sliding)": correct. Add "needs a design document first; see the triage".
- Constraint "**Rate limits.** Browser-to-registry calls keep that per person; calls relayed through a UI server would share one budget (see #35).": still right in the cookie plan; the maintainer's comment says "Browser calls still arrive from the person's own IP, so the 60-a-minute account limit stays per person".
- "Its own host … needs #29": #29 is done; reword to "uses #29, done in #41".
- "Suggested order": "#29 and #33 are small and unblock a first slice": #29 is done. The suggested order should be replaced with the plan below.
- Add **"Not in the registry's scope but needed by the UI"**: the `bynk-lang/bynk` change for #32, and the UI's own CSP and escaping.
- Missing from the gap list (new, for the maintainer to file or not): a **cache-bypass for the signed-in UI**, i.e. nothing (the account API is already `no-store`); a **per-package metadata read** (part of #31, not listed); a **`DELETE`/sign-out** that also clears the cookie (part of #35). No new issue is needed for these; fold into the issues above.

**Obvious work?** No code. **Size: S** (edit only).

---

## Cross-issue dependencies

```
#39 ────────────────────────────────► (UI routes; independent)
#33 ──► #35 (cookie accepted by /me)      #33 ── CLI `login --status` (bynk-lang/bynk, optional)
#34 ··► #35 (soft: both change how a route reads the caller; land #34 slice 1 first, or write it against principal(headers))
#30 ──► #31 ──► (more fields in the row)
#30 ──► #32 ◄── bynk-lang/bynk: bynk-registry-core ABI + release + toolchain bump here
#35 ◄── bynk-lang/bynk: confirm SignedCookie semantics in v0.940.0 (or a release carrying it)
```

## Plan

**Batch 1: small and independent (one lane, three PRs, can start now).**
- #39 reserved names: PR 1 (after an operator confirms none is claimed in production or staging).
- #33 `GET /account/me`: PR 2, written against a new `Accounts` function that returns the person **and** expiry, so #35 can extend it.
- #34 `GET /account/orgs` slice 1 (the `Memberships` agent, write sites, read route, no backfill): PR 3. Slice 2: backfill route and `check-upgrade` coverage. Slice 3: restore also writes the index.
- *Unblocks*: a first UI slice (package page for a known name already works with #41; sign-in with the device flow, account page, organisation list).
- *Parallel with*: Batch 2 (design) and Batch 4 (cross-repo).
- *Risk*: low; #34's index write order and filter-at-read are the care points. Everything is `no-store`.

**Batch 2: designs (no code; can run now, in parallel with Batch 1).**
- Design note for #35 (cookie session) and for #30 (+ #31's record). Maintainer reviews both before any code. This is where decisions 1-3 are taken.

**Batch 3: the catalogue and its fields (after Batch 2's #30 design is accepted).**
- #30 slice 1 (row + route + backfill), #31 slice (publish time, then publisher once decided). One lane, sequential, one PR per slice.
- *Unblocks*: browse and search in the UI.
- *Risk*: touches publishing, stored state and the edge cache; require a unit test that a failing projection write doesn't fail a publish, an upgrade test and a `check-read-path.sh` caching assertion.

**Batch 4: cross-repository (coordinator routes it).**
- `bynk-lang/bynk`: `bynk-registry-core` returns `description`, `license`, `repository`; release; then a one-line `bynk-toolchain` bump PR here (CI is the proof). In the same visit, confirm `SignedCookie` for #35.
- *Unblocks*: #32 here.
- *Parallel with*: everything above.

**Batch 5: cookie sign-in (after #33 and the #35 design are accepted).**
- #35 in slices, each its own PR: (a) `Session` kind and sliding expiry with migration; (b) `principal(headers)` accepting a cookie, with the CSRF rule on state-changing routes (this slice lands the "custom header + `Origin` allow-list" that #41 left for #35); (c) the redirect and callback routes with `state` and PKCE; (d) README, go-live, secrets. Secrets and OAuth apps are operator steps outside git.
- *Unblocks*: the UI's real sign-in.
- *Risk*: highest; see #35. Do not merge (c) without (b); do not enable the routes in production before an operator has set the secret (the route must be `503`/a clear refusal, never a silent device-flow fallback, when `GITHUB_CLIENT_SECRET` is unset).

**Batch 6: #32's registry half** (after Batch 3's row and Batch 4's release). **#36** tracker edits can happen at any time.

Parallelism: 1 ∥ 2 ∥ 4; then 3 and 5 can run in parallel with each other (they touch different files: `package_index.bynk`/`files.bynk` versus `accounts.bynk`/`account_tokens.bynk`/`github.bynk`); 6 last. #34 and #35(b) both change how a route reads the caller, so land #34 slice 1 before 5(b), or write #34 against `principal(headers)` from the start.

**Cross-cutting risks for every batch.**
- Edge cache: every new account route `no-store` (the default for a non-`@cache` `GET`); the catalogue `public` and identical for every caller; never `Vary` on a cookie for a `public` route.
- Stored state: `bynk.schema.lock` changes in #31, #34, #35; each needs a `check-upgrade.sh` case from `origin/main` and a statement of whether a `migrate from` is needed.
- Fail closed with refusal tests for every new route: no token, a lapsed session, a removed member, a foreign origin, a cookie without the custom header, a bad `state`.
- README is the specification: each PR updates it (Reading/cache table, Accounts table, Secrets, Limits).

## Findings (outside the issues' scope; for the coordinator)

1. **README "Accounts" is already contradicted by the plan.** It says "no password, no cookie" and "leave the callback URL empty … none is created". Not a bug today; flagged so #35's PR updates it, along with the `go-live.sh` prompts.
2. **`isReserved` has no test** (`tests/paths.bynk`), though #39 and the README speak of one. Folded into #39.
3. **`SignedCookie` availability** in `bynk-toolchain` `v0.940.0` is unverified from this repository: needs a check in `bynk-lang/bynk` (cross-repository).
4. **Trusted-publisher tokens are minted as `Operator`** (`trusted.bynk:297`), so the token listing shows `mintedBy: 0` for them; fine today, but #31 can't attribute a publish to a repository later (see #31).

## Decisions for the maintainer

1. **Catalogue storage (#30).** Options: A) one `Catalogue` agent; B) per-package rows written by `PackageIndex`, assembled into `/catalogue.json`; C) assemble on read from the bucket listing; D) leave it to the UI. *Recommend B*: no hot agent, ordered with the index write, self-repairing. A failed row write never fails a publish; yank, takedown and block rebuild and purge the catalogue, and the hourly pass is only a repair. Whether the `_catalogue/` objects live in the store bucket (an exception to the mirror-a-registry rule) or outside it is a question for the design.
2. **Operator token on `/account/me` and `/account/orgs` (#33, #34).** Options: `401`; `{"operator": true}`. *Recommend `401`*: the routes are about people and shouldn't reveal token kinds.
3. **Session model for the web (#35).** Options: a) the same `Session` agent with a `kind` and a sliding expiry written on use; b) a second agent (`WebSession`) with its own lifetime; c) rely wholly on `SignedCookie`'s own session store. *Recommend (a) or (c), decided after confirming `SignedCookie` in the pinned toolchain*; (b) only if (a) can't be migrated cleanly. 24 hours sliding as already decided; also set an absolute cap (e.g. 30 days) so a never-idle tab can't live forever.
4. **Is a publisher's identity public (#31)?** Options: show the GitHub login; show only "trusted publisher: repo" and "member of <org>" without the login; keep the publisher **private** (stored, not served). *Recommend the second*: organisation-level attribution, no personal names, by default; a person can ask for more.
5. **Reserved names that are already claimed (#39).** If an operator check finds one claimed (`docs`, `about`, `search`, `login`, `settings` are the likeliest), options: the UI uses a prefix for that route only; the operator contacts the owner; drop that name from the list. *Recommend the first*: reserving never touches an existing organisation (the issue says so).
6. **Where to length-limit descriptive fields (#32).** Options: in `bynk-registry-core` at admission (a shared rule, a protocol-adjacent change); in this service on receipt, storing only the limited value and never refusing a publish for a descriptive field; in this service, refusing an over-long description at publish. *Recommend the second*: limit on receipt, never refuse.
7. **Ordering.** Options: start the cookie design (Batch 2) now with Batch 1; or finish Batch 1 and the catalogue first. *Recommend both designs now, code for Batch 1 immediately, #30 code next, #35 code after #33*: the UI's first useful slice needs only Batch 1 plus #30.
