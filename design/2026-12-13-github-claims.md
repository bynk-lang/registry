# Organisation claims bound to GitHub (refs #34)

**Status: Settled** · Decided (13 December 2026), all fourteen questions answered; S0 gates S2, with A2 as the recorded fallback · S0 passed (14 December 2026) · S2 to S5 built (14 December 2026) · 13 December 2026 · Lane G1 · Refs #34 · Design only: no service code.

Today any signed-in person can claim any free organisation name, first come. The maintainer's concern is squatting, and their proposal is that a claim must be made against a GitHub organisation (or a person's own GitHub login) that the claimant really controls, since identity here is already GitHub. This document works out how to prove that control, what it changes for members, renames, operators and the web sign-in, and in what slices to build it. It ends with numbered open questions for the maintainer; nothing here is decided until they are answered.

**Read first:** the README (the specification), `design/2026-12-13-catalogue.md` and `design/2026-12-13-web-sign-in.md` (Settled). This document follows their conventions and changes neither.

## 1. What the code shows

- **A claim is a name and a first-come check.** `POST /_/account/orgs/<org>` (`accounts.bynk`, about line 179) checks `isOrg`, asks `Claimants.claimantOf` who the claim is for (the signed-in person, or for an operator the GitHub user named in `owner`), refuses `isReserved(org)` unless an operator is claiming, then calls `Organisation(org).claim(user, block)`, which sets `owner` if there is none and answers `Taken` otherwise. Nothing relates the name to the claimant. `block: true` holds a name "without publishing" and needs nothing more, so it is the cheapest squat there is.
- **An organisation stores a person, not a GitHub account.** `Organisation` holds `owner: Option[GitHubUser]` (`{id, login}`), a `members` map keyed by GitHub id, `blocked`, `tokens` and `trusted`. A `Memberships(user id)` agent lists a person's organisation names (#34); the `Directory` lists every organisation for the export.
- **Sign-in asks GitHub for nothing.** `github.bynk` runs the device flow with `GITHUB_CLIENT_ID` and no scopes, uses the access token once, on `GET /user`, to learn `{id, login}`, and drops it (README "Accounts": "no GitHub credential kept"). Web sign-in (Settled) keeps that: OAuth app, no scopes, now with a client secret for the redirect flow.
- **The server already calls GitHub as itself.** `GITHUB_API_TOKEN` (a fine-grained token with no permissions) backs `lookup(login)` and `repository(fullName)`. Only a `404` means "no such name"; anything else is `502 github` and nothing changes (README "When GitHub fails"). That rule is the model for every new call here.
- **Ids, not names, are what the registry already trusts.** Members and trusted publishers are stored by GitHub's numeric id, because a login "can be renamed and reused, an id can't" (`organisations.bynk`; README "Trusted publishing").
- **Operators.** A token with `operate` acts as any organisation's owner through the account API, claims a reserved name for its rightful owner, and so settles disputes (README "Accounts" and "Names"). There is no transfer operation.
- **The two organisations that exist.** Production has the maintainer's account and the operator-claimed `bynk-probe` (package `bynk-probe/hello`; it starts with `bynk-`, so `isReserved` holds it for operators).
- **A cron exists.** `export.bynk` has an hourly `on schedule`, and the catalogue design adds a one-minute tick, so a background re-check is not a new kind of thing.

## 2. What the rule fixes, and what it can't

Squatting now needs the squatter to hold the same name on GitHub. That removes the cheap attack (claim a thousand names with one account) and leaves two others, which no registry design can remove, because GitHub, not the registry, decides who owns a name:

- **Brand impersonation.** Anyone can create a GitHub organisation called `official` or `cloudflare-workers` if GitHub has it free. So `isReserved` must stay exactly as it is: owning a GitHub name doesn't make someone the brand. (Section 4, D7.)
- **Squatting GitHub itself.** Someone who registered the GitHub name first can claim the matching registry name first. The registry's remedy is the operators' dispute route, as today.

The rule also needs a cost bound, because GitHub organisations are free to create: a per-person cap on claims (Q9).

## 3. Prior art

**crates.io** (read from `rust-lang/crates.io` `main` on 13 December 2026): crate names are global, with no namespaces, but a crate can be owned by a GitHub team, written `github:<org>:<team>`.

- It asks for the **`read:org` scope at sign-in** (`src/controllers/session.rs`, `Scope::new("read:org")`) and **keeps each user's GitHub token, encrypted** (`gh_encrypted_token`).
- Adding a team requires the adder to be an active member of that team or an **active organisation owner** (`membership.state == "active" && role == "admin"`, via `/organizations/{org_id}/memberships/{login}`), and the team is stored by GitHub's **numeric team id and organisation id**, not its name.
- Having a token for each user means it can ask GitHub again later. I did not trace crates.io's per-publish team check, so I don't claim how often it asks. The lessons: owner-only for adding, ids for storage, and the cost of the token (which this registry's README promises never to keep).

**Maven Central**: `io.github.<user>` namespaces are verified by proving control of the GitHub account (from memory, a temporary public repository the Portal names). I couldn't re-check it: `central.sonatype.org` isn't reachable from this session. The lesson that stands without it: a name derived from the GitHub login, verified once, is what people accept for personal namespaces, and an organisation namespace needs an owner's act.

## 4. What GitHub's APIs give for each way of proving control

From GitHub's REST description (`github/rest-api-description`, read 13 December 2026) and docs (`github/docs`). Anything marked **S0** was to be confirmed against a real throwaway organisation and App before the design is built on it, because I couldn't create one (Section 11). **Confirmed by S0 (14 December 2026): see "S0 findings" below.**

| Way | Calls | What comes back | Needs | Weakness |
|---|---|---|---|---|
| **A1. GitHub App, server holds its key** | App JWT, then `GET /orgs/{org}/installation`; `POST /app/installations/{id}/access_tokens` (the installation token lasts one hour); `GET /orgs/{org}/memberships/{username}` with that token | the installation (`account.id`, `account.login`, `target_type: "Organization"`, `suspended_at`); `404` when the App isn't installed. Membership: `role` is `admin`, `member` or `billing_manager`, `state` is `active` or `pending`; `404` for no membership; `403` if the App lacks the permission | an **organisation owner** installs the App (docs: organisations where you are an owner appear in the install options); the App holds the *Members: read* organisation permission (S0: confirmed, C1); a stored **private key** and RS256 JWT signing in the Worker (S0: toolchain capability; GitHub accepted the App's JWT, C1, but the Worker's own signing is for S2 to build) | a registry-held secret (not a person's credential); the App's reach is read-only membership |
| **A2. GitHub App, user token once** | the App's own device flow at claim time; `GET /user/installations` (user token), `GET /user/memberships/orgs/{org}` (user token) | installations the user can access, with `account.id` and permissions; the user's `role` and `state` | the same install by an owner; no private key; GitHub user tokens from an App expire in 8 hours (docs) and are used once and dropped | a second authorisation at every claim; **no way to re-check later** without keeping the token; `GET /user/installations` lists installations the user can reach through "repositories or organisation membership", so whether an owner always sees a no-repository installation needed **S0**; S0 ran the A1 path only (C2, C10), so this A2 case (C10b) was not run and isn't needed while A1 stands |
| **B. `read:org` at sign-in** | `GET /user/memberships/orgs/{org}` with the user's OAuth token | `role` and `state`; `404` for a person with no affiliation; an organisation with OAuth app access restrictions hides itself from an unapproved app until an owner approves it | the scope on every sign-in, device and web; **a token kept** to re-check (crates.io's choice), or a one-shot check that can never be repeated | changes the consent screen for everyone; existing sessions hold tokens without the scope; breaks the README's "no GitHub credential kept"; grants read of private membership and team lists, far more than a claim needs |
| **C. Public membership, server's token** | `GET /orgs/{org}/public_members/{username}` | `204` or `404` | nothing new | says nothing of role, and only for people who made their membership public; the private `members/{username}` form answers `302` to a requester who isn't a member, so the server's token can't see it. **Cannot show a person is an owner: rejected** |

**Rate limits and cost.** A1 costs three requests at a claim (installation, token, membership) and the same at a re-check. An installation token is per installation and lasts an hour, so it is minted per operation and never stored (nothing to leak, no cache to expire). GitHub documents primary limits per installation and a secondary limit for bursts; a `403` or `429` there is `502 github`, as for every other GitHub failure.

## 5. Design

### D1. Proof of control: A1, the App with a key held by the server (Q1)

Options and trade-offs are in Section 4. **A1**, with A2 as the recorded fallback if S0 shows the App's calls don't behave as Section 4 says. *Confirmed by S0: they behave as Section 4 says, so A1 stands (S0 findings, C1 to C9).*
- **RS256 is available.** The coordinator reports `bynk.crypto` at v0.940.0 has `Signature.RsaPkcs1Sha256` (RSASSA-PKCS1-v1_5 with SHA-256); I did not read `bynk-lang/bynk` myself. The registry already imports a base64 PKCS#8 key this way for its delegate key (`signing.bynk`: `Bytes.fromBase64`, then `Crypto.importSigningKey(<algorithm>, der)`, whose Ed25519 form needs a `pkcs8v1` adapter), so **S2 confirms by building** that an RSA PKCS#8 key imports the same way. GitHub hands out an App key as a **PKCS#1 PEM**, so the operator step is `openssl pkcs8 -topk8 -nocrypt -in app.pem -outform DER | base64 -w0` (corrected 14 December 2026: S2 found the PEM form is rejected; DER is needed), stored base64 as `REGISTRY_SIGNING_KEY` is; `GITHUB_APP_PRIVATE_KEY` holds that, not the PEM.

- **Why A1.** The person does one thing outside the registry (an owner installs the App on their organisation) and then claims as today; the registry needs no token from the person; and the same mechanism does the re-checks that D4, D5 and D9 need (A2 can't, B needs a kept token). The App is the explicit, revocable act of the organisation's owner: "the owner has allowed this registry to read who the owners are".
- **What it holds.** Two new secrets, `GITHUB_APP_ID` and `GITHUB_APP_PRIVATE_KEY`, and a build variable `GITHUB_APP_SLUG` for the install link. They come from the deploy's GitHub environments, not git (E3), one App per environment (staging and production), generated and entered by the maintainer (Section 11); `go-live.sh` and the README Secrets table gain rows. The private key reads only in the signing step and is never logged or echoed, as `GITHUB_CLIENT_SECRET` is in the web design. **Unset: claims of GitHub organisations answer `503 {"error": "github_app_unavailable"}`**; personal claims (D3) still work. *(As built: see 'As built', S2 (3).)*
- **The App asks for the least.** Organisation permission *Members: read*, no repository permission (so installation asks the owner no repository question), no webhooks in the first slices (D9), no user authorisation requested at install.
- **README must change** "no GitHub credential kept": it stays true of people's tokens, and the registry now holds one of its own, an App key. Both sentences are rewritten (Section 10).

### D2. Who may claim an organisation: its owners (Q2)

Only a person whose membership is `role: admin` and `state: active`. **Leaning owners.** A member-level claim would let any contributor of a large organisation take its registry name; claiming is a one-time act and owners are few; `billing_manager` and `pending` are refused. Option: any active member, which is less friction and far less safe; and since the organisation's members aren't all listed to the registry (D5), nothing afterwards would narrow who holds the name.

The check is on the **signed-in person's id**, and uses their current login, fetched by id (`GET /user/{account_id}`, D4), never the login stored in the session, which may have been renamed.

### D3. Personal namespaces: a person's own login (Q12)

A person may claim the name of their own GitHub login. The sign-in already proved that they are that GitHub user, so no App or extra call is needed beyond one: **the login is fetched by id at claim time** (`GET /user/{id}`), because the session's stored login can be stale. If person A renamed from `foo` to `bar` and someone else then took `foo`, A's old session still says `foo`; claiming from it would hand A the other person's name. Option: no personal namespaces (people must own a GitHub organisation), which is simple and wrong for individuals. **Leaning yes.**

### D4. Binding by GitHub's numeric id; names, renames, deletion (Q5, Q13)

**Name mapping.** The registry name is exactly the **lower-cased GitHub login at claim time**. GitHub logins are case-insensitively unique, so the lower-casing is one to one. The registry's rule is `[a-z][a-z0-9-]*`, at most 64; a login is at most 39. A login that **starts with a digit** can't be mapped (`isOrg` forbids it) and is refused with a clear message (operators can claim such a name; Q5). A login is never put into a URL unchecked (`isGitHubLogin` already guards that). The claim route's `:org` must equal the mapping of the proven account: a person may not claim `acme-sdk` because they own `acme` (suffixed names are a possible later extension; Q5).

**Binding.** `Organisation` gains one stored field:

```
Binding = { kind: GitHubKind, id: Int, login: String, installationId: Option[Int],
            verifiedAt: Int, app: AppState, account: AccountState, appMissingSince: Option[Int] }
GitHubKind   = User | Org
AppState     = Installed | Missing        -- organisation level: the App was removed or suspended
AccountState = Present | Gone             -- organisation level: the GitHub account no longer exists
store binding: Cell[Option[Binding]] = None
store ownerLapsed: Cell[Bool] = false     -- personal: the registry's owner is no longer a GitHub owner
```

The three conditions are kept apart because they have different consequences (D9): `app = Missing` freezes management for everyone; `account = Gone` ends all checking; `ownerLapsed` ends the owner's tokens and makes the name adoptable.

**Every check starts from the binding's id, never its name.** The current login is fetched by id (`GET /user/{id}`, which GitHub answers for organisations too; confirmed by S0, C8), the installation by its id (`GET /app/installations/{installationId}`, App JWT) and membership by organisation id (`GET /organizations/{org_id}/memberships/{username}`, the form crates.io uses; confirmed by S0, C3, C5b and C6), and **a check is refused unless every answer's id equals the binding's**: the installation's `account.id`, the membership's `organization.id`, and its `user.id` equal to the person's id. Without this, once `acme` is renamed and someone registers a new GitHub `acme` and installs the App, a name-addressed call would answer for *their* organisation, and `verify` could let them adopt registry `acme`. A reinstall gives a new installation id: `verify` finds it through `GET /orgs/{current login}/installation`, requires its `account.id` to equal the binding's, and only then stores it.

`login` is for display only; `verifiedAt` is epoch milliseconds, as `expiresAt` is. A new agent **`GitHubBindings`**, keyed by GitHub account id, holds the registry name bound to it (`Cell[Option[String]]`), so one GitHub account holds at most one registry name and a lookup by id finds it. Unlike `Memberships`, this agent **enforces a rule** (one name per account), so "an extra entry is harmless" does not hold for it: a stale entry would block that account's later claim. The order is: refuse if the name is held by others; read `GitHubBindings(id)`: if it names a *different* organisation that is itself bound to this id, refuse (`409 already_bound`), and if that organisation isn't bound to this id the entry is stale and is replaced; `reserve(name)` (idempotent for the same name); then `Organisation(name).claim(...)`. **A reservation is never released blindly.** If the claim answers `Taken`, the handler asks `Organisation(name)` whom it is bound to and releases only if that is *not* this id: two owners of one GitHub organisation claiming at once both reserve the same name, one wins, and the loser must not delete the winner's entry. Repeating an interrupted claim finishes it.

**The cases:**

| Event on GitHub | What the registry does |
|---|---|
| **Renamed** (`acme` becomes `acme-labs`) | Nothing breaks: the registry name stays `acme`, because it is the package namespace in every lock. The binding is by id and every re-check goes by id (above), so the next one refreshes `login` and the view shows "GitHub: acme-labs (was acme)"; it does not become `Missing`. The old login is now free on GitHub; if someone takes it and claims registry `acme` they get `Taken`, because `acme` is bound to a different id |
| **Deleted** | The id never returns. The installation answers `404`, and so does a lookup of the account by id, which is how it is told apart from an uninstalled App (`app = Missing`, the account still answers). The binding becomes `account = Gone`; packages, members and tokens carry on (existing locks must keep resolving), the registry owner keeps managing, and **no new person can adopt** it (`verify` has nothing to check against). Re-registering the old GitHub name gives a new id and so no claim (below). Operators can still rebind (D7). Q13 *(As built: see 'As built', S3 (i).)* |
| **Deleted, then the old name registered by someone else** | The takeover to defend: the newcomer owns GitHub `acme` with a new id; registry `acme` is bound to the old id, so their claim is `Taken`. They never inherit it. The mapping from name to GitHub is checked against the id, never the name |
| **Transferred or the installation removed** | The App can no longer see the organisation: `app = Missing` (D9) |

### D5. Members afterwards: keep the registry's own list (Q4)

Options:

- **(a) Keep the explicit list (today).** The owner adds people by login; they are stored by id; `Memberships` is unchanged. Publishing rights stay a deliberate act of the registry organisation's owner.
- **(b) Follow GitHub live.** Anyone who is a member of the GitHub organisation may mint tokens, checked at mint time with the installation token. No list to keep; but publishing rights follow GitHub's wider notion of membership (a big organisation's every contributor), private members are visible to the App but not to anyone listing members, and every person in every organisation would need a `Memberships` entry (or the read becomes a scan of GitHub), which is #34's problem multiplied.
- **(c) Sync.** Mirror GitHub's member list into `members` on a schedule: the cost of both, at up to thousands of entries per organisation, written by a cron the Worker's subrequest budget can't finish for a large one.

**Leaning (a).** Ownership follows GitHub (D2, D9) and membership stays explicit. It changes the existing model least, keeps `Memberships` bounded by what owners deliberately add, and removes no feature. The cost is that a person removed from the GitHub organisation stays a registry member until its owner removes them; D9's re-check offers an owner a "members who are no longer on GitHub" report later, not a change in rules now. Teams (D6) are the way to follow GitHub where an organisation wants it.

**What this does to #34's cap.** Under (a), the rule makes #34 smaller, not larger: before it, a person could hold any number of names; now they can hold one per GitHub account they own, and `GET /_/account/orgs` reads each of their organisations (`roleOf`). It still has no ceiling, so independently of the choice here: a per-person claim limit (Q9) and, in slice 4, a ceiling on the list (`limit`, default 100, with `truncated: true`) are recommended. (b) and (c) would make the cap necessary rather than prudent. *(As built: see 'As built', S4 (1) to (3).)*

### D6. Teams, later (Q10)

crates.io lets a GitHub team own a crate. Here, a team **grants membership** (the right to mint publish tokens) to an organisation that is already bound; it doesn't create a namespace. Why not a namespace per team: `acme/core` has no legal registry spelling, and mapping it to `acme-core` collides with a real GitHub organisation of that name (D4's one-to-one would break). Shape: the owner names a team by slug; it is stored by the team's numeric id and its organisation's id (as crates.io does); `members` gains a `team` source; minting a token for a team member checks live with the installation token (`GET /orgs/{org}/teams/{slug}/memberships/{username}`, which includes child teams and gives `role: maintainer` to organisation owners). **Fail closed**: an unreachable GitHub refuses the mint. A token already minted stays valid to its expiry unless D9's sweep finds its minter has left the team, when it ends the token as `removeMember` does. Built after the basics (slice 5); the permission may need *Members: read* only, but the team API's reach under an installation token was S0's to settle, and it holds: team membership is readable under *Members: read* (S0, C11 and C12). The role mapping above (owners as `maintainer`) is as GitHub documents it and wasn't separately exercised. *(As built: see 'As built', S5 (1) to (9).)*

### D7. Existing state, operators, reserved names, disputes (Q6, Q7)

- **Existing organisations are grandfathered, unbound** (`binding = None`). They keep working exactly as today, including the maintainer's, and are labelled "unbound" in the view. An owner of an unbound organisation may **bind** it, by the same proof as a claim, if the proven account maps to the same name: `POST /_/account/orgs/<org>/bind`. Binding is one way; it is how a grandfathered name gets the protection of D4. *(As built: see 'As built', S2 (2).)*
- **`bynk-probe`** stays operator-held and unbound: it is reserved (`bynk-` prefix), the maintainer's GitHub organisation is `bynk-lang`, which maps to a different name, and nothing needs to change. A reserved name is never bound by a person's claim; an operator may bind it explicitly (below).
- **Operator claims** (`owner` set) stay, unbound, for reserved names, disputes and names a person can't map (a login starting with a digit). An operator claiming a name for someone **does not prove anything about GitHub**, and the view says so.
- **`block: true`** is under the same rule as a claim: it needs the same proof, so no one can hold a name they couldn't own. An operator's block stays available for reserved and disputed names. This closes the squat that costs nothing.
- **`isReserved` is unchanged.** Impersonation names stay operator-only (Section 2).
- **Disputes.** A GitHub owner finds their name held by an unbound organisation (or one bound to someone else): their claim answers `409 taken`, and the message says how to ask the operators. The operators gain two routes, both `operate` and `AccountLimit`: `POST /_/operator/orgs/<org>/bind` `{"kind", "id"}` (bind an unbound name to a GitHub account the operator has verified) and `POST /_/operator/orgs/<org>/owner` `{"owner"}` (a transfer, which does not exist today). **No automatic transfer**, even of an empty or unbound name: a name with published packages has locks pointing at it, and that call is a person's, not the registry's (Q6). *(As built, for the operator routes: see 'As built', S3 (a), (i) and (k).)*
- **Restore.** `OrgExport` gains `binding` (so a backup carries it); a restore accepts an export without it (a backup from before) as unbound, and restores a binding with `verifiedAt` kept, so it counts as stale at the next sensitive action. **It writes the `GitHubBindings` entry first**, by the claim's rule: if the id already names a different organisation that is bound to it, the restore refuses as `OtherwiseClaimed` and overwrites nothing (a restore never overwrites); the same name is idempotent, so an interrupted restore is finished by repeating it. `check-export.sh` and `check-upgrade.sh` cover it (Section 8).

### D8. Interaction with web sign-in (#35, #52 to #55)

Under A1 **nothing changes in the sign-in**: scopes stay empty, the OAuth app, the consent screen, `GITHUB_CLIENT_SECRET`, the session cookie and the device flow are as Settled. Under B they would all change (a scope on the consent screen, the kept token the web design says is not kept). A1's new things are the claim's extra refusals and the install step, and both are a link: the UI sends the owner to `https://github.com/apps/<slug>/installations/new` (a plain GitHub page, no OAuth `state`, no cookie), then back to the claim button.

Routes this design adds or changes on the person side (`POST /_/account/orgs/<org>`, `POST /_/account/orgs/<org>/bind`, `POST /_/account/orgs/<org>/verify`) are state-changing person routes: **#54's guard script's allow-list gains them**, and they take `Web | Visitor` once #54 lands, and the bearer until then. They need no cookie arm earlier, so this design does not block #52 to #55 and they don't block it. The operator routes take no `Web` arm, as the web design requires. The GitHub App is a second GitHub application beside the OAuth app: the README's "The GitHub OAuth app" section gains "The GitHub App" beside it.

### D9. Failure modes and lifecycle

| Situation | Behaviour |
|---|---|
| **GitHub unreachable, `5xx`, rate limit, a `403` or `429`, an unreadable answer** at claim, bind, verify or any freshness check | **Fail closed**: `502 github`, nothing changes, safe to retry. Only GitHub's `404` for "the installation" means "not installed" (`409 app_not_installed`, naming the install link) and for "the membership" means "not a member" (`403 not_owner`). A `403` for "the App lacks the permission" is `502`, never "not an owner" |
| **App key unset or invalid** | `503 github_app_unavailable` for organisation claims; personal claims and everything not about a claim are unaffected; publishing never calls GitHub |
| **App installation suspended** (`suspended_at` set) | The same as not installed |
| **App uninstalled after a claim** | The check finds `404` on the installation while the account still answers: `app = Missing`, with `appMissingSince`. The organisation keeps working for publishing (existing locks and tokens), but **management is refused** (members, tokens, trusted publishers, block, unblock) until an owner reinstalls the App and runs `verify`. *(As built: see 'As built', S3 (a), (b), (c) and (g).)* While it is missing the sweep **can't read membership**, so an owner who leaves GitHub's owners and uninstalls first would escape the sweep: the rule is that **after a grace period (7 days, Q8) with the App still missing, the tokens the registry's owner minted end**, as for a lapsed owner. Tokens minted by other members stay. A reinstall and `verify` restore the ability to mint, not the ended tokens |
| **The registry's owner is no longer a GitHub owner** | The next check finds a non-admin or no membership: `ownerLapsed` is set. Their management is refused; **the tokens they minted end**, exactly as `removeMember` ends a removed member's. Any current GitHub owner of the bound account may **adopt** the name through **`POST /_/account/orgs/<org>/verify`**, the one adoption route (the claim route on a bound name stays `409 taken`; `AlreadyYours` keeps meaning the same owner id). **Adoption** makes them the registry's owner, clears `ownerLapsed`, and **removes every trusted publisher whose repository isn't under the bound GitHub account** (checked by the repository owner's id, which `repository()` gains), because a lapsed owner could have pointed one at their own repository and it would go on minting; the new owner re-registers what they want. **Members the lapsed owner added stay**, since who added them isn't stored (and shouldn't be, Q8); the `verify` answer lists them for the adopter to review. Until someone adopts, a lapsed owner's members and trusted publishers still work: that residual is stated in D10. *(As built: see 'As built', S3 (d), (h) and (j).)* |
| **When checks happen** | **Lazily**, before any management action, if `verifiedAt` is older than 24 hours (one more subrequest group; a failure is `502`, the action isn't done); and by a **daily sweep** (a cron, in batches like the export pass) that re-verifies each bound organisation, so a lapsed owner's tokens end even when no one touches the organisation. Publishing and reading never wait on GitHub (Q8). *(As built: see 'As built', S3 (e), (f), (k) and the third cron.)* *(For the sweep's team step: see 'As built', S5 (6).)* |
| **Webhooks** | Not in the first slices. They'd make lapses immediate (`installation`, `organization` events) but add a signed public route, replay handling and delivery that GitHub doesn't guarantee, so the sweep stays the authority either way (Q11) |

### D10. Security

| Threat | How it is met |
|---|---|
| **Name squatting** | A claim needs the same name on GitHub, proof of owner (organisation) or login (person), one binding per GitHub id, `block` under the same proof, and a per-person claim limit (Q9). It doesn't stop squatting the GitHub name itself (Section 2) |
| **Brand impersonation** | `isReserved` unchanged, operator-only |
| **Takeover through a renamed organisation** | The binding is by id; the registry name doesn't move; a new owner of the old login gets `Taken` |
| **Takeover through a deleted, re-registered name** | A new GitHub id: `Taken`. The name, not the id, is never what the claim trusts |
| **Stale login claiming someone else's name** | Every claim fetches the current login by id (`GET /user/{id}`) and compares the mapped name to the route, never the session's stored login |
| **A removed owner keeps control** | Lazy freshness before management; a daily sweep that ends the tokens they minted; adoption by a current owner, which also removes trusted publishers outside the organisation. The owner's own tokens end within a day of the sweep finding the lapse (7 days after the App goes missing, Q8); management is refused within 24 hours. **Residual, stated plainly:** until a current owner adopts, members the lapsed owner added (a second account of their own, say) can still mint, and trusted publishers they pointed at their own repository can still exchange. The sweep can't tell them from legitimate ones. Adoption closes both for publishers and shows the member list; Q8(d) asks whether an unadopted lapse should suspend trusted exchange sooner |
| **Time of check against time of use** | The installation's `account` is the *organisation*; the claimant's login comes from `GET /user/{id}` and is sent in a separate request, so a login that changes hands between the two would make the membership answer about someone else. The rule: **the membership's `user.id` must equal the session's id, and its `organization.id` must equal the installation's `account.id`** (and, for a re-check, the binding's id); any mismatch refuses the claim (`409 github_changed`, nothing changed, safe to retry). `GitHubBindings` and `Organisation.claim` serialise concurrent claims |
| **A compromised App key** | Lets an attacker read organisation membership of installed organisations (the only permission), and nothing else: no repository, no write. It does not let them claim: a claim needs a signed-in person who is the owner. Rotation is one secret change; claims fail closed meanwhile. The App's permission is kept to *Members: read* for this reason |
| **A stolen GitHub account** | Outside this design. GitHub is the root of trust, as for sign-in. The registry adds nothing beyond making each owner's later GitHub removal effective |
| **An outsider installs the App on their own organisation to claim a name** | They can only claim the name of an organisation they own |
| **A person who owns many GitHub organisations** | Bounded by the claim limit; a limit of 20 owned names is easily raised by an operator through `operate` (Q9) *(As built: see 'As built', S4 (1) and (2).)* |
| **Probing** | The refusals say what the claimant can fix about *their own* claim ("install the App", "you aren't an owner of acme"), and nothing about another person's organisation's members or installation |

## 6. API and answers

| Request | Change |
|---|---|
| `POST /_/account/orgs/<org>` `{"block"?, "owner"?}` | A person: the claim is bound (D2, D3, D4). Answers as today, plus `403 not_owner` (owner, not a member or not an owner), `409 app_not_installed`, `400 unmappable` (the name can't be a GitHub login's mapping, or a login starting with a digit), `403 reserved` as before, `409 taken`, `429 claim_limit`, `502 github`, `503 github_app_unavailable`. `201` gains `"github": {"kind", "id", "login"}`. An operator with `owner`: as today, unbound. *(As built: see 'As built', S2 (4).)* |
| `POST /_/account/orgs/<org>/bind` | An owner of an unbound organisation binds it (D7); same proof and answers as a claim; `409` if already bound. *(As built: see 'As built', S2 (2).)* |
| `POST /_/account/orgs/<org>/verify` | The registry's owner or any current GitHub owner re-runs the check: refreshes `verifiedAt` and `login`, clears `app = Missing` after a reinstall, or **adopts** a name whose owner has lapsed (D9). Answers `{"state", "adopted", "review": {"members"}}`. *(As built: see 'As built', S3 (g) and (j).)* |
| `GET /_/account/orgs/<org>` | `OrgView` gains `github: Option[{kind, id, login, verifiedAt, state}]`; `null` is unbound |
| `GET /_/account/orgs` | unchanged, then capped in slice 4 (D5) *(As built: see 'As built', S4 (3).)* |
| `POST /_/operator/orgs/<org>/bind`, `POST /_/operator/orgs/<org>/owner` | D7; `operate`, `AccountLimit`. *(As built: see 'As built', S3 (i).)* |

**Limits.** Each claim, `bind` and `verify` spends three to five GitHub requests against the App's per-installation limit and `GITHUB_API_TOKEN`'s hourly quota, and `AccountLimit` is keyed by client IP, so failing claims from many addresses could exhaust GitHub's quota and turn every claim into `502`. So: these three routes take `AccountLimit` **and** a new `GitHubCheckLimit` of 10 an hour **keyed by the signed-in person's id** (the keys the compiler offers are for S1 to confirm; per IP at a lower figure if a person key isn't available), plus a shared budget `GitHubBudget` (a constant key, 600 an hour) that answers `429 busy` before GitHub's own limit does, so a flood can't starve other people's checks; a `403` or `429` from GitHub is never retried inside the request. The lazy re-check runs at most once per 24 hours per organisation and a failed one isn't repeated for 5 minutes (`lastAttemptAt`). The README's Limits table gains a row for each. *(As built: see 'As built', S2 (1), S3 (e) and (k).)*

Every refusal changes nothing (no name, no reservation, no token), asserted as the web design asserts it.

## 7. Stored shape and upgrade

Additive only: `Organisation.binding` (a new `Cell` with a default) and the new `GitHubBindings` agent. The lock treats an added `store` field as additive (as `Organisation` shape 2 is, and the catalogue design relies on); **S1 confirms it by building** and writes a `migrate from` if the compiler says otherwise. `OrgExport` gains `binding`; a restore from an export without it must still succeed. `check-upgrade.sh`: the base tree's organisations (claimed, blocked, with members and tokens) read after the upgrade as unbound and still publish; a new claim then works under the rule; an export from the base tree restores. `bynk.schema.lock` changes in S1.

## 8. Tests

Unit (stubbed GitHub): the name mapping (case, digit-leading, length, hyphens), the claim for each proof outcome, the reservation order and its repeat; the table of refusals each asserting nothing changed. End to end (`check-accounts.sh` against `scripts/fake-github.py`, extended with a stub App: `/orgs/{org}/installation`, the token endpoint, `/orgs/{org}/memberships/{login}`, `/user/{id}`): claim by an owner, a member, a pending member, a billing manager, a non-member and an organisation without the App; a renamed account, re-checked by id; a deleted and re-registered name, including `verify` by an owner of the new `acme`, which must fail; a membership answer whose `user.id` isn't the session's, and one whose `organization.id` isn't the installation's (both refused, nothing changed); an uninstalled App told apart from a deleted account; two owners of one GitHub organisation claiming at once (one binding, the reservation intact, and the loser's `Taken` leaves it); a restore whose id already names another organisation (`OtherwiseClaimed`) and an interrupted restore repeated; adoption removing a trusted publisher outside the organisation and keeping one inside; an owner who uninstalls the App and whose tokens end after the grace; a stale session login; an owner removed after a claim, then `verify`; the App uninstalled; GitHub failing at each call (every one `502`, nothing changed); the App key unset; an operator's unbound claim, bind and transfer; `block` without proof; `isReserved` for a real owner. A bucket check: no route reads or serves a GitHub answer.

## 9. Slices, in merge order, one PR each (nothing is released before S2)

| # | Slice | Acceptance |
|---|---|---|
| **S0** | **Done (14 December 2026): passed, A1 stands; findings in "S0 findings".** **Spike, no merge.** On a throwaway GitHub organisation and App (created by the maintainer): the three calls in Section 4's A1 (and A2 as the fallback) return what this document says; *Members: read* is enough; a no-repository installation is visible; `GET /user/{id}` answers for an organisation; `GET /app/installations/{id}` and `GET /organizations/{org_id}/memberships/{username}` answer as D4 says; the team API under an installation token | The findings are recorded here before S2 is built, using `scripts/spike-github-app.sh` (on the unmerged branch `claude/g1-s0-spike`; the maintainer runs it against the sandbox only); A1 stays unless a check fails, when A2 is the recorded fallback |
| **S1** | **The binding and personal namespaces.** `Binding`, `GitHubBindings`, the mapping function, `GitHub.userById`, the claim's new rule for a person's own login, `block` under it, unbound grandfathering, the view's `github` field, export and restore, schema lock, README | Unit tests of Section 8 that don't need the App; `check-upgrade.sh` as above; organisation claims of someone else's name are refused until S2 (so S1 isn't released alone) |
| **S2** | **Done (14 December 2026), #81.** **Organisation claims through the App.** The App secrets and `go-live.sh` and README Secrets rows; JWT, installation token and membership check in `github.bynk`; the claim and `bind`, the id-matching rule and `GitHubCheckLimit`; the fake App in `fake-github.py`; the refusals of D9 for claim time | Every row of Section 8's end-to-end claim list; nothing GitHub-shaped logged; the key never in an answer |
| **S3** | **Done (14 December 2026), #82.** **Lifecycle.** `verify`, lazy freshness, adoption through `verify`, `app = Missing`, `ownerLapsed` and `account = Gone`, the daily sweep and its token ending, rename refresh, the operator `bind` and `owner` routes | The owner-removed, App-uninstalled, rename and delete-and-re-register cases of Section 8; publishing keeps working through each lapse; the sweep is idempotent and bounded per tick |
| **S4** | **Done (14 December 2026), #86.** **Bounds.** The per-person claim limit, the cap on `GET /_/account/orgs` (#34), the web allow-list entries (#54), README | A person at the limit is `429 claim_limit`; the list is capped and flagged; the guard script names the routes |
| **S5** | **Done (14 December 2026), #88.** **Teams** (D6) | A team's member mints; a person who left the team can't; unreachable GitHub refuses the mint; tokens of a departed member end at the next sweep |

## 10. README changes the code will need

"Accounts" (the claim's rule, the new refusals, the routes, "no GitHub credential kept" narrowed to people's tokens); "Names" (bound names, the mapping, `isReserved` unchanged, disputes); "The GitHub OAuth app" (gains "The GitHub App", with its permission and install link); the Secrets table (`GITHUB_APP_ID`, `GITHUB_APP_PRIVATE_KEY`, `GITHUB_APP_SLUG`); "When GitHub fails" (the claim joins the list); "Export and restore"; the layout table; the check scripts.

## 11. What I could not do from here

I can't create a GitHub App or an OAuth app, and I won't touch the live accounts or credentials (my brief forbids both), so S0 is the maintainer's. The maintainer creates the sandbox. Every statement about GitHub's behaviour in Section 4 is from its published API description and docs, not from a live call; the cells marked **S0** are the ones I'm least sure of. Maven Central's page was unreachable (Section 3).

---

## S0 findings (14 December 2026)

The maintainer ran `scripts/spike-github-app.sh` (branch `claude/g1-s0-spike`, not for merging) against a throwaway organisation and App, to be torn down after the run. The sandbox's names and ids are left out. Result: **10 PASS, 0 FAIL; A1 stands.** Every claim Section 4 marked S0 holds, so A2 stays a recorded fallback only.

| Check | Result | What it settles |
|---|---|---|
| C1 | The App holds *Members: read* | Section 4, A1 "Needs": *Members: read* is the permission asked, and GitHub accepted the App's JWT. D1: the App asks for the least |
| C1b | No repository permission requested | D1: installation asks the owner no repository question |
| C2 | `GET /orgs/{org}/installation` answers with the account id, installation id and `target_type: Organization` | Section 4, A1: the first call; D4's reinstall lookup through the current login |
| C3 | `GET /app/installations/{id}` answers, its `account.id` equal to the installation's | D4: the installation is checked by its id, and the id matches |
| C3b | An installation id that isn't ours is `404` | D4: a foreign id is refused or absent, never answered as ours |
| C4 | Installation token minted, permissions `members: read` | Section 4, A1: the second call; the token carries only the permission asked |
| C5, C5b | Membership answers with `role` and `state`, and carries `organization.id` equal to the installation's `account.id` and a `user.id` | D4: the membership's ids can be matched to the binding's |
| C6 | `GET /organizations/{org_id}/memberships/{username}` gives the same answer | D4: membership by organisation id works |
| C7 | `GET /user/{id}` answers for the person | D4: the current login of a person is fetched by id |
| C8 | `GET /user/{id}` answers for the organisation (`type: Organization`) | D4: the current login of an organisation is fetched by id |
| C9 | A non-member is `404` | Section 4, A1: no membership is `404`, as the table says |
| C10 | An installation with no repositories selected is found and works (zero repositories visible) | Section 4, A1: a no-repository installation is visible through the App's own calls |
| C10b | **Not run.** It needs a user token, which the script never handles | Only A2's case (an owner seeing a no-repository installation through `GET /user/installations`). Not needed while A1 stands |
| C11 | Listing teams under the installation token answers `200` | D6: *Members: read* is enough for the team API, with no extra permission |
| C12 | Team membership answers `200`, for a member who created the team and shows as an active `maintainer` | D6: team membership is readable under the installation token. A team's creator is a maintainer, so this does not show that organisation owners appear as `maintainer`; that stays as GitHub's docs say |
| C13 | The installation's core limit is 5000 an hour | Section 4, rate limits: a per-installation limit, ample for three requests per claim or re-check |

Not settled by S0: that the Worker can sign RS256 itself. The spike script is not the Worker, so D1's `bynk.crypto` `RsaPkcs1Sha256` and the PKCS#8 import stay for S2 to confirm by building.

## As built (14 December 2026)

Slices S2 (PR #81), S3 (PR #82), S4 (PR #86) and S5 (PR #88) are merged. Each made build decisions this document does not record. They are set down here beside the decided text, which stands unchanged: where a passage above is refined or departed from, it carries a pointer to the entry below. Each entry says what was decided, why, and where it lives in the code. (The DER key conversion in D1 was corrected through #84 and is not repeated here beyond that line.)

### S2 (#81): organisation claims through the App

1. **The GitHub check limits are exact hourly counters, not `RateLimit`.** `GitHubCheckLimit` (10 an hour per person) and `GitHubBudget` (600 an hour, shared) are counted by the `GitHubChecks` agent (keyed by a person's GitHub id, or `0` for the shared budget), behind the `CheckLimit` capability (`allow` for a person's check, which spends the person's count and then the shared one; `allowShared` for the shared budget alone). *Why:* Cloudflare's rate limiting windows are 10 or 60 seconds only, so "10 an hour" can't be expressed, and each new `RateLimit` would need a namespace in `bynk.deploy.lock`, which CI can't allocate. The schema lock gains one agent, additive. A fault in the counter is a `5xx`, never an allow. Refines Section 6, "Limits". Code: `store/limits.bynk`.
2. **`bind` is built for both kinds**, a person's own login or an organisation through the App, as D7 says. It takes the cookie: it is in the cookie guard's list and in `check-web-signin.sh`'s Origin matrix (D8). Code: `store/accounts.bynk`.
3. **`GITHUB_APP_SLUG` is a `bynk.toml` `env()` constant** (`GitHubAppSlug`), defaulting to the empty string, with a commented placeholder per environment. When it is unset, the `409 app_not_installed` refusal carries no install link and says to find the App by name. Refines D1, "What it holds". Code: `store/problems.bynk`, `bynk.toml`.
4. **S1's interim `claims_closed` gate is gone.** A person naming `owner` is `403 forbidden`; an operator's `owner` claim is unchanged (unbound). Refines Section 6, the claim row.

### S3 (#82): the lifecycle of a binding

- **(a) Operators bypass the freeze.** An operator's management is never refused by `app = Missing` or by `ownerLapsed`, because disputes need them. Refines D9.
- **(b) Revoking stays allowed while the App is missing**, since it only reduces access; a lapsed owner revokes only the tokens they minted. The design lists "tokens" among the refused management; it is read as *minting*. Refines D9, "App uninstalled after a claim".
- **(c) Management is refused to everyone while the App is missing**, as D9 says, including the removal of members and of trusted publishers. Publishing and the trusted exchange are untouched.
- **(d) Adoption checks trusted publishers by `GET /repositories/<id>`**, comparing `owner.id` (`GitHub.repositoryOwner`, new; code in `store/github.bynk` and `store/lifecycle.bynk`), not a stored field, so publishers registered before S3 are covered too. This is how D9's "repository owner's id" is met, and it applies equally to an operator's transfer. Each lookup spends the shared budget; only a `404` counts as "gone"; GitHub failing, or a spent budget, leaves the adoption and the publishers unchanged.
- **(e) `lastAttemptAt` is built as `failedAt`** (a `Cell` on `Organisation`). It is set only when a freshness check fails and a success clears it, so a concurrent pair of management actions doesn't block each other. Refines Section 6, "Limits".
- **(f) The lazy check is skipped for organisation bindings while the App isn't set up** (`BindingOff`: the App's id or key is unset), and management goes on, per D9's "everything not about a claim is unaffected". Personal bindings are still checked. A GitHub failure is `502`. The sweep, with the App unset, changes nothing.
- **(g) `verify` by a non-owner while the App is missing is `403 not_owner`**: membership can't be proved, and D10 says nothing is revealed about another organisation's installation. Only the registry owner's `verify` records `app_missing` or `gone`.
- **(h) The previous owner stays a member** after an adoption or a transfer, as D5 has members as an explicit list, with the tokens they minted ended.
- **(i) Operator `bind`** needs the App installed on the organisation (`409 app_not_installed`), as a person's does. A name whose account is `Gone` can be bound again by an operator, the one binding that moves (D4). A personal name binds, or transfers, only to its own account (`409 personal_name`). Code: `store/operator.bynk`.
- **(j) `GitHubView.state` gains `owner_lapsed`**, beside `current`, `app_missing` and `gone` (`store/organisations.bynk`).
- **(k) The sweep's batch is a constant**, `SweepBatch` (10 organisations a tick; `store/lifecycle.bynk`), because the sweep spends only the shared `GitHubBudget` (`CheckLimit.allowShared`): no person asked, so the per-person limit doesn't apply. The operator's lazy check also spends the shared budget (the follow-up in #82), for the same reason.

**The sweep is a third cron.** `sweepTick` (`service sweepTick from cron`, schedule `47 * * * *`), with its cursor in a new `BindingSweep` agent: a pass starts a day after the last began and works through the directory in `SweepBatch` batches. The Worker's triggers are generated from the service declaration, so neither `bynk.toml` nor `bynk.deploy.lock` changes and no Cloudflare resource is allocated. Refines D9, "When checks happen".

### S4 (#86): the claim limit and the cap on the list

1. **The limit is counted, not stored, and it leaves out the name being claimed.** The number of names a person owns is derived from their `Memberships` index plus the owner role: `ClaimBudget` (`reached`, `owned`; provided by `OwnedNames`) asks each organisation in the index (`roleOf`) whether the person is its owner. Membership of other people's names doesn't count; a lapsed owner and a blocked name do. The name being claimed is left out of the count, so repeating a claim of a name one already owns is never refused. *Why:* no counter exists to drift, and the only new state is the limit itself. A claim past the limit is `429 {"error": "claim_limit"}`, refused before GitHub is asked (and so before `GitHubCheckLimit` is spent), changing nothing. Refines D10 ("A person who owns many GitHub organisations") and Q9, in the Section 1 paragraph on #34's cap. Code: `ClaimBudget`, `ClaimLimit` (20) in `store/organisations.bynk`; `claimLimitReached` in `store/problems.bynk`.
2. **The limit is an operator's to raise: the `ClaimLimits` agent and its route.** `ClaimLimits` (keyed by a person's GitHub id) holds an operator-set limit; none stored means `ClaimLimit` (20). Only `PUT /_/operator/accounts/:login/claim-limit` `{"limit": 1..500}` writes it: `operate`, bearer only, under the `/_/operator` prefix the cookie guard forbids, so it is absent from the guard's list (with a proof case in `scripts/test-check-cookie-routes.sh`). The ceiling is `ClaimLimitCeiling` (500; Decided (15 Dec 2026), lowered from 1000), and a stored limit above it reads as the ceiling, so a typing mistake can't lift a limit out of reach; the lookup of the login spends the shared `GitHubBudget`; lowering a limit never takes a name away. The schema lock gains one agent, additive, with no `migrate from`. Refines D10 and Q9. Code: `ClaimLimits` in `store/organisations.bynk`; the route in `store/operator.bynk`.
3. **The cap on `GET /_/account/orgs` changes its shape.** It answers `{"orgs": [{"name", "role", "blocked"}], "truncated": bool}` instead of a bare array: **an API change, decided by the maintainer (14 December 2026).** It lists the first `OrgListCap` (100) organisations by name, so the same request gives the same list; exactly 100 is `truncated: false`, 101 is `true`. `GET /_/account/me` and the other account routes are unchanged. Refines Section 6, the `GET /_/account/orgs` row. Code: `OrgListCap` and `OrgList` in `store/organisations.bynk`; the route in `store/accounts.bynk`.
4. **Other routes that make a person an owner are held to the limit too.** Adoption through `verify` is checked after the GitHub check that found the lapse and before anything changes (`429 claim_limit`, leaving no reservation, no index entry and the owner unchanged; the check has been spent, as for any refusal after it). An operator's `owner` transfer is checked against the new owner, leaving the name itself out of the count, and so is an operator's unbound claim with `owner`; the operator raises the limit first. Refines D7 and D9 ("The registry's owner is no longer a GitHub owner"). Code: `store/lifecycle.bynk` (`verify`), `store/operator.bynk`, `store/accounts.bynk` (the claim).
5. **The web allow-list entries (#54) needed nothing new.** The person routes `claim`, `bind` and `verify` were on the guard's list from S2 and S3; the new operator route is bearer only (2).

**Residuals.** The count and the claim are not one atomic step, so concurrent claims by one person can overshoot by the number in flight; each person is held to 10 GitHub checks an hour, so the overshoot is small, and the limit is a cost bound, not a security boundary. The work is unbounded per person: `ClaimBudget` and `GET /_/account/orgs` call `roleOf` for **every** name in a person's `Memberships` index, and only then count or cap, so the cap bounds the answer, not the work. Owners add members without the member's consent, so enough accounts adding one person to many organisations could push their reads past the Worker's subrequest limit; the result fails closed (a `5xx`, never a wrong count), but it would deny that person claims and the list. Tracked in #87.

### S5 (#88): teams as a source of members

1. **A team is stored by id, at most three to an organisation.** The owner of a **bound** organisation names a team by slug (`PUT /_/account/orgs/<org>/teams/<slug>`); it is kept in `Organisation.teams` (a map by the team's id) as a `TeamSource`: the team's numeric id, its organisation's id, and a slug that is only a hint for the URL. Naming a team again keeps it and records the slug. `TeamLimit` is 3, not more, because a mint asks GitHub about each team and so does the sweep. `DELETE /_/account/orgs/<org>/teams/<id>` removes one, and the tokens minted through it end, as `removeMember` ends a removed member's. Operators name and remove teams as they manage anything else, spending the shared budget, not a person's. Refines D6. Code: `TeamSource`, `TeamLimit`, `addTeam` and `removeTeam` in `store/organisations.bynk`; the routes in `store/accounts.bynk`.
2. **A token records the team it was minted through: `TokenInfo.team`.** `team: Option[Int] = None`, so that the sweep and team removal know which tokens to end without a second map. Only `mintViaTeam` sets it (`Accounts.mint` passes `None`), so an operator can never mint through a team; `Organisation.issue` accepts `info.team` only while that team is still one of the organisation's sources, so a team removed between GitHub's answer and the listing of the token refuses the mint. The schema lock classes the change as additive (`Organisation` shape 6, with `TokenInfoV2` declared for the earlier tokens); no `migrate from`. Refines D6. Code: `store/organisations.bynk`, `store/account_tokens.bynk`.
3. **Team members get no `Memberships` entry.** A person in a team who is no member has no index entry, so they are not in `GET /_/account/orgs` and can't read the organisation's detail; the owner's view lists `teams`. A team member can revoke the tokens they minted (`mayRevoke` allows the minter), even after leaving the team, since revoking only reduces access (S3 (b)). Refines D5 and D6. Code: `mayRevoke` in `store/organisations.bynk`.
4. **The mint check, live and failing closed.** A direct member mints without asking GitHub. Anyone else, in an organisation with team sources, is checked with the installation token, each step spending the person's `GitHubCheckLimit` and then the shared budget: (i) the organisation's login by id; (ii) each team, whose id and organisation id must equal the stored ones; (iii) the person's login by id, then their membership of the **organisation** (`orgSeen`), whose answer carries both ids, which must be the ones asked about (a disagreement is `409 github_changed`); (iv) `GET /orgs/{login}/teams/{slug}/memberships/{login}` (`teamSeen`): an active `member` or `maintainer` passes (owners show as `maintainer`; child teams count, as GitHub counts them). *Why this order:* the team-membership answer carries `role` and `state` only, no ids, so the design's "answer's ids checked, as S2 does" is met through the organisation membership asked just before. **Fail closed:** only GitHub's `404` is "not in the team" (the same `404 not_found` a stranger gets); anything else (unreachable, `5xx`, `403`, `429`, an unreadable answer, answers that disagree, the installation gone, the App unset) refuses the mint and changes nothing: `502 github`, `409 github_changed`, `409 app_not_installed`, `503 github_app_unavailable`. Refines D6. Code: `mintViaTeam`, `orgSeen`, `teamSeen`, `inAnyTeam` in `store/teams.bynk`; `Accounts.mintViaTeam` in `store/account_tokens.bynk`.
5. **A renamed team is followed by its id, through budgeted paging.** The stored slug is a hint: if asking under it is a `404` or is another team's, the registry finds the team by id among the organisation's teams, at most `TeamPages` (3) pages of a hundred, asks under its current slug and records it (`teamRenamed`). Each page spends the shared budget. A team on no page is gone and grants nothing; running out of pages before the end of the list, or of budget, is `502` (never a guess). Refines D6, as D4 does for accounts. Code: `findAmong`, `TeamPages` in `store/teams.bynk`.
6. **The sweep's team step.** After an organisation's binding check finds it current (`BindingCurrent`), the sweep asks about the people who minted through a team (D6, D9): at most `TeamMinterBatch` (5) people per organisation per tick, in id order, with a cursor per organisation (`teamCursor`, moved by `teamProgress`). The pass does not move past the organisation until they are all asked (`StepMoreTeams`). It spends only the shared `GitHubBudget` (`allowShared`): one unit to open GitHub and one per person asked. **Only a spent budget holds the cursor**: GitHub failing (`AskDown`) is no finding, changes nothing, and moves the cursor past the batch, so an organisation GitHub always fails at is passed over, not asked about for ever. Only GitHub's `404`, a deleted team or a deleted account (`NotInTeam`) ends tokens, and only that minter's tokens minted through that team, as `removeMember` ends them; answers that disagree change nothing. Refines D9, "When checks happen". Code: `Teams.sweep`, `TeamMinterBatch` in `store/teams.bynk`; `teamsAfter` in `store/lifecycle.bynk`.
7. **No new limit and no new resource.** The mint spends the existing `GitHubCheckLimit` and `GitHubBudget` (S2 (1)); there is no new `RateLimit`, no new Cloudflare resource, and `bynk.deploy.lock` is untouched.
8. **The new routes are on the cookie list.** `PUT /_/account/orgs/:org/teams/:slug` and `DELETE /_/account/orgs/:org/teams/:id` are person routes, so they are in the guard's list and in `check-web-signin.sh`'s Origin matrix, as D8 requires. Code: `scripts/check-cookie-routes.sh`.
9. **Export and restore carry the teams.** `OrgExport` gains `teams` (default `[]`), so backups carry them and an export from before teams still decodes. Refines Section 7. Code: `OrgExport` in `store/organisations.bynk`.

**Residuals.** (a) `teamSeen` asks by login after `orgSeen` has pinned that login to the person's id, so if the login changed hands between the two requests the answer could be about someone else; the window is tiny, D10 already names the same one for claims, and the next sweep corrects it (a token kept, or ended, one pass early). (b) In `Teams.sweep`, `AskOff` and `AskNoApp` return `TeamStepFailed` without calling `teamProgress`, so the cursor doesn't move there, unlike `AskDown`. They are unreachable in practice, because the team step only runs after a `BindingCurrent` check, but if the App were removed between the two the same batch would be asked again on the next tick, so "only a spent budget holds the cursor" doesn't yet hold unconditionally. Moving the cursor there too is a follow-up in lane B1.

---

## OPEN QUESTIONS

Each has options and a recommendation.

**Q1. How is control proved?** (D1, Section 4)
(a) **A GitHub App, the registry holds its private key, an owner installs it** (A1). (b) The App with a user token once at each claim (A2): no key, no re-check. (c) `read:org` at sign-in (B): a scope, and a kept token to re-check. (d) Public membership (C): can't show an owner. **Recommend (a)**; the key's RS256 support is S0, and the fallback is (b) with D9's lapse handling reduced to the claimant's own `verify`. Not (c): it alters every person's sign-in and breaks "no credential kept".

**Q2. Who may claim an organisation?** (D2)
(a) Active owners (`admin`) only. (b) Any active member. **Recommend (a).**

**Q3. One registry owner, or all of GitHub's owners?** (D4, D9)
(a) The registry keeps one owner; any current GitHub owner may adopt the name when the owner has lapsed, and the operators may transfer it (D7). (b) The owner set is GitHub's owners, live. **Recommend (a)**: it keeps `Organisation.owner` and every `ownerCheck`; (b) turns every management call into a GitHub call and breaks on an outage.

**Q4. Members after the claim?** (D5)
(a) Keep the explicit list. (b) Follow GitHub's membership live. (c) Sync it. **Recommend (a)**, with teams (Q10) as the opt-in way to follow GitHub.

**Q5. Names.** (D4)
(a) Exactly the lower-cased login; a digit-leading login is unclaimable except by an operator. (b) Also `<login>-<suffix>` names under an owned login (Maven-like). **Recommend (a)** for v1; (b) later if asked, since it needs a many-to-one binding and its own squat analysis.

**Q6. Unbound existing names and disputes.** (D7)
(a) Grandfather them; an owner may bind; operators bind and transfer; no automatic transfer. (b) Auto-transfer a name to its GitHub owner when it is unbound and has no packages. (c) Give unbound names a deadline to bind. **Recommend (a)**: production has two, the maintainer's and the probe's; (b) and (c) buy nothing at this size and risk taking a name someone depends on.

**Q7. `block`.** (D7)
(a) Needs the same proof as a claim; operators block reserved and disputed names. (b) Keep it open to any person. **Recommend (a)**; (b) keeps the squat this design exists to stop.

**Q8. How fresh must ownership be, and what does a lapse do?** (D9)
(a) Lazy re-check older than 24 hours before management, plus a daily sweep that ends a lapsed owner's tokens; publishing never waits on GitHub. (b) Check at claim and never again. (c) Check on every management call and every mint. (d) As (a), and suspend trusted exchange and member minting when a lapse goes unadopted for N days. **Recommend (a)** with a 7-day grace for an uninstalled App before the owner's tokens end; the 24 hours, the daily sweep and the 7 days are the numbers to argue about, and (d) is the way to close D10's residual if the maintainer wants it closed. Also asks: should the view record *who registered* each trusted publisher (not stored today, and a person's id is something the catalogue design chose not to keep)? **Recommend no**; list publishers as today.

**Q9. A per-person claim limit, and #34's cap?** (D5, D10)
(a) 20 owned organisations per person, raised by an operator; `GET /_/account/orgs` capped at 100 with `truncated`. (b) A limit, no cap. (c) Neither. **Recommend (a)**, in slice 4.

**Q10. Teams, when and how?** (D6)
(a) As a membership source for an organisation that is already bound, built last. (b) As team-named namespaces. (c) Not at all. **Recommend (a)**.

**Q11. Webhooks?** (D9)
(a) Not now; the sweep is the authority. (b) A signed `installation` and `organization` webhook route in S3 to make lapses immediate. **Recommend (a)**; revisit after the sweep has run in production.

**Q12. Personal namespaces?** (D3)
(a) Yes: a person may claim their own login. (b) Organisations only. **Recommend (a)**.

**Q13. A deleted GitHub organisation.** (D4)
(a) Keep it working and managed by its registry owner, marked `Gone`, adoptable by no one, operators may rebind. (b) Freeze management. (c) Release the name. **Recommend (a)**: locks must keep resolving and a name, once published into, is never freed (as in the catalogue design's takedown rules).

**Q14. Should the App also replace the OAuth app for sign-in?**
(a) No: two apps, each minimal. (b) One GitHub App for both, so one consent and one install. **Recommend (a)**: it keeps the Settled web sign-in untouched, and a sign-in app mustn't depend on an installation.

---

## Decided (13 December 2026)

The maintainer accepted the recommendation of each of Q1 to Q14, and, for Q8, the 7-day grace and declined (d) for now. Each answer, in one line:

1. **A GitHub App, installed by an owner, its key held by the registry (A1);** A2 is the recorded fallback if S0 disagrees with Section 4. *S0 agreed, so A1 stands.*
2. **Active owners only.**
3. **One registry owner; a current GitHub owner adopts a lapsed name through `verify`;** the operators may transfer.
4. **Members stay an explicit list;** teams are the opt-in way to follow GitHub.
5. **Exactly the lower-cased login;** a digit-leading login only by an operator.
6. **Existing names are grandfathered unbound;** an owner may bind; operators bind and transfer; no automatic transfer.
7. **`block` needs the same proof as a claim.**
8. **(a), with the 24-hour re-check, a daily sweep and a 7-day grace for an uninstalled App; (d) not now.** The residual in D10 (members and trusted publishers of an unadopted lapse) stands as stated, and (d) can be revisited.
9. **A per-person claim limit of 20 and a cap of 100 on `GET /_/account/orgs`,** in S4. Decided (15 Dec 2026): the most an operator may set the limit to is 500, not 1000.
10. **Teams as a membership source for a bound organisation,** built last (S5).
11. **No webhooks now;** the sweep is the authority.
12. **Personal namespaces: yes.**
13. **A deleted GitHub organisation keeps working,** marked `Gone`, adoptable by no one.
14. **Two applications:** the OAuth app for sign-in and the App for claims.

**S0 passed (14 December 2026), so A1 stands and S2 is unblocked.** It stood before S2 was built to confirm that *Members: read* is enough, that a no-repository installation is visible, that `GET /user/{id}` answers for organisations, and what the team API does under an installation token. A2 was the fallback had any failed; see "S0 findings".
