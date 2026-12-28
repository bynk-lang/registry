# The first-party Bynk registry

The hosted instance of the [registry protocol](https://bynk-lang.org/docs/registry-protocol/):
the registry every organisation not routed elsewhere resolves on. It is
written in Bynk and built with a pinned `bynk` release (see "Building"). The
design is the first-party registry track,
[`design/tracks/first-party-registry.md`](https://github.com/bynk-lang/bynk/blob/main/design/tracks/first-party-registry.md)
(spine [bynk-lang/bynk#2308](https://github.com/bynk-lang/bynk/issues/2308)).

It was built inside [`bynk-lang/bynk`](https://github.com/bynk-lang/bynk), at
`services/registry/`, and moved here before going live (R7,
[bynk-lang/bynk#2415](https://github.com/bynk-lang/bynk/issues/2415)) with its
history. Issue and PR numbers in that history, and in the comments here, are
`bynk-lang/bynk`'s unless they say otherwise.

**Its rules** (the track's extraction rules, E1–E5, now this repository's):

- **E1.** A self-contained Bynk project. It reaches only `bynk-std`, its own
  files and git dependencies pinned by its lock, never a path outside this
  repository.
- **E2.** No Rust inside the service. The shared admission rules cross an
  adapter boundary as a wasm module from the pinned release.
- **E3.** No account-specific configuration in git. Account ids, secrets and
  the signing key come from the deploy's GitHub environments.
- **E4.** CI checks every PR; deploys come only from the manual workflow.
- **E5, kept forever.** No registry dependencies, so a broken registry, or a
  bad toolchain release, can never stop the fix from being redeployed. CI
  checks it (`scripts/check-no-registry-deps.py`).

## Building

`bynk-toolchain` names the one `bynk` release this service builds, tests and
deploys with. Install it, and its admission module, with:

```bash
scripts/install-release.sh "$(scripts/toolchain.sh)" ~/.local/bin   # needs gh, signed in
```

Each asset is checked against that release's `SHA256SUMS`. `bynk-std` ships
inside the toolchain, so the pin fixes it too. **Bumping the toolchain** is a
PR that changes that one line; its CI is the proof. A capability the service
needs lands in `bynk-lang/bynk` first, ships in a release, and the service then
bumps its pin.

`bynk-lang/bynk` runs this repository's checks daily against its own `main`
(its `registry-canary` workflow), so a compiler change that would break the
service is seen there before it is released. The
[org canary](https://github.com/bynk-lang/.github/blob/main/canary/README.md)
then runs them on each `bynk` release (`.github/workflows/bynk-canary.yml`), and
when a final release passes it opens the pull request that bumps
`bynk-toolchain`. Merging that deploys nothing.

## Layout

| Path | What |
|---|---|
| `src/registry/store/files.bynk` | `context registry.store`: owns the registry's bucket (`capability Store = R2`) and its edge cache (`capability Edge = EdgeCache`), and serves the protocol's read paths |
| `src/registry/store/publish.bynk` | The publish API: the `api` service |
| `src/registry/store/package_index.bynk` | A package's index: the per-package `PackageIndex` agent, its index lines, and the index file it keeps in the bucket |
| `src/registry/store/publish_tokens.bynk` | The token check a publish makes: operator tokens (`REGISTRY_TOKENS`) and organisations' publish tokens |
| `src/registry/store/signing.bynk` | Delegate signing: the online key, checked against `config.json` before every signature |
| `src/registry/store/publication.bynk` | The publication rule: every registry dependency of an upload resolves here |
| `src/registry/about.bynk` | `commons registry.about`: what is kept of a manifest's description, licence and repository, and their limits (#32) |
| `src/registry/ranges.bynk` | `commons registry.ranges`: whether a dependency's range admits a version, as Cargo reads ranges |
| `src/registry/store/trusted.bynk` | Trusted publishing: the `Workload` actor (GitHub Actions OIDC), trusted publishers, and the exchange |
| `src/registry/store/accounts.bynk` | The account API: the `account` service and its requests and answers |
| `src/registry/store/organisations.bynk` | Organisations: `GitHubUser`, `Principal`, the `Organisation` agent that decides claims, members and blocks, its `Binding` to a GitHub account, `GitHubBindings` (one name per account) and the name a login maps to |
| `src/registry/store/account_tokens.bynk` | Account and publish tokens: the `Session` and `PublishToken` agents, and `Accounts`, which signs people in and mints and revokes publish tokens |
| `src/registry/store/web_session.bynk` | The web sign-in's state (#35): the `WebAccount` agent (login, the absolute-cap clock and the renewal throttle), the key checks, and the return-path rules; its two cookie actors, `Web` and `LoginState`, are in `accounts.bynk` with the routes that issue them |
| `src/registry/store/github.bynk` | GitHub: the device flow, the lookups of a user (by login, or by id), and of a repository, `Claimants`, and the GitHub App: the JWT (`AppJwt`, RS256), the installation token and membership check (`GitHubApp`), and `Proofs`, the one proof a claim and a bind share |
| `src/registry/store/teams.bynk` | GitHub teams as a source of members (see "Teams as a source of members"): the installation-token checks of a team and of a person's membership of it, the live check a mint makes, naming and removing a team, and the sweep's step over the tokens people minted through a team |
| `src/registry/store/lifecycle.bynk` | The life of a GitHub binding (see "The life of a binding"): the freshness check before management, `verify` and adoption, the daily sweep (`BindingSweep`, the `sweepTick` cron) and the tokens a lapse ends |
| `src/registry/store/problems.bynk` | The refusals every service shares: the protocol's `{"error", "message"}` body, and the answers for a refused token, a missing session or organisation, a refused change and GitHub failing |
| `src/registry/store/operator.bynk` | The operator routes: the takedown, its `Takedowns` log, and restoring an organisation, the rebuild of the people's index (`/_/operator/memberships/rebuild`), and the catalogue's backfill (`/_/operator/catalogue/backfill`) |
| `src/registry/store/catalogue.bynk` | The package catalogue (#30): a package's row, the document assembled from the rows, the `CatalogueWriter` and `Catalogue` agents, the minute tick and `GET /_/status/catalogue` (see "Catalogue") |
| `src/registry/store/publish_records.bynk` | The publish records (#31): when a version was published, yanked and withdrawn, and by whom at organisation level, kept beside a package's lines, and their projection `_/meta/<org>/<package>` (see "Publish records") |
| `src/registry/admission.bynk` | `adapter registry.admission`: the shared rules (`bynk-registry-core`) as a wasm module |
| `scripts/admission-module.sh` | Install the pinned release's module into `src/registry/` (git-ignored) |
| `bynk-toolchain`, `scripts/toolchain.sh` | The pinned `bynk` release, and the script that reads it |
| `scripts/check-no-registry-deps.py` | E5: no registry dependencies |
| `.github/workflows/ci.yml` | CI: the checks below, on the pinned release; `CI green` is the required check |
| `src/registry/paths.bynk` | `commons registry.paths`: the object keys, and the name rules that guard them |
| `review/` | Dated snapshots written for the maintainer (for example an issue triage). Their line references go stale, and they are not the specification |
| `design/` | Design documents; Settled ones record what was decided and when |
| `tests/` | Unit tests: the key rules, and the read paths against a stubbed bucket; `publisher.bynk` is who published (each of the three kinds from its token, a forged claim ignored, an older grant recording none, no person or digest anywhere, and the refusals); `claims.bynk` is the claims bound to GitHub (the name mapping, a person's claim and each refusal, `block`, a stale login, export and restore of a binding); `records.bynk` is the publish records (the first time kept, the yank and withdrawal times, the organisation-level publisher, the route, a restore's adoption and the approximate backfill) |
| `seed/seed.sh` | Upload a `bynk registry` directory into the bucket, refusing one that holds the service's own objects (see "Seeding") |
| `scripts/check-read-path.sh` | The read path end to end, and its caching headers, as CI runs it |
| `scripts/check-publish.sh` | The publish API end to end, as CI runs it |
| `scripts/check-publication.sh` | The publication rule end to end, as CI runs it |
| `scripts/check-accounts.sh` | Accounts end to end, against `scripts/fake-github.py`, as CI runs it |
| `scripts/check-claims.sh` | Organisation claims through the GitHub App end to end, against `scripts/fake-github.py` acting as a GitHub App that verifies the RS256 JWT: every refusal, ids matching, concurrent claims, `bind`, the lifecycle through the sweep's cron (an owner removed and a current owner adopting, an uninstalled and reinstalled App, a rename, a deleted account re-registered, GitHub failing, at most ten organisations a tick, a pass run twice, the operator's `bind` and `owner`), teams (named and removed, a team member minting live and by ids with no membership, GitHub failing at each call refusing the mint, a renamed team followed by its id, the sweep ending a departed member's tokens and nobody else's), the App's secrets failing closed (unset, empty, blank, unparseable), and that no key, token or JWT is in an answer or a log |
| `scripts/check-web-signin.sh` | The web sign-in end to end under `bynk dev`: the redirect flow and its refusals, the cookie seam with cookies the script signs, the Origin cases (on renew, sign-out and every state-changing person route), renew, sign-out and sign-out-everywhere, a key rotation, and each unusable key or missing client secret, as CI runs it |
| `scripts/check-cookie-routes.sh`, `scripts/test-check-cookie-routes.sh` | The cookie guard (#35): lists, by route, the only routes that may take a web cookie, and fails CI if any other (the publish API, the trusted exchange, the operator routes, an unlisted account route) gains one; the test proves it catches each kind, as CI runs it |
| `scripts/check-trusted.sh` | Trusted publishing end to end, against `scripts/fake-oidc.mjs`, as CI runs it |
| `scripts/check-limits.sh` | The rate limits and the quota end to end, as CI runs it |
| `scripts/check-export.sh` | The export and a restore drill end to end, as CI runs it. It also checks that a pass repairs a lost catalogue row, a lost blocked marker and a stale one, that the backup holds no catalogue object, that the backup holds the publish records, and that a restore plus a backfill gives the same catalogue and the same precise publish time |
| `scripts/check-catalogue.sh` | The catalogue and the publish records end to end: `404` before the backfill, the backfill, the document and its headers, `/_/meta/` and its headers, a yank's, an un-yank's and a takedown's times, the minute tick, a seed refused for holding the service's own objects, and a yank, an un-yank, a block, an unblock and a takedown each in the document on the next read, as CI runs it |
| `scripts/check-withdraw.sh` | A takedown and an organisation restore end to end, as CI runs it |
| `GET /_/account/orgs/<org>` | members | the owner, members, whether it is blocked, its tokens (never the tokens themselves), its trusted publishers, and `github`: what the name is bound to, if anything |
| `scripts/check-deploy-lock.sh`, `scripts/test-check-deploy-lock.sh` | The deploy workflow's first check, and its tests: `bynk.deploy.lock` records the environment's rate limiters, which CI can't allocate |
| `scripts/deploy-guard.sh`, `scripts/test-deploy-guard.sh` | The deploy workflow's ref guard, and its tests |
| `scripts/install-release.sh` | Installs a release's `bynk` and admission module for a deploy, checked against its `SHA256SUMS` |
| `scripts/registry-id.sh`, `scripts/test-registry-id.sh` | The registry id each environment may have (production `bynk`, staging anything else), and its tests |
| `scripts/go-live.sh` | The first, local deploy of an environment, end to end: keys, tokens, deploy, seed, claims, the catalogue and index rebuild, conformance and the GitHub environment (see "Deploying") |
| `scripts/check-github-app.sh` | Asks GitHub whether an App id and private key are a pair, and the App expected; `go-live.sh` runs it before storing them |
| `scripts/wait-live.sh` | Waits until a registry just deployed answers with the new code; the deploy workflow runs it before its checks |
| `runbooks/` | One release's operator steps, where it needs more than "Deploying" says |

**One context owns the bucket.** Under the standard library's resource model a
bucket belongs to the context that declares it, so the read service, the
publish service and the per-package index writers all live in `registry.store`.

**The bucket mirrors a static registry.** Its keys are exactly a
`bynk registry` directory's paths: `config.json`, `<org>/<package>` (index
files) and `_/dl/sha256/<hex>` (archives). A seed is a copy of such a directory,
and an export is the reverse. That directory's `config.json` says
`"dl": "_/dl"` and `"api": "_/api"`.

There is one exception: the bucket also holds the service's own first-party
objects, under `_/catalogue/` (a package's catalogue row, an organisation's
blocked marker, and the marker that the rows are ready) and `_/served/` (the
assembled catalogue document). They are **derived**, rebuildable from the index
files and the organisations, so the export skips them and a seed refuses them
(see "Catalogue"). No route serves a key under them by its name. The third,
`_/meta/`, holds the publish records (see "Publish records"): **data, not a
derivation**, since it projects what `PackageIndex` agents hold, so the export
copies it and a restore keeps it. Only `GET /_/meta/<org>/<package>` serves a
key under it.

**The root belongs to organisations.** Only `GET /config.json` and
`GET /<org>/<package>` sit at the root: they are the protocol. Everything the
service adds lives under `/_/`: the archives (`/_/dl/sha256/<hex>`), the publish
API (`/_/api/…`), the account API (`/_/account/…`), the package catalogue
(`/_/catalogue.json`), and the operator and status routes (`/_/operator/…`,
`/_/status/…`). An organisation name starts with a
letter, so none can be `_`, and no route will ever need a name reserved against
organisations: `account`, `api` and `dl` are ordinary organisations. The old
root-level paths (`/account/…`, `/api/…`, `/dl/…`, `/_operator/…`,
`/_status/…`) are not aliases: each answers what any unknown path does, the
files service's `404`.

## Reading

| Request | Serves | Content type |
|---|---|---|
| `GET /config.json` | `config.json` | `application/json` |
| `GET /<org>/<package>` | the package's index file | `application/x-ndjson` |
| `GET /_/dl/sha256/<hex>` | an archive | `application/vnd.bynk.tree-v1` |
| `GET /_/catalogue.json` | the package catalogue (not the protocol: see "Catalogue") | `application/json` |
| `GET /_/meta/<org>/<package>` | when each version of a package was published, yanked and withdrawn (not the protocol: see "Publish records") | `application/json` |

A missing object, or a name outside the manifest's rules (a malformed
organisation, package or digest), is `404`; a malformed name never reaches the
bucket. Nothing here signs or decides anything: clients verify every line's
signature and every archive's checksum.

**Cached at Cloudflare's edge** (R6.1, [bynk-lang/bynk#2413](https://github.com/bynk-lang/bynk/issues/2413)).
The context declares `capability Edge = EdgeCache`, which turns Workers Cache
on for its Worker (L7, ADR 0613). The edge answers a cached read without running
the Worker:

| Request | `Cache-Control` | Validator |
|---|---|---|
| `GET /config.json`, `GET /<org>/<package>`, `GET /_/catalogue.json`, `GET /_/meta/<org>/<package>` | `public, max-age=60` | a weak `ETag`; a matching `If-None-Match` is `304` |
| `GET /_/dl/sha256/<hex>` | `public, max-age=31536000, immutable` | the strong `ETag` `"<hex>"`, whatever the archive's size |
| any other `GET` (every `404`, a fault, `/_/status/export`, `/_/status/catalogue`, the account API) | `no-store` | — |
| any other method (`PUT`, `POST`, `DELETE`) | none: such an answer is never cached | — |

**Any web page may read these paths** (#29). Every answer, and every preflight,
carries `Access-Control-Allow-Origin: *` and no `Vary: Origin`: the data is
public and uncredentialed, and a grant that is the same for every origin is the
only one the edge cache, which keys by URL alone, can't serve to the wrong site.

- **60 seconds is the bound on a stale read.** `config.json` and the index
  files change in place: a delegation or a revocation, a yank, a withdrawal.
  Anyone reading through the edge sees such a change within a minute.
- **A yank, an un-yank or a takedown purges the package's index file**
  (`/<org>/<package>`) and its publish records (`/_/meta/<org>/<package>`),
  so the change is seen at once. This deliberately
  relaxes #2413's "purge only on takedown": a yank is rare, and the people it
  is for should not install the version for another minute. A publish doesn't
  purge: a stale read only lacks the new line for up to a minute, and purging
  on every publish would run into the purge rate limit. If Cloudflare refuses
  a yank's purge, the yank still stands and the 60-second bound still holds.
  The same one purge also names the catalogue's document when it was rebuilt
  (see "Catalogue"); the records' path is one more name in it, never another
  call. Staging conformance relies on it too: it reads an index, yanks, and reads it
  again within seconds, with its token, which doesn't bypass a `public` copy
  (below).
- **`config.json` is never purged.** Nothing in the service writes it: a
  delegation or revocation reaches it by seeding (`seed/seed.sh`), and is seen
  within 60 seconds.
- **An archive never changes,** so it is kept for good. Only a takedown purges
  it (see "Takedowns").
- **Everyone gets the same answer.** The edge keys a response by its URL alone,
  and a `public` response is shared even when the request carried a token
  (ADR 0613 G). So these routes are `by Visitor`, and answer the same bytes to
  everyone.
- **`bynk dev` has no edge cache.** It sends the same headers, and a purge
  there is a logged no-op that succeeds. Staging is where the cache is checked
  (see "Deploying").

## Catalogue

`GET /_/catalogue.json` lists the registry's packages, for a web UI (#30). It
is a first-party extra, not the protocol: `bynk` doesn't read it, and mirrors
and `bynk registry` directories don't have it. It is `public, max-age=60`, `by
Visitor`, the same bytes for everyone, with CORS `*` like the other public
reads, and `404` until the catalogue has been backfilled (below).

```json
{"version":1,"generated":1796000000000,"count":2,"next":null,
 "packages":[{"name":"acme/money","latest":"1.4.2","versions":7,"yanked":2,"withdrawn":1,"allYanked":false}, …]}
```

- `name` is the organisation and package, taken from the key, never from a
  line. `latest` is the highest version that isn't yanked, as semver orders
  them, a release over any pre-release (`2.0.0-beta.1` is never `latest` while
  a release is live), or `null`. `versions` counts every line; `yanked` every
  yanked version, a withdrawn one included (a withdrawal is yanked too);
  `withdrawn` those taken down; `allYanked` is `yanked == versions`. `generated`
  is epoch milliseconds, as the account API's `expiresAt` is. Entries are
  sorted by `name`, so the same rows give the same bytes. `next` is `null`: the
  document pages only past the ceiling (below).
- **Which packages are listed.** Not those of a blocked organisation (nothing
  in a blocked name resolves here, so it isn't offered as installable), and
  not a package every version of which is withdrawn (a takedown is for malware
  or a legal reason, and the name shouldn't be advertised). A package with every
  version yanked, some not withdrawn, is listed with `latest: null` and
  `allYanked: true`: its yanked versions still resolve for existing locks.
- **Extension.** Only additive, optional fields, which readers ignore if
  unknown. `version` changes only for a removal or a retype of a field.
  `published`, present when the latest version's time or publisher is known,
  repeats that version's record (see "Publish records"): `{"at": 1796000000000}`,
  with `"approximate": true` when the time is a backfill's and `"by": {…}` when
  its publisher is known. A package none of whose latest version's record is
  known has no `published`. `description`, `license` and `repository` are what
  the latest version's manifest says (see "What a package says of itself"), each
  present only when it is kept.

**Where it comes from.** A package's *row* (`_/catalogue/<org>/<package>`: the
same fields plus `"row": 1`, its own counts whatever is listed, so the policy above can change
without rewriting rows) is written by `PackageIndex` as the last effect of each
change to its lines: a publish, a retry (which also repairs a missing row), a
yank, an un-yank and a takedown. The row is written by a small `CatalogueWriter`
agent, called with `.outcome` (bynk ADR 0944), so a bucket write that faults is
a logged warning and **never fails the publish**: the index file is the
authority, and the next change, a retry or the backfill repairs the row. A
`Catalogue("main")` agent assembles the document from the rows: it lists
`_/catalogue/` (keys and etags only), compares a digest of the listing with the
one in the document's metadata, and when they differ reads the rows, applies
the policy and writes the document with a compare-and-swap on the etag it saw, so a
racing assembly can't overwrite a newer one (it retries, three attempts in
all). It writes nothing until `_/catalogue/_ready` exists, so a half-backfilled
catalogue is never served as complete, and nothing from a listing cut off at a
page. A row it can't decode, or one newer than it reads, is skipped with a
warning, never fatal. An unreadable listing leaves the last good document.

**When a change shows.**

| Change | The catalogue shows it |
|---|---|
| a yank, an un-yank | on the next read: the handler assembles the document, then makes its one purge, which names `/_/catalogue.` as well as the index file |
| a takedown | on the next read: the same, after the archive is deleted and the quota refunded (below) |
| a block, an unblock, a claim that blocks, a restore of a blocked organisation | on the next read: the `Organisation` agent writes or removes the blocked marker (`_/catalogue/_blocked/<org>`) inside the call that changes the block, the handler assembles the document and purges `/_/catalogue.`, **only if the block changed**: a repeat of a block purges nothing, so an owner can't run down the edge's purge budget |
| a publish | within about two minutes: a cron every minute (`* * * * *`) assembles the document (one list call when nothing changed), then the 60 seconds the edge may hold it |

`/_/catalogue.` is a prefix purge: it matches `/_/catalogue.json` and
`/_/catalogue.<n>.json`, and, as an organisation name has no `.`, no index
file. It is part of the one purge a yank or a takedown already made, so those
cost no purge more than before; a block, an unblock, a claim that blocks and a
restore make one where they made none (only when the block changed, and only
once the document was rebuilt: a purge before it would refill the edge with the
old one). A purge Cloudflare refuses changes nothing: the document the origin
serves is already right, and the edge's copy ages out within 60 seconds.

**When it can't be rebuilt, the change stands.** The sync is called with
`.outcome`, so a fault, a busy agent, a lost race or a package row that couldn't
be written is a warning in the log, never a failed yank, block or takedown. The
purge then leaves the document's prefix out. The minute tick repairs the
document within about two minutes; a repeat of a takedown finishes it sooner
(below); and the export's hourly pass writes every package's row and every
blocked marker again from their authorities (the index files and the
organisations), so a row or a marker lost to a failed write is put right within
a day's pass, as the backfill would. A pass can't purge: the repair reaches the
edge as the 60-second bound allows.

**Backfilling.** A registry whose packages never passed through a
`PackageIndex` (a seeded one, a restored one, one deployed before the
catalogue) has no rows. An operator token that can `operate` builds them,
a batch at a time (and the call is idempotent: repeat any call, or the whole
run, and nothing already right changes):

```bash
# Start with the position below, then send each answer's `next` until `done` is true.
curl -X POST https://<registry>/_/operator/catalogue/backfill -H "authorization: Bearer $OPERATE" \
  -H 'content-type: application/json' \
  --data '{"phase":"packages","cursor":"","offset":0,"failures":0}'
#   200 — {"refreshed": 200, "markers": 0, "failures": 0, "done": false, "ready": false,
#          "next": {"phase": "packages", "cursor": "…", "offset": 200, "failures": 0}}
```

The `packages` phase pages through the bucket's index keys (200 a call),
refreshing each package's row; the `organisations` phase reconciles each
organisation's blocked marker (`_/catalogue/_blocked/<org>`) from its state
(100 a call). The last call writes `_/catalogue/_ready` and assembles the
document, but **only if no write failed anywhere in the run** (`failures` is
carried in `next`): `ready` is `false` otherwise, and the catalogue stays `404`
until a run finishes clean. A package whose row couldn't be written is named in
the service's log (`catalogue backfill: …`), with the reason: a corrupt index
file fails on every run, so repair or restore that file, then run the whole
backfill again from the start (`failures: 0`). It shares the account and operator limit (60 a
minute per IP).

**Size.** A row is about 120 bytes, and at most about 1 KB more with what the
package says of itself (more if it isn't ASCII). A document page holds at most 1,000
entries, one listing page of the bucket: past it `sync` writes nothing (the
last document stays) rather than assemble from part. `GET /_/status/catalogue`
(`{"rows", "ceiling", "generated", "inSync"}`, counts only, `no-store`, one
list call) shows how near the ceiling the registry is: watch `rows` against `ceiling`, and
plan the paging well before it is hit (the design's alarm is 800 rows). Chunked assembly and the `next` pages will replace the
ceiling.

## Publish records

`GET /_/meta/<org>/<package>` says when each version of a package was published,
yanked and withdrawn, and by whom at organisation level (#31). It is a
first-party extra, like the catalogue: `public, max-age=60`, `by Visitor`, the
same bytes for everyone, CORS `*`, and `404` for a package with no records, a
malformed name or anything else under `_/meta/`.

```json
{"v":1,"versions":{"1.0.0":{"at":1796000000000,"approximate":false,"by":null,"yankedAt":null,"withdrawnAt":null}}}
```

- One entry per version, in publish order, so the same state gives the same
  bytes. Times are epoch milliseconds, as `expiresAt` is.
- **`at`** is when the version was published, by the clock of the service, and
  **a retry keeps the first**: the same tree published again answers the
  existing line and records nothing. **`yankedAt`** is when it was yanked (the
  first time, if it is yanked again), cleared by an un-yank, and **`withdrawnAt`**
  when it was taken down, which is a yank too.
- **`by`** is `{"kind":"member","org":"acme"}`, `{"kind":"trusted","repository":"acme/money"}`
  or `{"kind":"operator"}`, or `null` when it isn't known, so a page chooses the
  words and escapes the repository. **It names an organisation or a repository
  and nothing else: never a token or its digest, and never a person's id or
  login**, stored or served. The export copies these records into a backup that
  is never pruned, so nothing in them could be erased on request (what a package
  says of itself is the exception, below). **Registering a
  trusted publisher publishes its repository's name** (`trusted publisher:
  acme/money`), for every version it publishes, to anyone. The publisher comes
  from the token that published, and nowhere else: a trusted publisher's exchange
  (the verified repository), a member's token (`member of acme`) or an operator
  token (`operator`). A token's note, a header or a field in a request that claims
  a publisher is ignored. A version published with a token minted before the
  publisher was recorded shows `null`: "member of" would be a guess a note can't
  vouch for, so none is made.
- The records are the agent's, kept beside its lines and never in a line, so the
  signed lines and the index file are unchanged. The object `_/meta/<org>/<package>`
  is their projection, written in the same call as the line. **A publish never
  fails for it:** it is written through a small agent whose call is made with
  `.outcome`, so a fault is a logged warning and the next change, a retry of the
  publish, or the export's repair writes it again.

**What a package says of itself (#32).** A version's entry also has the
`description`, `license` and `repository` of its `[package]`, so a page needn't
download an archive for them:

```json
{"at":1796000000000, …, "withdrawnAt":null,"description":"Money and rates","license":"MIT","repository":"https://github.com/acme/money"}
```

- **They are the author's own text, and untrusted**: whoever shows them must
  escape them, and check the repository again before linking to it. Admission
  reads them from the archive; they are never in the signed line or the index
  file, and `bynk` doesn't rely on them.
- **Limited on receipt, and never a reason to refuse a publish.** A description
  over 500 characters is cut to 500. A licence over 128 characters, or a
  repository over 256, is dropped rather than cut, since part of either means
  something else. A repository is kept only if it is an `https` URL with no user
  name in it, so a `javascript:` URL is never stored. A field that isn't kept, or
  that the manifest doesn't give, is absent.
- **A takedown removes them**, since the words may be the reason for it. A yank
  keeps them. The backup's copy of the record is overwritten when the export next
  copies the changed object (within a day), so until then the backup still holds
  the words, and a copy of the backup made elsewhere keeps them. A restore never
  adopts a withdrawn version's.
- **They may hold personal data**, unlike the rest of a record: an author can
  write a name or an address in a description. A takedown is the only way to
  remove a published version's words, so an erasure request reaches exactly as
  far as a takedown does.
- **Versions published before they were kept** get them from the catalogue's
  backfill (above), which reads each stored archive once through the same
  admission. It changes no archive and no index line. An archive that is gone, or
  that the pinned admission now refuses, is a warning in the log and recorded as
  saying nothing, so it isn't read again. One refresh reads at most 20 archives: a
  package with more is given again by the answer's `next` until it is finished.

**Approximate, for versions that predate the records.** A version published
before records were kept has none, and no one can tell when it was published or
by whom. The catalogue's backfill (below) gives it an *approximate* record: `at`
is the time its archive was stored, `approximate` is `true`, and `by` is `null`:
a backfill never invents a publisher. Two versions of one tree share an archive,
so the later gets the earlier time (hence "approximate"), a version withdrawn
before the backfill has no archive and so no `at`, and a yank or withdrawal
before the records have no time. The backfill never overwrites a precise record,
and a repeat changes nothing.

**Export and restore.** `_/meta/` is copied by the export as an index file is.
A restore copies it back with the packages (`seed/seed.sh --restore`, see
"Export and restore"), and each `PackageIndex` adopts its records from it on its
first call, as it adopts its lines from the index file, so precise times and
publishers survive. A meta object that can't be read (not JSON, or from a newer
service) is not adopted, with a warning: the change that called goes ahead.

## Publishing

The publish API is the protocol's ("Publish API"), answered as
`bynk registry serve` answers it, so `bynk publish` and `bynk yank` work
against it unchanged:

| Request | Does | Answers |
|---|---|---|
| `PUT /_/api/<org>/<package>/<version>` | admit the archive, store it, sign and append its line | `201` and the line; `200` and the existing line for the same tree again |
| `POST /_/api/<org>/<package>/<version>/yank` | mark the version yanked | `200` `{"ok": true}` |
| `POST /_/api/<org>/<package>/<version>/unyank` | clear it | `200` `{"ok": true}` |

Every refusal is JSON `{"error", "message"}` with the reference server's status:
`400 invalid_package` for an archive the rules refuse (or one naming another
package or version), `401 unauthorised`, `403 forbidden`, `404 not_found`,
`409 version_exists` for another tree under a published version, `410 withdrawn`
for a version taken down (and `409 withdrawn` to un-yank one),
`413 too_large` past the 64 MiB cap, and `400 unpublishable_dependency` for a
dependency that doesn't resolve here (below). The router's own refusals are
rendered by `on rejected`.

**The publication rule** (packaging §6.2; bynk-lang/bynk#2413, decision D): a
package published here may depend only on what resolves here. Before an upload
is stored, each of its registry dependencies is checked:

- its organisation is claimed here and isn't blocked (a blocked name is held
  for a private registry, so nothing in it resolves here);
- its package has a version that isn't withdrawn and that the range admits.
  Ranges are read as Cargo reads them, as the manifest does
  (`src/registry/ranges.bynk`). A yanked version counts: yanking keeps a version
  resolvable for existing locks.

The first dependency that fails is refused as `400 unpublishable_dependency`,
naming it and why. Publish the dependency here first. A retry of a tree already
published passes whatever its dependencies' state now: it was admitted once
(D10). The rule is this service's, not the protocol's: a private registry may
accept dependencies on this one, so the shared rules stay neutral.

**The rules are the shared crate's.** Admission, the bytes a line's signature
covers, and what `config.json` says about a key all come from
`bynk-registry-core`, the code the client and the reference server use, run as a
wasm module through `adapter registry.admission`. The module is the pinned
release's, never committed: `scripts/install-release.sh` (or
`scripts/admission-module.sh` alone) installs it after a clone, and again after
bumping `bynk-toolchain`. To try an unreleased change to the rules, build it
from a `bynk-lang/bynk` checkout instead:
`BYNK_REGISTRY_CORE_SRC=<checkout> scripts/admission-module.sh` (it needs the
`wasm32-unknown-unknown` Rust target).

**One writer per package.** `PackageIndex[<org>/<package>]` holds the package's
lines and decides each append: new, a retry of the same tree, or a conflict. The
index file in the bucket is its projection, rewritten by the agent inside the
call that made the change, so concurrent changes never land out of order. A
package that was seeded before the agent existed is adopted from its index file
on the first call; a line there that doesn't parse is refused, never dropped.

### Secrets

| Secret | What |
|---|---|
| `REGISTRY_SIGNING_KEY` | The online delegate's private key: the PKCS#8 file `bynk registry delegate --delegate-out` writes, base64-encoded |
| `REGISTRY_SIGNING_PUBLIC` | Its public half, `ed25519:…` (what `delegate` prints) |
| `REGISTRY_TOKENS` | The operator tokens, as JSON: `[{"sha256", "organisations", "can"}]` (optional) |
| `GITHUB_CLIENT_ID` | The registry's GitHub OAuth app (see "Accounts") |
| `GITHUB_CLIENT_SECRET` | The OAuth app's client secret, for the web sign-in only (the device flow uses none). Read only in the code exchange, never logged or echoed. Unset, empty or blank, the web sign-in answers `503 web_sign_in_unavailable`, with no device-flow fallback. `bynk deploy` sets a secret only if absent and takes an empty value from the environment as real: create `REGISTRY_GITHUB_CLIENT_SECRET` (and the two keys) in the GitHub environment **before** the first deploy of this code. If an empty value was already deployed, deploy once with `--force` or run `wrangler secret put GITHUB_CLIENT_SECRET` |
| `GITHUB_APP_ID`, `GITHUB_APP_PRIVATE_KEY` | The registry's GitHub App (see "The GitHub App", under "Accounts"), for **organisation claims** only: its numeric id, and its private key as a **base64 PKCS#8 document in DER form**, not the PEM. GitHub hands out a PKCS#1 PEM; convert it with `openssl pkcs8 -topk8 -nocrypt -in app.pem -outform DER \| base64 -w0` (`base64 \| tr -d '\n'` on macOS), as `go-live.sh` does (`-outform DER` matters: without it `openssl` prints a PEM, and the base64 of that is refused). The key is read only to sign the App's JWT, and appears in no answer and no log. **Unset, empty, blank or unparseable** (an id that isn't digits; a key that isn't base64, isn't an RSA PKCS#8 key, or is the PEM itself) **organisation claims answer `503 github_app_unavailable`**, and nothing is signed or sent to GitHub; a person's claim of their own login's name and everything that isn't a claim are unaffected, and publishing never calls GitHub. `bynk deploy` sets a secret only if absent and takes an empty value from the environment as real: create `REGISTRY_GITHUB_APP_ID` and `REGISTRY_GITHUB_APP_PRIVATE_KEY` in the GitHub environment **before** the first deploy of this code, or that deploy sets them empty. If empty values were already deployed, deploy once with `--force` or run `wrangler secret put GITHUB_APP_ID` and `wrangler secret put GITHUB_APP_PRIVATE_KEY`. Rotating the key is one secret change; organisation claims fail closed meanwhile |
| `WEB_SESSION_KEY`, `LOGIN_STATE_KEY` | The HMAC keys of the web session cookie and of the short-lived sign-in state cookie: 32 random bytes, base64url without padding, generated once by `go-live.sh` and never in git. To rotate, move the old value to `WEB_SESSION_KEY_PREV` (or `LOGIN_STATE_KEY_PREV`), which verifies only, set a new one, deploy, and drop the `_PREV` after 24 hours (30 days for a full session cap). **A key that is unset, empty, blank, shorter than 32 bytes once decoded, not base64url or padded is refused, and nothing is signed or verified with it** (`bynk deploy` deploys an unset GitHub secret as an empty one, and never replaces it): both login routes and renew answer `503 web_sign_in_unavailable` before they issue or spend anything, and a request that carries a web cookie faults at the cookie check (`500`, the log naming the variable, never the key) instead of being let through. An absent or empty `_PREV` is no previous key (the usual state); a blank, short, malformed or padded one, or one equal to the current key, is refused the same way |
| `GITHUB_BASE`, `GITHUB_API_BASE` | GitHub's sign-in and API origins; default `https://github.com` and `https://api.github.com` (tests point them at a fake) |
| `REGISTRY_OIDC_TRUST` | Optional, never in production: another OIDC issuer for the `Workload` actor (see "Trusted publishing") |
| `GITHUB_API_TOKEN` | A GitHub token for looking users and repositories up (a fine-grained token with no permissions is enough). Optional for `bynk dev`; needed in a deployment, where GitHub refuses anonymous lookups from Cloudflare's shared addresses. A missing or bad token shows as `502 github` on adding a member, an operator's claim and registering a trusted publisher, not as a missing name |
| `REGISTRY_QUOTAS` | Optional: raised storage quotas, as JSON `[{"org", "bytes"}]`; an organisation not listed has 1 GiB (see "Limits") |

**The root key never reaches the service.** Before every signature the service
checks its key against the bucket's `config.json`: a delegation from the newest
chain key names it and verifies, and no revocation names it; and a signature it
makes verifies. A key that fails is never used, and the publish is refused
(`500 internal`, naming the misconfiguration).

**Operator tokens** are the bootstrap and CI path, beside the tokens people
mint through accounts. They don't expire, and an operator manages them by
updating the secret. A token whose `can` includes `operate` may also use the
account API as any organisation's owner: that is how a reserved name is claimed
for its rightful owner, and how a dispute is settled. Mint each with
`bynk registry token <file> --org <org> [--can publish,yank]`, which prints the
token once and writes only its sha256; convert the file to the secret's JSON
(`python3 -c 'import json,sys,tomllib; print(json.dumps(tomllib.load(open(sys.argv[1],"rb"))["token"]))' tokens.toml`).
Changing a token is updating the secret.

Two capabilities exist only on operator tokens, and `bynk registry token`
doesn't mint them: `operate` (above) and `withdraw` (see "Takedowns"). Add such
an entry to the JSON by hand, with `"organisations": []`:

```bash
python3 -c 'import hashlib,json,sys; print(json.dumps({"sha256": hashlib.sha256(sys.argv[1].encode()).hexdigest(), "organisations": [], "can": ["withdraw"]}))' "$TOKEN"
```

Keep them apart: the token that settles disputes needn't delete archives, and
neither belongs in CI. The one exception is a separate `withdraw` token that only
staging holds, for the deploy's purge check (see "Deploying").

## Accounts

People sign in with GitHub, and the web UI keeps them signed in with a cookie
(below); the `bynk` client signs in through the OAuth **device flow** (no
password, no GitHub credential of a person's kept, and no cookie). They add members to the organisations they own,
and mint the publish tokens `bynk publish` uses. The `bynk` client drives it (R3.1,
bynk-lang/bynk#2378; see the CLI reference for `bynk login` and `bynk org`):

```bash
bynk login --registry <name>                # prints a code to approve at GitHub, then waits
bynk org claim <your-github-login-or-organisation>   # their own login's name, or an organisation's they own and installed the App on; the registry's operators claim the rest
bynk org member add acme <github-login>
bynk org token mint acme --days 90 --save   # into acme's slot in the credentials file, for bynk publish
bynk org show acme
```

**Claims are bound to GitHub.** A name can be squatted if anyone signed in may
claim any free name, first come. So a claim is bound to GitHub, where identity
here already lies (`design/2026-12-13-github-claims.md`):

- **A person claims the name of their own GitHub login, or of an organisation
  they own.** The name is exactly the GitHub account's **current login,
  lower-cased**, and the route's `<org>` must equal it: owning `acme` doesn't
  give `acme-sdk`. A login that starts with a digit, has an upper-case letter or
  a character a login can't have, or is over 39 characters, has no name
  (`400 unmappable`): an operator may claim such a name for its owner. **Refusals
  that need no GitHub answer are made first, so GitHub is asked only about a
  plausible claim of a free name**: `400 unmappable`, `403 reserved` (below),
  `409 taken` for a name already held, and `403 forbidden` for a person who names
  an `owner` (an operator's act).
- **Their own login needs no App.** The registry asks GitHub for the account
  *by its numeric id* (`GET /user/<id>`), never trusting the login the session
  recorded: a login can be renamed and reused, an id can't, and a session made
  before a rename would otherwise claim a name another person holds now.
- **An organisation is proved through the GitHub App**, installed on it by an
  owner (see "The GitHub App"). The claim makes three requests: the installation
  of the organisation (by its name, signed with the App's JWT), an installation
  token minted for it (valid an hour, used for one request and never stored), and
  the person's membership of the organisation, **by the organisation's id**. The
  claim stands only if the person's membership is `role: admin` and `state:
  active`, the installation isn't suspended, and **every answer's id matches**:
  the installation's account id equals the membership's organisation id, and its
  user id equals the signed-in person's, so a login that changed hands between
  the requests is refused, never believed.
  - `403 not_owner`: a member, a billing manager, a pending invitation, or no
    membership (GitHub's `404`). Only an owner claims an organisation.
  - `409 app_not_installed`: GitHub's `404` for the installation, or a
    suspended one. The message names the App's install page when `GITHUB_APP_SLUG`
    is set (see "The GitHub App"); it says only what the claimant can fix about
    their own claim, and nothing about another organisation's members or
    installation.
  - `409 github_changed`: the answers disagree about who or what is meant (a
    membership of another organisation or person, an installation of another
    login, or the session's own account gone). Nothing changed; retrying is safe.
  - `409 already_bound`: that GitHub account already holds another registry name.
  - `502 github`: GitHub couldn't be reached, answered any status but `200` or
    `404` (a `5xx`, a rate limit, a `403` or `429`, an unreadable answer). **A
    `403`, GitHub's "the App lacks the permission", is `502`, never "not an owner"**,
    and only a `404` for the installation, or for the membership, means what it
    names.
  - `503 github_app_unavailable`: the App's id or key isn't usable (see "Secrets").
  - `429 rate_limited`: the person's hour of GitHub checks is spent; `429
    busy`: the registry's is (see "Limits"). Neither asked GitHub anything.
- **`block` needs the same proof as a claim**: `block: true` holds only a name the
  person could own. A name no one may own can't be held.
- **A claim is bound by id.** The organisation records the GitHub account's
  id (a person's, or the organisation's), its login at the last check (for
  display), the installation that proved it (organisations only) and when it was
  verified. One GitHub account holds **one** name: a second is `409
  already_bound`, even after the account is renamed (the registry name stays,
  because it is the package namespace in every lock). A name held by someone else
  is `409 taken`, and **a GitHub organisation that was deleted and registered
  again under its old name has a new id and never inherits the registry's**: its
  owners are told `taken`.
- **`POST /_/account/orgs/<org>/bind`** binds an organisation that is unbound (an
  operator's claim, or one from before bindings) to its GitHub account, by the
  same proof as a claim, for its registry owner signed in as themselves: the
  account must map to this very name (their own login's, or an organisation they
  own through the App). It answers as a claim does, `409 already_bound` for a
  bound organisation (binding is one way) or an account that holds another name,
  `403 forbidden` for anyone but the registry's owner (an operator token too: an
  operator binds through `POST /_/operator/orgs/<org>/bind`, below) and `403
  reserved` for a reserved name.
- **An operator's claim is unbound**: `owner` names the GitHub login who
  becomes the owner, and proves nothing about GitHub. So are the organisations
  that existed before bindings (grandfathered; they work as they did). The
  view says which: `GET /_/account/orgs/<org>` has a `github` field, which is
  `{"kind":"None"}` for an unbound organisation and `{"kind":"Some","value":
  {"kind":"user" | "org","id","login","verifiedAt","state"}}` for a bound one
  (`state` is `current`, `app_missing`, `owner_lapsed` or `gone`, as "The life of
  a binding" below says; the toolchain writes every `Option` this way). A claim's
  `201` carries the same `github` (`kind`, `id`, `login`).
- **Every refusal changes nothing**: no owner, no membership index entry, no
  directory entry, no reservation. A reservation of the account's one name
  is made before the claim and given back if the claim doesn't take hold, unless
  the name turns out to be bound to the account after all (two owners of one
  organisation claiming at once: one wins, and the loser's `409 taken` leaves
  the winner's reservation alone); a repeat of an interrupted claim finishes it.
- **GitHub failing fails closed**, as everywhere (see "When GitHub fails").

**The life of a binding** (`design/2026-12-13-github-claims.md`, D9). A binding
is checked when it is made and again later, because GitHub changes: an owner
leaves, the App is uninstalled, an organisation is renamed or deleted. Every
check starts **from the binding's ids, never its name**: the account's current
login by id (`GET /user/<id>`, which answers for organisations too), the
installation by its id (`GET /app/installations/<id>`, App JWT) and the owners'
memberships by the organisation's id, and an answer about another id is never
believed. **Only GitHub's `404` is a finding** (the account is gone, the
installation is gone, the person is no owner). Any other failure (a `5xx`, a
`403`, a `429`, an unreadable answer, no answer) or an App that isn't set up is
"GitHub is down": **it changes nothing**, never lapses an owner, marks an App
missing or ends a token.

| What GitHub shows | The registry's state | What it does |
|---|---|---|
| a rename | `current`, with the login refreshed | nothing breaks: the registry name is the package namespace in every lock and stays; the login is shown as GitHub has it, and the old login's new owner is `409 taken` |
| the registry owner is no longer an active owner (a `404` membership, or `role` other than `admin`, or not `active`) | `owner_lapsed` | the owner's **management is refused** (`403 owner_lapsed`: block, members, tokens, trusted publishers) and the **tokens they minted end**, as a removed member's do; they still revoke what they minted; **members and publishing carry on**, and a current owner of the GitHub account may **adopt** the name (below) |
| the App is uninstalled or suspended (the installation is a `404`, the account still answers) | `app_missing`, since the first check that found it so | **management is refused for everyone** (`409 app_not_installed`: block, members, tokens, trusted publishers; revoking stays allowed, as it only reduces access); publishing and the trusted exchange carry on. **After 7 days with the App still missing, the tokens the registry owner minted end**, because membership can't be read to tell whether they left; other members' tokens stay. A reinstall (it has a new installation id, found through the organisation's login and accepted only if it is the bound account's) and `verify` restore management, not the ended tokens |
| the account is deleted (`GET /user/<id>` is a `404`) | `gone` | **nothing is refused**: packages, members, tokens and the owner's management carry on, so existing locks keep resolving; checking ends, no new person can adopt it, and a GitHub organisation registered again under the old name has a new id and inherits nothing (`409 taken`; its owners' `verify` is `409 account_gone`). An operator may bind the name again (below) |

**When it is checked.**

- **Lazily, before management.** Adding or removing a member, blocking or
  unblocking, minting a token, and registering or removing a trusted publisher
  first re-check a binding **verified more than 24 hours ago**, for a person who
  is a member (a stranger asks GitHub nothing). It costs one of the person's
  hourly GitHub checks (see "Limits"): `429` if spent. A check GitHub can't
  answer is **`502 github` and the action isn't done**; it isn't asked again for
  five minutes. An operator's request, an unbound organisation, a deleted
  account and a binding verified today ask nothing. **Publishing, the trusted
  exchange and reading never wait on GitHub.** With the App's id or key unset
  there is nothing to ask, and management goes on as it did.
- **Daily, by a sweep.** A cron (`47 * * * *`, `src/registry/store/lifecycle.bynk`)
  checks **at most ten organisations a tick** (`BindingSweep` keeps the cursor);
  a pass starts a day after the last began and visits every organisation in the
  directory, so a lapsed owner's tokens end even when no one touches the
  organisation. It spends the registry's shared hour of GitHub checks (600, see
  "Limits"), so a flood can't starve people's claims and a tick that finds the
  budget spent defers its organisations to the next. A tick with no pass due, or a
  pass run again, changes nothing more. It also asks about the people who minted
  through a team (see "Teams as a source of members"). It needs no new Cloudflare
  resource: it is a third cron beside the export's and the catalogue's, in no
  `bynk.toml` or `bynk.deploy.lock` setting.

**`POST /_/account/orgs/<org>/verify`.** The registry's owner, or any current
owner of the bound GitHub account, signed in as themselves (account token or web
session; an operator is `403`), re-runs the check: it refreshes the login and the
verification, clears `app_missing` after a reinstall, and answers `{"state",
"adopted", "review": {"members"}}`. When the registry's owner has lapsed and the
caller is a current owner of the account, it **adopts** the name:

- the caller becomes the registry's owner and a member, and `owner_lapsed` clears;
- the tokens the lapsed owner minted end (the sweep may have ended them already);
- **every trusted publisher whose repository isn't under the bound GitHub
  account is removed** (each repository asked of GitHub by its id, because a
  lapsed owner could have pointed one at their own repository; if GitHub can't
  say, nothing changes and the answer is `502`). The new owner registers again what
  they want;
- **members stay**, the lapsed owner's own membership included, since who added
  whom isn't stored; `review.members` lists them for the adopter to look at. Until
  someone adopts, a lapsed owner's members and trusted publishers still work: that
  residual is the design's (D10).

Refused before GitHub is asked: `401`, `403 forbidden` (an operator), `404`, `409
not_bound` (bind it first), `409 account_gone`, `429`. After it: `403 not_owner`
(the caller isn't a current owner of the account, or is the lapsed owner), `409
app_not_installed`, `409 github_changed`, `502 github`, `503
github_app_unavailable`. **Every refusal changes nothing**: only the registry's
owner's `verify`, or a current owner's, records what GitHub said.

**Teams as a source of members** (`design/2026-12-13-github-claims.md`, D6). Members
are an explicit list, and a GitHub team lets an organisation follow GitHub where it
wants to. The owner of a **bound GitHub organisation** (not an unbound name or a
personal one: `409 not_bound`) names a team by slug, `PUT /_/account/orgs/<org>/teams/<slug>`.
The registry asks GitHub for the team in the organisation's GitHub account
(`GET /orgs/<login>/teams/<slug>`, with an installation token, the account's login
fetched by its id) and keeps it **by GitHub's numeric ids**, the team's and its
organisation's, which every later answer must equal: a team of another
organisation, or an answer that names one, is `404 not_found` or `409
github_changed`. Naming spends one of the owner's hourly GitHub checks (see
"Limits"), is refused for anyone but the owner and while management is frozen
(`403 owner_lapsed`, `409 app_not_installed`), and is repeatable. An organisation
names at most **three** teams (`409 teams_full`).

- **A team member mints.** A person who is no member of the organisation but is in
  one of its teams may `POST /_/account/orgs/<org>/tokens`. Each mint is **checked
  live with the installation token**, never remembered: the organisation's login and
  the person's by id, the team (its id and organisation's must be the stored ones),
  the person's membership of the organisation (whose answer names both ids, which
  must be the ones asked about: GitHub's team-membership answer carries no ids, so
  this is what pins the login to the person), then `GET
  /orgs/<login>/teams/<slug>/memberships/<login>`. An **active** membership, as a
  `member` or a `maintainer` (GitHub gives an organisation's owners that role, and
  counts a team's child teams), passes. The mint spends one of the person's hourly
  GitHub checks and then the shared budget (`429`). A direct member's mint, and any
  mint in an organisation with no teams, asks GitHub nothing, as before.
- **Fail closed.** Only GitHub's `404` is "not in the team": the same `404 not_found`
  a stranger gets, so nothing about the organisation's teams is revealed. Anything
  else (GitHub unreachable, a `5xx`, a `403`, a `429`, an unreadable answer, answers
  that don't agree) refuses the mint, **mints nothing and changes nothing**: `502
  github`, `409 github_changed` (the answers named another person or organisation),
  `409 app_not_installed` (the installation is gone, or was reinstalled under a new
  id: `verify` finds it) or `503 github_app_unavailable`. While the App is missing
  or the account is gone, a person who is only in a team can't mint.
- **No one is indexed.** A team member is no member: they have no entry in
  `GET /_/account/orgs` and can't read the organisation's detail; the owner's view
  lists the teams. A token records the team it was minted through (`team` in the
  owner's listing of its tokens), and a team member revokes what they minted, even
  after leaving the team, and nobody else's.
- **A renamed team is followed by its id.** The slug is only a hint for the URL.
  If the stored slug is now a `404`, or is another team's, the registry looks for
  the team **by id** among the organisation's teams (at most three pages of a
  hundred; **each page is a GitHub request and spends a unit of the shared budget**, and with it spent the check refuses), asks about it under its current slug and keeps that slug. A team that
  is on no page is gone, and grants nothing; if the pages ran out before the end of
  the list nothing is guessed: the check is `502`.
- **Tokens end when the person leaves.** A token already minted stays valid until
  it expires, **unless the daily sweep finds its minter has left the team** it was
  minted through (or the team is gone, or the person's account or membership of the
  organisation): then it ends as a removed member's does. After an organisation's
  binding check finds it current, the sweep asks, in the same tick, about the people
  who minted through a team (never direct members), **at most five people an
  organisation a tick**, in id order, carrying on from there on the next tick until
  all have been asked (the pass doesn't move on from the organisation before). Each
  person asked, and the opening of GitHub for the organisation, spend one check of
  the shared budget alone, and a tick that finds it spent holds the rest for the
  next. Only a finding ends tokens (a `404`, a team or account gone): GitHub failing
  changes nothing, the organisation's cursor moves past the batch it failed at, and the pass goes on to the next organisation: one that always fails stalls no one. Those people are asked again on the next pass.
- **Removing a team** (`DELETE /_/account/orgs/<org>/teams/<id>`, the owner's)
  ends the tokens minted through it, exactly as removing a member ends theirs.

**The claim limit.** A person owns at most **20 names** (`ClaimLimit`). A claim
that would be the 21st is `429 claim_limit`, refused before GitHub is asked, so it
costs no GitHub check, and nothing changes (no name, no reservation, no index
entry). The same limit holds where a name comes to someone another way:
**adoption** through `verify` (`429 claim_limit`, after the check that found the
owner had lapsed, and before anything changes), an operator's **`owner` transfer**
to someone at their limit, and an operator's **claim for an owner**. An operator
raises the person's limit first (below). Which names count: those the person is
the registry owner of (a lapsed owner still is, and a blocked name counts); being a
member of someone else's name doesn't. The count is made when asked, from the
person's owner index (`Owned`, below) and each organisation's own owner, and is
never stored, so it can't drift from the names. Repeating a claim of a name one already
owns is never refused for the limit: it isn't a further name. The only state is a
limit an operator has set (`ClaimLimits`, keyed by GitHub id); none is the 20.

```bash
# Set a person's limit (1 to 500; the default is 20). Lowering it takes no name away: it only
# refuses further ones. Bearer only: a person can't raise their own, and a cookie, a person's
# token or no credential is 401. The person is named by GitHub login and looked up once.
curl -X PUT https://<registry>/_/operator/accounts/<github-login>/claim-limit -H "authorization: Bearer $OPERATOR" \
  -H 'content-type: application/json' -d '{"limit":50}'
#   200 — {"login", "id", "limit", "owned"}; 400 for a limit outside 1 to 500 or a login GitHub doesn't have;
#   429 busy; 502 github
```

**The operator's routes** (`operate`, bearer only: a cookie, a person's token or
no credential is `401`, and the cookie guard keeps them off its list):

```bash
# Bind an unbound organisation to a GitHub account on an operator's word. GitHub is asked for
# the account by its id; an organisation needs the App installed on it. A name whose account is
# gone is bound again, the one binding that moves.
curl -X POST https://<registry>/_/operator/orgs/acme/bind -H "authorization: Bearer $OPERATOR" -H 'content-type: application/json' \
  -d '{"kind":"org","id":5001}'        # or {"kind":"user","id":…}
#   200 — {"org", "github": {"kind", "id", "login"}}; 404 no such name or GitHub account; 409 already_bound,
#   app_not_installed, personal_name; 429 busy; 502 github
# Transfer a name to another owner (the dispute route; there is no automatic transfer).
curl -X POST https://<registry>/_/operator/orgs/acme/owner -H "authorization: Bearer $OPERATOR" -H 'content-type: application/json' \
  -d '{"owner":"<github-login>"}'
#   200 — {"org", "owner", "review": {"members"}}: the new owner, the previous owner's tokens ended, members kept,
#   a bound organisation's trusted publishers outside the account removed; a personal name goes only to its own account
```

An unauthenticated request is still `401`. The names no login maps to, the
reserved ones and disputes are the registry's operators': ask them.

The API underneath is JSON, so `curl` drives it too:

```bash
# Sign in: open verificationUri, enter userCode, then poll every `interval` seconds.
curl -X POST https://<registry>/_/account/login
curl -X POST https://<registry>/_/account/login/poll -H 'content-type: application/json' -d '{"poll":"<poll>"}'
#   400 authorization_pending — not yet; 429 slow_down — poll less often; 200 — {"token": "bynka_…"}

# A person claims their own login's name, or an organisation's they own and have installed the App on
# (201, bound to the GitHub account by its id).
curl -X POST https://<registry>/_/account/orgs/<your-github-login-or-organisation-in-lower-case> -H "authorization: Bearer $ACCOUNT" -H 'content-type: application/json' -d '{"block":false}'
# The registry owner of an unbound organisation binds it, by the same proof.
curl -X POST https://<registry>/_/account/orgs/acme/bind -H "authorization: Bearer $ACCOUNT"
# Re-check a bound organisation (its owner, or a current owner of its GitHub account); a current owner
# adopts the name when its registry owner has lapsed (see "The life of a binding").
curl -X POST https://<registry>/_/account/orgs/acme/verify -H "authorization: Bearer $ACCOUNT"
#   200 — {"state": "current", "adopted": false, "review": {"members": []}}
# An operator claims a name no login maps to, or a reserved one, for its owner (unbound);
# the owner then adds a member and mints a publish token.
curl -X POST https://<registry>/_/account/orgs/acme -H "authorization: Bearer $OPERATOR" -H 'content-type: application/json' -d '{"block":false,"owner":"<github-login>"}'
curl -X PUT  https://<registry>/_/account/orgs/acme/members/<github-login> -H "authorization: Bearer $ACCOUNT"
curl -X POST https://<registry>/_/account/orgs/acme/tokens -H "authorization: Bearer $ACCOUNT" -H 'content-type: application/json' \
  -d '{"can":["publish","yank"],"days":90,"note":"laptop"}'
#   201 — {"token": "bynk_…" (shown once), "info": {"id": …, "expiresAt": …}}
```

| Request | Who | Does |
|---|---|---|
| `POST /_/account/login`, `POST /_/account/login/poll` | anyone | sign in; the account token lasts 30 days |
| `GET /_/account/login/github`, `GET /_/account/login/github/callback` | anyone | the web sign-in (see "Signing in from the web UI"); `?return=/path` is where it lands |
| `POST /_/account/session/renew` | the web session | slide a web session: `{"renewed": true, "retryAfter": 0}` and a fresh cookie, or, within five minutes of a renewal, `{"renewed": false, "retryAfter": <seconds>}` and none; `401` past the absolute cap |
| `DELETE /_/account/session` | the session | sign out: an account token's session, or this browser's current web session and its cookie. `401` with neither |
| `DELETE /_/account/sessions` | the web session | **sign out everywhere**: ends every web session of the person (this browser's included) and deletes its cookie, `204`. Cookie only: a bearer is `401`. It ends **web sessions only**: a device-flow account token (`bynka_…`, what `bynk login` holds) is keyed by its digest and can't be listed per person, so it stays until it lapses or `DELETE /_/account/session` with it ends it |
| `GET /_/account/me` | the session | who is signed in: `{"id", "login", "expiresAt"}` (`expiresAt` in epoch milliseconds, as at sign-in; for a web session it is the end of the 30-day cap, the latest it can last). `401` for no credential, a malformed or unknown token, a lapsed or signed-out session and an operator token: it is about people, and doesn't say what kind of credential it was given. Never echoes either; `no-store` |
| `POST /_/account/orgs/<org>` `{"block", "owner"?}` | a person (an account token or a web session), for their own GitHub login's name or an organisation they own; an operator, for someone (`owner`) | claim a free name; `block: true` holds it without publishing. A person's claim is bound to their GitHub account (see above): `201` with `github`, or `400 unmappable`, `403 reserved`, `403 forbidden` (naming an owner), `403 not_owner`, `409 taken`, `409 already_bound`, `409 app_not_installed`, `409 github_changed`, `429 claim_limit`, `429 rate_limited`, `429 busy`, `502 github`, `503 github_app_unavailable`. An operator's is unbound, and held to the same limit |
| `POST /_/account/orgs/<org>/bind` | the registry owner of an unbound organisation, signed in as themselves (account token or web session) | bind it to its GitHub account by the same proof as a claim: `200` with `github`; the refusals of a claim, `409 already_bound` once bound, `403 forbidden` for anyone else (an operator token too), `404` for a name they can't see |
| `POST /_/account/orgs/<org>/verify` | the registry owner, or a current owner of the bound GitHub account (account token or web session) | re-run the check of a bound organisation, and adopt the name if its owner has lapsed: `200 {"state", "adopted", "review"}` (see "The life of a binding"); an adoption is held to the claim limit: `429 claim_limit`, nothing changed |
| `POST /_/operator/orgs/<org>/bind`, `POST /_/operator/orgs/<org>/owner` | an operator (`operate`); bearer only | bind an unbound name to a GitHub account by id, and transfer a name (see "The life of a binding") |
| `PUT /_/operator/accounts/<login>/claim-limit` `{"limit"}` | an operator (`operate`); bearer only | set how many names that person may own (see "The claim limit"): `200 {"login", "id", "limit", "owned"}`; `400` for a limit outside 1 to 500 or a login GitHub doesn't have, `429 busy`, `502 github` |
| `GET /_/account/orgs` | the session | the organisations the person owns or belongs to: `{"orgs": [{"name", "role": "owner" \| "member", "blocked"}], "truncated"}`, by name, **at most 100**: `truncated` is `true` when there were more (the first 100 by name are given, the same ones every time) and `false` otherwise. An operator token, as no credential, is `401`; `no-store` |
| `GET /_/account/orgs/<org>` | members (token or web session) | the owner, members, whether it is blocked, its tokens (never the tokens themselves), its trusted publishers, its `teams` (`{"id", "orgId", "slug"}`), and `github`: what the name is bound to, if anything; `no-store` |
| `PUT /_/account/orgs/<org>/blocked` `{"blocked"}` | the owner (token or web session) | block or unblock; the catalogue's document follows on the next read (see "Catalogue"). This and the members, tokens and trusted-publisher routes below re-check a stale binding first and are refused when the owner has lapsed or the App is missing (see "The life of a binding") |
| `PUT /_/account/orgs/<org>/members/<login>` | the owner (token or web session) | add a member (stored by GitHub's numeric id) |
| `DELETE /_/account/orgs/<org>/members/<id>` | the owner (token or web session) | remove a member (the owner stays) |
| `PUT /_/account/orgs/<org>/teams/<slug>` | the owner (token or web session) | name a GitHub team as a source of members (see "Teams as a source of members"): `200 {"id", "slug"}`; `403 forbidden`, `404 not_found`, `409 not_bound`, `409 teams_full`, `409 app_not_installed`, `409 github_changed`, `429`, `502 github`, `503 github_app_unavailable` |
| `DELETE /_/account/orgs/<org>/teams/<id>` | the owner (token or web session) | remove a team by its GitHub id; the tokens minted through it end |
| `POST /_/account/orgs/<org>/tokens` `{"can", "days", "note"}` | members, and people in a team the organisation names (token or web session) | mint a publish token for 1 to 365 days; a person who is only in a team is asked of GitHub, live (see "Teams as a source of members") |
| `DELETE /_/account/orgs/<org>/tokens/<id>` | the owner; the person who minted it, a team member included (token or web session) | revoke it |

**Signing in from the web UI (#35).** The web UI (production
`https://packages.bynk-lang.dev`, which calls this API cross-origin but
same-site) uses GitHub's redirect flow and holds a cookie; the device flow and
its 30-day `bynka_…` token are unchanged for the CLI.

- **Start.** `GET /_/account/login/github?return=/path` answers `302` to GitHub's
  authorise URL with a random `state` and a PKCE (S256) challenge, and sets the
  `__Host-login` state cookie (10 minutes, `HttpOnly`, `Secure`, `Path=/`,
  host-only, `SameSite=Lax`), which carries the `state`, the verifier and the
  validated return path. Already signed in on the web: `302` to the app's home
  (`APP_HOME`, in `bynk.toml`), with no GitHub round trip. The `return` path must
  begin with `/`, not `//`, hold no `\` or control character and no non-ASCII,
  and be at most 256 bytes; anything else is dropped and the person lands on the
  home.
- **Callback.** `GET /_/account/login/github/callback` needs that cookie and a
  `state` equal to the one in it. Any other case (no cookie, a tampered one, a
  state from another browser, a missing `code`, GitHub's `error`, a code GitHub
  refuses, or GitHub being down) is `302` to `APP_HOME/?signin=failed`: a fixed
  code, never GitHub's text, and no session. Otherwise the code is exchanged
  with the verifier and `GITHUB_CLIENT_SECRET`, the person is recorded, the
  `__Host-session` cookie is set (24 hours, `HttpOnly`, `Secure`, `Path=/`,
  host-only, `SameSite=Lax`, signed with `WEB_SESSION_KEY`, one server-side
  record per session), the state cookie is deleted, and the browser lands on
  `APP_HOME` plus its return path. The access token is used once, to ask who
  signed in, and never kept. The callback is a `GET` that sets a cookie, so the
  compiler warns (`signed_cookie_issue_on_safe_method`) and the unsafe-method
  check doesn't apply: `state`, bound to the browser's cookie, is its defence.
- **Unavailable.** Without a usable client secret, client id, `LOGIN_STATE_KEY`
  or `WEB_SESSION_KEY` (see "Secrets"), both routes are
  `503 {"error": "web_sign_in_unavailable"}`, setting nothing and never falling
  back to the device flow. The check precedes the single-use code's exchange, so
  a misconfiguration doesn't burn the person's code.
- **Lifetime.** A web session is **24 hours, slid by `POST
  /_/account/session/renew`**, which the UI calls on activity at most every 30
  minutes; the registry allows one **every five minutes per person**, else
  `{"renewed": false, "retryAfter": n}`. A renewal doesn't end the session
  before it, so two tabs never sign each other out. The **absolute cap is 30
  days from the person's last sign-in**, checked on every request: past it a
  cookie is `401` however recently it renewed, and it never comes back. A sign-in
  that finds the person's previous one past its cap ends every web session of
  theirs first, so a capped session still held (a stolen one included) stays
  dead. A second device's sign-in restarts the cap for the person, which is the
  price of the handler not seeing a cookie's age.
- **Sign-out** (`DELETE /_/account/session`) ends *this browser's current*
  session and deletes its cookie. A cookie the browser held before its last
  renewal, or one stolen then, stays valid until it lapses (at most 24 hours):
  accepted. "Sign out everywhere" (`DELETE /_/account/sessions`) ends them all
  (web sessions only: see the table).
- **A cookie is for people, and for these routes.** `GET /_/account/me`,
  `GET /_/account/orgs`, `GET /_/account/orgs/<org>`, `POST
  /_/account/session/renew`, `DELETE /_/account/session` and `DELETE
  /_/account/sessions` read it, and so do the
  routes where a person changes something: claim, `bind`, `verify`, `blocked`, members,
  publish tokens, and trusted publishers (register and delete). On those, a
  cookie acts as its person exactly as that person's account token would: a
  person's claim is the same whatever the credential (their own login's name, or
  an organisation they own through the App), and naming an `owner` is an
  operator's act, which a cookie never is. Every other route, the publish API and its yank, the trusted-publishing
  exchange, the operator and status routes and the public reads declare no cookie, so a cookie there is never read and
  the request is answered as if it had none (`401` where a credential is needed).
  `scripts/check-cookie-routes.sh` holds the list by route, and CI fails when a
  route outside it gains a cookie arm (`scripts/test-check-cookie-routes.sh`
  proves it catches one, on the publish API, the exchange, an operator route and
  a route that is merely not on the list). A cookie only ever names a person: an
  operator comes only from a bearer. **A bearer decides**: if the request carries
  one, an invalid bearer is `401` with no fall-back to a cookie beside it, a valid
  one is its own person (or operator), and an operator token is `401` on the
  person-only reads. Every unsafe method (`POST`, `PUT`, `DELETE`) is checked
  before the cookie is read: a request must be `Sec-Fetch-Site: same-origin`, or
  carry an `Origin` exactly equal to one of `APP_ORIGINS` (never `null`, a sibling
  subdomain not listed, or another scheme or port). **What a refused request
  answers differs by route**, and nothing changes in either case: a route that
  only reads the cookie (sign-out, sign-out everywhere, claim, blocked, members,
  tokens and trusted publishers) sends a request the check refuses to the anonymous
  arm, which is `401` (a valid bearer admits it, as no cookie was needed);
  `POST /_/account/session/renew` issues a cookie, so the seam checks the route
  itself before the body runs and answers **`403`** whatever arm would have
  resolved. The design text expected `401` for both. A cookie request with an
  unusable `WEB_SESSION_KEY` faults at the seam (`500`), still failing closed.
  `scripts/check-web-signin.sh` holds each case, the Origin cases on every
  state-changing route among them.

**When GitHub fails.** Adding a member, a claim (a person's, to fetch their
current login by id and, for an organisation, to ask the App about it; an
operator's, with `owner`), a bind and registering a trusted publisher ask GitHub
who or what a name is. Only GitHub's `404` means there's no such name: `404
not_found` for a member, `400 bad_request` for an operator's claim or a publisher
(for the account of a person's own session, `409 github_changed`; for an
organisation's installation, `409 app_not_installed`; for the person's membership
of it, `403 not_owner`). If GitHub can't be reached, answers any other status (a
`5xx`, a rate limit, a `403` that says the App lacks a permission, a bad
`GITHUB_API_TOKEN`) or answers something unreadable, the request is `502 github`,
as a sign-in GitHub fails is, and never repeats what GitHub said. Nothing is
added, claimed, bound or registered, so it is safe to retry.

**Teams fail closed.** Naming a team and a team member's mint (see "Teams as a
source of members") fail as above: only GitHub's `404` is "no such team" or "not in
the team"; anything else is `502 github` and nothing is named, minted or changed.

**The lifecycle fails the same way, and never on a guess.** The freshness check
before management, `verify` and an operator's `bind` or `owner` are `502 github`
when GitHub can't be asked or answers anything but `200` or `404`, and nothing
changes: a `403`, a `429`, a `5xx`, an unreadable answer or no answer never lapses an
owner, marks the App missing, marks an account gone or ends a token. A failed
freshness check isn't repeated for five minutes. **The daily sweep is the same:
a tick in which GitHub fails leaves every organisation as it was** (its
organisations are tried again on the next pass), and a sweep with the App's id or
key unset changes nothing and asks nothing of GitHub for an organisation. Only a
`404` is a finding: for the account (`gone`), for the installation (`app_missing`)
and for the membership (`owner_lapsed`). Publishing, the trusted exchange and
reading never call GitHub.

**From a browser (CORS, #29).** The account API and the trusted-publishing
routes answer a browser only from the registry web UI's origins, with
credentials and the `Authorization` and `Content-Type` headers allowed; any
other origin gets no grant, and the browser blocks the read. The origins are
the build-time variable `APP_ORIGINS` in `bynk.toml`: production allows
`https://packages.bynk-lang.dev`, staging also a staging UI and
`http://localhost:5173` and `:8787` for development. Each is an exact origin
(`scheme://host[:port]`, no trailing slash), never `*`, which the compiler
refuses with credentials. A preflight is answered before the account limit, so
it doesn't use up the 60 a minute. The credentials are the `Authorization`
header and, for a browser signed in on the web, the `__Host-session` cookie (a
credentialed request needs `credentials: "include"` and an `Origin` in
`APP_ORIGINS`: an unsafe method from any other origin is refused before the
cookie is read). The cookie is read only by the account and trusted-publisher
routes of "Signing in from the web UI", never by the publish API, the
trusted-publishing exchange or the operator routes, which stay same-origin and
take no cookie.

**What a person's requests cost.** Owners add members without the member's
consent, so the work a request does for a person must not grow with how many
organisations added them (#87). Two things hold that:

- **The owner index.** `Owned` (keyed by GitHub id) holds the names a person
  *owns*, and only those; the claim limit reads that one agent, then asks each
  name it holds who owns it. It is written like `Memberships`: an entry *before*
  the ownership it announces (a claim, an adoption, an operator's claim or
  transfer, a restore) and removed *after* the ownership it retracts (the previous
  owner, on adoption or transfer), so a failure leaves an extra entry, never a
  missing one, and an extra entry (a name never made, or one now someone else's)
  counts for nothing because each is checked against its organisation. Reads never
  prune it: that would race the write order. It never holds more than 1000 names
  (`ClaimLimitCeiling`, the most a limit can be set to), which is what bounds every
  read of it: a write that would take it past that is refused (`429 claim_limit`
  for a claim, an adoption, a transfer or a restore) or, for the rebuild, skipped
  and counted as `skipped`. When a person has fewer entries than their limit, no
  organisation is asked at all. It is derived, so it isn't exported, and a
  restore and the rebuild below fill it.
- **A bounded list.** `GET /_/account/orgs` reads at most the first 101 entries
  of the person's `Memberships` index (in the order they were added), asks those
  organisations, and shows what is theirs by name, at most 100. `truncated` is
  `true` whenever the index held more than 100 entries. So a person added to
  thousands of organisations still gets an answer, but may be under-listed (an
  entry in the window that no longer shows can hide a later real one); the list
  says so and never prunes. A cap on how many organisations one person can belong to
  would be a different rule, and is not made here.

**A person's organisations.** `GET /_/account/orgs` reads a per-person index (the
`Memberships` agent, keyed by GitHub id), because agents can't be listed. It is
derived from the organisations, so it isn't exported; a restore rebuilds the
restored organisation's entries. Each entry is written *before* the membership
it announces (a claim, an added member) and removed *after* the membership it
retracts (a removed member), and an added member is indexed again once added,
so a failure part-way, or a removal racing the add, leaves an extra entry, never
a missing one. The list asks each organisation for the person's role, so an
extra entry shows nothing: a removed member, or a name the person never held,
isn't listed. The list is **cut at 100** (`OrgListCap`), by name, so the same request always gives the same list, and `truncated` is `true` when there were more (and, when the index is longer than the 101 entries read, whenever it is: see "What a person's requests cost"). A **blocked** organisation is listed, flagged `"blocked": true`,
to its members only, the rule `GET /_/account/orgs/<org>` follows. Only the
owner's request indexes a member, and a claim of a name someone else holds
indexes nothing.

An organisation that predates the index is listed once an operator rebuilds it
from the organisations (needs `operate`). A call reads at most 20 organisations
and writes about 200 entries (an organisation costs one read and one write per
person), and always takes at least one, so a very large organisation is a call
of its own and a run can't stick at it:

```bash
# Start at offset 0, then send each answer's `next` until `done` is true.
curl -X POST https://<registry>/_/operator/memberships/rebuild -H "authorization: Bearer $OPERATE" \
  -H 'content-type: application/json' -d '{"offset":0}'
#   200 — {"organisations": 20, "entries": 41, "skipped": 0, "done": false, "next": 20}
```

The rebuild fills the owner index (`Owned`) as well. **After a deploy that adds it,
run the rebuild once**: an organisation claimed before then isn't in anyone's
owner index until it runs, so its owner's claim limit doesn't count it (there is no
fallback scan, which would bring the unbounded work back). Production has no
claimed organisations, so that gap is empty there today. `skipped` is how many
owner entries it left out because that person already held 1000.

Every write only adds an entry, so a repeat of any batch, or of the whole run,
changes nothing already right, and a call that failed is finished by sending
the same offset again. The directory only grows, so an offset stays where it
was, and an organisation claimed meanwhile indexes itself. A member removed
between a batch's read and its write can be left with an extra entry, which the
list filters. `scripts/check-upgrade.sh` proves that an upgrade from a tree
without the index starts empty and that the rebuild fills it, the owner index included.

**Names.** An organisation follows the manifest rule. A person's own claim is
their lower-cased GitHub login (above). A short list is reserved
(`bynk` and `bynk-*`, `cloudflare`, `workers`, `npm`, `node`, `deno` and
impersonations of them; `registry.paths.isReserved`); ask the operators for
one: owning a GitHub name doesn't make someone the brand, so `isReserved` holds
for a person whatever their login. A **blocked** organisation refuses every publish. Block a name before
anything is seeded into it: a block refuses publishes, and doesn't hide an
index file already in the bucket.

**Two kinds of token, never interchangeable.** An account token (`bynka_…`)
manages organisations and can't publish; a publish token (`bynk_…`) publishes
and/or yanks for one organisation, and can't manage anything. Both are stored
only as their sha256, and both expire. A publish token works only while its
organisation lists it: removing a member ends every token they minted, and
adding them back doesn't revive those tokens.

**Never enter a code you didn't request.** The device flow's page is GitHub's
own and names the app; someone who persuades you to approve their code signs in
as you.

**The GitHub OAuth app.** Create one per environment under the organisation that
runs the registry, enable **device flow**, and set its **callback URL** to
`https://<registry host>/_/account/login/github/callback` (the web sign-in's).
The device flow uses only the client id, `GITHUB_CLIENT_ID`; the web sign-in also
needs a client secret, generated on the app and set as
`GITHUB_CLIENT_SECRET` (the GitHub environment secret
`REGISTRY_GITHUB_CLIENT_SECRET`). The app is therefore no longer public-only:
the secret is read only to exchange a sign-in's code, and the web routes answer
`503` until it is set. Set `APP_HOME` in `bynk.toml` (the UI's origin, beside
`APP_ORIGINS`).

**The GitHub App.** Organisation claims are proved through a second GitHub
application, beside the OAuth app: the OAuth app signs people in and asks for
nothing beyond who they are, and the App lets an organisation's owner say "this
registry may read who my owners are". One App per environment, created by the
maintainer under the organisation that runs the registry:

- **Permissions: organisation *Members: read*, and nothing else** (no repository
  permission, so installing it asks the owner no repository question), **no
  webhooks, no user authorisation at install**, installable by any account. A
  compromised key can then read organisation membership of the organisations the
  App is installed on, and nothing more: no repository, no write, and no way to
  claim (a claim needs a signed-in owner).
- **Its key.** Generate a private key on the App's page. GitHub downloads a
  PKCS#1 PEM; the Worker takes a base64 PKCS#8 document in DER form, so convert it:
  `openssl pkcs8 -topk8 -nocrypt -in app.pem -outform DER | base64 -w0`
  (`base64 | tr -d '\n'` on macOS). `scripts/go-live.sh` does this for you from the
  `.pem`, and keeps the converted value; delete the `.pem` afterwards.
- **Its secrets**: `GITHUB_APP_ID` (the App's numeric id) and
  `GITHUB_APP_PRIVATE_KEY`, deployed from the GitHub environment secrets
  `REGISTRY_GITHUB_APP_ID` and `REGISTRY_GITHUB_APP_PRIVATE_KEY` (see "Secrets":
  create them **before** the first deploy of this code).
- **Its install link**: set `GITHUB_APP_SLUG` (the App's URL name, letters,
  digits and `-`) under `[env.<name>.vars]` in `bynk.toml`; a refusal then says
  `https://github.com/apps/<slug>/installations/new`. Unset, it says to find the
  App by its name.
- **How it is used.** A claim signs a short-lived RS256 JWT with the key (`iss`
  the App id, ten minutes at most), asks GitHub for the organisation's
  installation, mints an installation token for it, reads the person's
  membership, and drops the token: nothing GitHub-shaped is stored or logged.
  The key never leaves the signing step as text. A re-check (the freshness
  check, `verify` and the sweep) asks by id instead: the account's login
  (`GET /user/<id>`), the installation (`GET /app/installations/<id>`, and, if
  that is a `404`, `GET /orgs/<login>/installation` for a reinstall), an
  installation token, and the registry owner's membership by organisation id (and
  a person's who runs `verify`), at most seven requests.
  `scripts/check-claims.sh` runs it all against a fake App that verifies the
  signature with `openssl`.

## Trusted publishing

A GitHub Actions job can publish with **no stored secret**. It asks GitHub for
an OIDC token for this registry, exchanges it here for a publish token that
lasts 15 minutes, and runs `bynk publish`. An organisation's owner says which
repository, which workflow file and, optionally, which GitHub environment may:

```bash
curl -X POST https://<registry>/_/account/orgs/acme/trusted -H "authorization: Bearer $ACCOUNT" \
  -H 'content-type: application/json' \
  -d '{"repository":"acme/money","workflow":".github/workflows/release.yml","environment":"release","can":["publish"]}'
```

The repository is stored by **GitHub's numeric id**, which is what an exchange
matches, so a repository renamed, deleted and recreated, or transferred, doesn't
inherit the trust. A repository GitHub doesn't have is `400`; GitHub failing
to answer is `502 github`, and nothing is registered (see "When GitHub fails"). `DELETE /_/account/orgs/<org>/trusted/<id>` removes one (the
publish tokens it already minted run out within 15 minutes); the organisation's
view lists them. When several publishers match a job, one bound to its
environment is used before one that takes any. Each OIDC token is exchanged
once: its `jti` is remembered for a day.

The workflow side:

```yaml
jobs:
  release:
    environment: release            # recommended: a protected environment
    permissions:
      id-token: write
      contents: read
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - name: Publish
        run: |
          oidc=$(curl -sS -H "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" \
            "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=bynk-registry" | jq -r .value)
          token=$(curl -sS -X POST https://<registry>/_/account/trusted/exchange \
            -H "authorization: Bearer $oidc" -H 'content-type: application/json' \
            -d '{"org":"acme"}' | jq -r .token)
          BYNK_REGISTRY_<NAME>_TOKEN="$token" bynk publish
```

An exchange is refused (`403 not_trusted`) unless a trusted publisher of the
organisation matches the token's `repository_id`, the workflow file in its
`job_workflow_ref`, and its `environment` (when one is registered); a token for
another audience, or an expired one, is `401`; a blocked organisation is `403
blocked`. **Use a protected environment** (required reviewers, restricted
branches): it is what keeps an arbitrary branch of the repository from
publishing through the release workflow.

`REGISTRY_OIDC_TRUST` (optional) points the `Workload` actor at another issuer —
JSON `{"issuer", "jwks"}` — for tests and staging. **Leave it unset in
production**, where GitHub's own issuer applies.

## Limits

Cloudflare's rate limiting (`src/registry/store/limits.bynk`) counts, per
Cloudflare location and approximately:

| Limit | Per | Applies to |
|---|---|---|
| 60 a minute | publish token (by its sha256) | `PUT`, yank and unyank |
| 600 a minute | IP (`CF-Connecting-IP`) | the same: a flood guard only, since GitHub-hosted runners share addresses |
| 60 a minute | IP | the account API (sign-in, polling, organisations, tokens, registering trusted publishers) and the operator routes |
| 10 a minute | repository (the token's `repository_id`) | the trusted-publishing exchange |
| 10 an hour | signed-in person (their GitHub id) | **GitHub checks**: a claim or a bind that reaches GitHub, naming a team, and a team member's mint (`GitHubCheckLimit`): `429 rate_limited` |
| 600 an hour | the whole registry | the same, shared (`GitHubBudget`): `429 busy`, before GitHub's own limit would turn every claim into a `502` |
| 20 names | person (their GitHub id), raised by an operator | **owned names** (`ClaimLimit`): a claim, an adoption, a transfer or an operator's claim past it is `429 claim_limit`, refused before GitHub is asked (see "The claim limit") |
| 3 teams | organisation | the teams it may name (`TeamLimit`): `409 teams_full` |
| 100 organisations | a call | `GET /_/account/orgs` lists at most 100, by name, and says `truncated`; it reads at most 101 index entries |
| 1000 names | person | the owner index (`Owned`), the most a claim limit can be: a write past it is `429 claim_limit` (the rebuild skips it) |
| 5 people a tick | organisation, in the daily sweep | the people who minted through a team asked about per tick (`TeamMinterBatch`); each, and the opening of GitHub, spends the shared budget |
| 10 organisations a tick | the daily sweep | a bounded batch (`SweepBatch`), one tick an hour; each check spends the shared budget, and a tick that finds it spent defers the rest |

The two GitHub-check limits are **exact counters in an agent** (`GitHubChecks`:
a window of one hour, per person, and one shared key), not Cloudflare limiters,
which count over 10 or 60 seconds only and each need a namespace id in
`bynk.deploy.lock`. A claim or bind spends one check once it has passed the
refusals that need no GitHub answer (a name held, reserved or unmappable, a
bind of someone else's organisation), whether GitHub then answers or not; the
person's limit is asked first, so one person can't spend the registry's budget
beyond their ten. A refused check asks GitHub nothing. So does `verify`, and so
does the lazy re-check before management of a binding older than a day (the
person's own); the sweep and an operator's `bind` or `owner` spend the shared
budget alone, since no person asked.

Past one of the others, a request is `429 rate_limited`. The account and operator limit is
the router's (`@rateLimit(AccountLimit, key: clientIp)`): it is asked before the
body is read or the token checked, and its `429` also carries `Retry-After`, the
limiter's period in seconds. Off Cloudflare's edge (under `bynk dev`), a request
with no `CF-Connecting-IP` counts as the single client `unknown`. Reads aren't limited by the service.
The edge serves most of them from its cache (see "Reading"), and read abuse is a
matter for Cloudflare's WAF.
The limits are in the source, so changing one is a release; `bynk deploy`
allocates each limiter's namespace id into `bynk.deploy.lock`.

Each organisation has a **storage quota**: the bytes of its uploads, 1 GiB
unless `REGISTRY_QUOTAS` raises it. An upload past it is `413 quota_exceeded`,
naming the usage. A retry of a tree already published passes whatever the
usage. The count is kept in an `OrgUsage` agent, checked before an archive is
stored and added after the line commits, so concurrent publishes to different
packages can overshoot it by one upload each.

## Takedowns

A legal takedown or confirmed malware is the only reason a version leaves the
registry (track D8). Yanking never deletes; a **withdrawal** does, and it is
final. An operator token that can `withdraw` does it:

```bash
curl -X POST https://<registry>/_/operator/withdraw/acme/money/1.4.2 -H "authorization: Bearer $WITHDRAW" \
  -H 'content-type: application/json' -d '{"reason":"Removed after a confirmed malware report"}'
#   200 — {"package", "version", "reason", "archive": "deleted", "edge": "purged", "catalogue": "rebuilt"}
```

It:

- marks the line `yanked`, with the reason as its unsigned `withdrawn`. Nothing
  is re-signed;
- deletes the archive from the store and the backup;
- purges `/_/dl/sha256/<hex>`, the package's index file and its publish records
  (`/_/meta/<org>/<package>`, which carry the withdrawal's time) from the edge, in
  one purge. A content address has a fixed length, so the purge names no other
  archive. A shared archive stays, so then only the index file is purged;
- gives the organisation its bytes back on the quota;
- rebuilds the catalogue's document (see "Catalogue"), so the package is no
  longer offered as live, and adds its prefix to the purge above. This comes
  last and alone: the archive is already gone from the origin when the sync
  begins, and a sync that fails is `"catalogue": "stale"`, never a refused
  takedown;
- logs who (the token's sha256), when, what, why, and what became of the
  archive, of the edge's copy and of the catalogue.

Every client then fails on the version as `bynk.registry.withdrawn`, quoting
the reason and pointing at `bynk update`. The version can't come back: a `PUT`
of it, even the same tree, is `410 withdrawn`, and an un-yank `409 withdrawn`.
**What it can't do:** reach a tree already in a user's store (`$BYNK_HOME`),
which keeps building, or a copy of the backup outside the account. Apply the
takedown to such a copy by hand. Nor can it reach a downstream cache that kept
the archive under `immutable`: a corporate proxy, a mirror or a browser. A
client reads `withdrawn` from the index before it fetches, so such a copy only
matters to someone who fetches by digest and ignores the index.

The reason is what every client prints: one line, at most 500 characters,
written for the people whose builds stop (`400 invalid_reason` otherwise). Check
the `org/package/version` before sending: there is no undo, and a wrong
takedown is recovered as the protocol says, with a new version.

**`"edge"`** is `purged`, `kept` (another live version shares the archive, so
it is still served), or `purge_failed`. Cloudflare refuses purges past its rate
limit (about 25 in a burst, recovered within a minute). A `purge_failed`
takedown has done everything else, but the edge may serve the archive until it
is purged, so it counts as interrupted.

**The catalogue's step comes after the archive is deleted from the store and
the backup, and before the purge.** The purge is one call that names the
archive, the index file and the catalogue's prefix, so it can only be made once
the document is rebuilt. The edge may therefore keep serving the archive for as
long as the sync takes: one list call when nothing changed, and when something
did, a read of each row and a write (milliseconds at today's size, seconds
as the catalogue nears its 1,000-row ceiling). A sync that faults,
is busy or loses its races returns at once as `stale`, and the purge runs
whatever the sync returned; it is only a sync that is merely slow that delays
it.

**`"catalogue"`** is `rebuilt` (the document was built from rows that include
the takedown), `stale` (it wasn't: the sync faulted, was busy or lost its
races, or the package's row couldn't be written; the minute tick repairs the
document, and a repeat of the takedown runs the sync and the purge again, as it
does for `purge_failed`), or `none` (the catalogue hasn't been backfilled, so no
document is served and there is nothing to rebuild; also what a takedown logged
before the catalogue existed says, which a repeat counts as done).

A repeat is `409 withdrawn`, unless it finishes an interrupted takedown, which
answers `200` with `"archive": "finished"`. Finishing deletes what's left,
refunds the quota if the first attempt didn't, logs the takedown if it wasn't
logged, purges the edge unless a takedown is logged as having purged that
archive, and runs the catalogue's sync again if the newest record of the
takedown says `stale`. **Run it again whenever a takedown didn't answer `200`, or
answered `"edge": "purge_failed"` or `"catalogue": "stale"`,** until it answers
`409`, or `"edge": "purged"` and `"catalogue"` isn't `stale`.

```bash
curl https://<registry>/_/operator/takedowns -H "authorization: Bearer $WITHDRAW"
#   {"takedowns": [{"at", "tokenId", "package", "version", "checksum", "reason", "archive", "edge", "catalogue"}, …]}, newest first
```

The log is for operators only; the public sees the reason on the index line.
The export copies it to `agents/takedowns.json`.

**The purge comes only from the Worker's `fetch`.** It is made by the
operator route's own request, never from the export's cron, an agent or a queue
consumer, and the compiler refuses one from any of those (ADR 0613 D). A cron
run's purge reports success and clears nothing from the cache that requests
are served from.

## Export and restore

An hourly cron (`17 * * * *`, `src/registry/store/export.bynk`) copies
everything to a second bucket, the `Backup` capability's. A pass starts a day
after the last one began, and each tick does one step: a page of the store
bucket (up to 1000 objects), or a batch of 200 organisations. A pass copies:

- every object in the store bucket: `config.json`, the index files, the archives
  and the publish records (`_/meta/`), **except the catalogue's derived objects** (under `_/catalogue/`
  and `_/served/`), which a restore rebuilds. A copy records its source's etag
  in its metadata, so an unchanged object isn't copied again. The pass writes
  those derived objects too, but from their authorities rather than into the
  backup: each package's catalogue row again from its lines, and each
  organisation's blocked marker again from its state, so a missing or stale
  row or marker is repaired within a day (see "Catalogue");
- `agents/packages/<org>/<package>.json`: each package's lines as its
  `PackageIndex` holds them (the authority the index file projects);
- `agents/orgs/<org>.json`: each organisation's owner, members, block,
  trusted publishers, `teams` (an export from before teams has none) and `github`
  binding (an organisation exported before
  bindings has none and reads as unbound), found through the `Directory` agent that every claim
  writes to. Token digests aren't exported: tokens are short-lived;
- `agents/takedowns.json`: the takedown log. A pass ends by deleting every
  archive the log names from the backup, in case a tick copied one back while a
  takedown ran.

`GET /_/status/export` reports the pass in progress and the last one finished
(times and counts only), for an operator or an uptime monitor.

**Restoring packages.** Copy the backup's objects (everything but `agents/`)
into an empty store bucket, as `seed/seed.sh --restore` does from a directory
(`--restore` is what lets `_/meta/` through: a plain seed refuses it). Each
`PackageIndex` adopts its index file, and its publish records from `_/meta/`, on
its first call, so the packages come back with no agent state and keep their
precise times and publishers. Without `_/meta/` a restore would turn every time
into an approximate one with no publisher. Compare `agents/packages/` with the index files to
check nothing was lost between the last write and the export. **End the restore
with the catalogue's backfill** (see "Catalogue"), after the organisations are
restored too: the backup holds no rows, and the catalogue is `404` until it
runs.

**Restoring organisations.** `PUT` each `agents/orgs/<org>.json`, as it is,
with an operator token that can `operate`:

```bash
curl -X PUT https://<registry>/_/operator/orgs/acme -H "authorization: Bearer $OPERATE" \
  -H 'content-type: application/json' --data-binary @agents/orgs/acme.json
#   201 — restored; 200 — already restored to this very state (a repeat finishes an interrupted restore);
#   409 claimed — the name is held otherwise, or its GitHub account already holds another bound name, and a restore never overwrites
#   400 bad_request — the export binds a personal name to anyone but its owner
```

It restores the owner, members, block, trusted publishers, teams and binding (with
its `verifiedAt` as it was), lists the name for the next export, and rebuilds the owner's and members' entries in the
list of their organisations (below). Members mint new publish tokens: none were
exported.

**The backup is never pruned.** An object deleted from the store stays in the
backup, and a restore brings back everything the backup has ever held.
Archives and index files are never deleted in normal operation. A takedown
deletes an archive from both buckets (see "Takedowns").

The backup bucket is in the same account: it protects against bugs and
mistakes, not against losing the account. Copy it elsewhere as well (for
example with `rclone`, from R2's S3-compatible API).

## Deploying

Only `.github/workflows/deploy-registry.yml` deploys the service, run by hand
from `main` with one of **this repository's** release tags (Actions, "Deploy
registry", Run workflow). A release is a tag on `main` with a published GitHub
release, and it carries no assets:

```bash
gh release create v0.1.0 --target main --title v0.1.0 --notes "…"
```

1. **The guard** (`scripts/deploy-guard.sh`, taken from `main`):
   - refuses a dispatch from any branch but `main`;
   - refuses anything but a `v<semver>` tag with a published GitHub release on
     `main`. A release candidate (`vX.Y.Z-rc.N`) may go to staging, never to
     production;
   - reads the `bynk-toolchain` that the tag's commit pins, and refuses it
     unless it names a published, final `bynk` release;
   - **pins what it checked**: the commit the tag names, that toolchain, and the
     digests its `SHA256SUMS` lists for the toolchain archive and admission
     module.
2. **Staging** (GitHub environment `registry-staging`): checks out the pinned
   commit (not the tag, which could have moved), and installs the pinned
   toolchain's `bynk` and admission module only if they match the pinned
   digests. Nothing
   is built from source. Then it runs:
   - `bynk deploy --env staging`;
   - a full `bynk registry conformance` run;
   - **the edge cache, with anonymous reads:** a repeated fetch of the archive
     conformance just published must be `cf-cache-status: HIT`. Then a takedown
     of that version must answer `"edge": "purged"` and `"catalogue":
     "rebuilt"`, and the next fetch must be the origin's `404`. The same for
     `/_/catalogue.json`: a repeated anonymous read is a `HIT`, and the first
     read after the takedown is not, and no longer lists the package as live.
     A catalogue that was never backfilled (`GET /_/status/catalogue` has no
     `generated` time) is **skipped, with a warning naming the backfill**: the
     first deploy of the catalogue can't have been backfilled before this step
     runs. Once it has been, the document must be served and pass, and a `404`
     or a stale one fails the step. Conformance can't show this: it checks what is served, never whether the
     edge served it, and `bynk dev` has no cache;
   - a trusted-publishing exchange with the workflow's own OIDC token.
3. **Production** (environment `registry-production`, with required reviewers:
   the approval) does the same with `--env production`, then runs the
   conformance read checks.

**Rollback** is running the workflow with the previous tag, **unless the release
changed stored state or the routes**. An agent that meets a record a newer build
wrote faults (`NewerSchema`) and leaves it alone, so an older tag can't serve the
organisations, tokens or packages touched since. `bynk.schema.lock` tells: if an
agent's latest version differs between the two tags, fix forward with a new release.
v0.2.0 is such a release (`runbooks/v0.2.0.md`).

**What keeps this honest** (set up on this repository with the environments, in R6, bynk-lang/bynk#2413):

- **Both environments allow deployments from `main` only** (a deployment
  branch rule). A dispatch runs the workflow file *of the branch it names*, so
  an edited copy on another branch could skip the guard; the environments'
  rule is what keeps it from their secrets. The guard's own branch check is a
  second line, not the first.
- **Release tags are protected** (a tag ruleset on `v*`: no moving or deleting)
  and **releases are immutable** (the repository setting), so a tag and its
  assets can't change after they're published. The guard's pins catch a change
  between the check and the deploy (for example, while production waits for
  approval); protection and immutability stop one before the check.

**Each environment holds** (nothing of this is in git):

| Kind | Name | What |
|---|---|---|
| secret | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` | The account `bynk deploy` deploys into |
| secret | `REGISTRY_SIGNING_KEY`, `REGISTRY_SIGNING_PUBLIC` | That environment's online delegate (see "Secrets") |
| secret | `REGISTRY_TOKENS`, `REGISTRY_QUOTAS` | Operator tokens and raised quotas (optional) |
| secret | `REGISTRY_GITHUB_CLIENT_ID`, `REGISTRY_GITHUB_API_TOKEN` | The environment's GitHub OAuth app, and its API token; deployed as `GITHUB_CLIENT_ID` and `GITHUB_API_TOKEN` |
| secret | `REGISTRY_GITHUB_CLIENT_SECRET` | The same OAuth app's client secret, for web sign-in (optional until it is enabled); deployed as `GITHUB_CLIENT_SECRET` |
| secret | `REGISTRY_GITHUB_APP_ID`, `REGISTRY_GITHUB_APP_PRIVATE_KEY` | The environment's GitHub App (see "The GitHub App"), for organisation claims: its id, and its private key as base64 PKCS#8 DER (not the PEM; see "Secrets" for the conversion); deployed as `GITHUB_APP_ID` and `GITHUB_APP_PRIVATE_KEY`. **Create both before the first deploy of this code**: `bynk deploy` sets a secret only if absent and takes an empty one as real, so a deploy with them missing sets them empty, and organisation claims answer `503 github_app_unavailable` until `--force` or `wrangler secret put` replaces them |
| secret | `REGISTRY_WEB_SESSION_KEY`, `REGISTRY_LOGIN_STATE_KEY` | The web sign-in's two HMAC keys, generated once by `go-live.sh`; deployed as `WEB_SESSION_KEY` and `LOGIN_STATE_KEY` |
| secret | `REGISTRY_CONFORMANCE_TOKEN`, `REGISTRY_NARROW_TOKEN` | Staging only: publish tokens for the conformance organisation, and a narrow one for another |
| secret | `REGISTRY_WITHDRAW_TOKEN` | Staging only: an operator token that can `withdraw` and nothing else, listed in staging's `REGISTRY_TOKENS`, for the purge check. Never production's |
| variable | `REGISTRY_URL` | The environment's registry origin |
| variable | `REGISTRY_ROOT_KEY` | The registry's root public key, `ed25519:…` |
| variable | `REGISTRY_CONFORMANCE_ORG` | Staging only: the organisation conformance publishes throwaway packages to, with this repository's `deploy-registry.yml` (environment `registry-staging`) registered as its trusted publisher |
| variable | `REGISTRY_PROBE_PACKAGE` | Production only: a published package the read checks verify |

`REGISTRY_OIDC_TRUST` is never set by the workflow: both environments trust
GitHub's own issuer.

**The first deploy of each environment is local**, as part of going live (R6):
`bynk deploy --env staging` and `--env production` allocate the buckets' names
and the rate limiters' namespace ids into `bynk.deploy.lock`. That file holds
no account ids or secrets, and is committed; the workflow refuses a limiter it
doesn't list, and says so first (`scripts/check-deploy-lock.sh`).

**A lost lock is regenerated the same way:** run `bynk deploy --env <name>
--secrets-file <its secrets>` locally once and commit `bynk.deploy.lock`.
Buckets and Durable Objects are found by name, and a limiter's namespace id is
derived from the environment, the Worker and the binding, so nothing is
recreated; at worst a limiter's counters start again.

`scripts/go-live.sh` is that first deploy, end to end, for one environment:

```bash
scripts/go-live.sh staging --plan   # up to the deploy plan; changes nothing remote
scripts/go-live.sh staging          # then: scripts/go-live.sh production
```

**After the first deploy that keeps what a package says of itself (#32), run the
same backfill again** on each environment (`scripts/go-live.sh <env> --only
rebuild`): it reads the versions already published. Until then they have no
description, and nothing else changes. `PackageIndex` has a new state version, so
there is no rollback past that deploy: fix forward.

**After the first deploy of the catalogue (#30), backfill it** on each
environment, with an `operate` token (see "Catalogue", "Backfilling"): until
then `GET /_/catalogue.json` is `404`, the staging deploy's catalogue check is
skipped with a warning, and a takedown answers `"catalogue": "none"`. The route
exists only once the new code is live, so in each environment the backfill comes
straight after the deploy. `scripts/go-live.sh <env> --only rebuild` runs it to the
end, and the people's index rebuild (see "Accounts") with it; repeating it changes
nothing. Backfill staging, deploy staging again so its catalogue check runs (a
final release does, before it asks for production's approval), then approve
production and backfill it.

It asks for a few settings once (the Cloudflare account, the hostname, the
OAuth app's client id), then generates the keys, the registry directory and
every token into `~/.bynk-registry/<env>` (mode 0700), and reuses them on every
later run. Nothing is typed or pasted twice: the Worker's secrets
(`bynk deploy --force`, so a rerun replaces a bad one) and the GitHub
environment's secrets and variables are both written from those files. Each is
then checked: the seeded `config.json` read back, the operator token accepted
by the live Worker (a `REGISTRY_TOKENS` that doesn't parse is silently empty,
so this is the check that catches it), the organisation claimed, staging's
trusted publisher registered, conformance run, and the GitHub environment read
back. Every phase can be rerun alone (`--only verify,orgs`). It
reads the live registry's root key before anything else, and stops if this machine's
keys or tokens are missing or belong to another registry, so a lost
`~/.bynk-registry/<env>` is never quietly replaced. Restore it from its backup; for
staging alone, `--replace-root` gives the registry a new identity instead (then run
`--only keys,tokens,deploy,seed,verify,github` so that every copy of the keys agrees). It never commits,
releases or dispatches; it ends by saying what to do next.

## Seeding

The bucket starts as a registry built offline with the `bynk registry` tooling:
at least its `config.json`, with `"dl": "_/dl"` and `"api": "_/api"`, so clients find the archives and the publish API under `/_/`.
Production's id is `bynk`, exactly: the client pins the first-party registry and
expects `"id": "bynk"` in its `config.json`, and refuses id `bynk` from any
other registry. So staging's id is anything else (`go-live.sh` defaults it to
`bynk-lang-staging`). The id is bound into every signed line and fixed at
`init`: a wrong one means a new root key and every line re-signed, so
`go-live.sh` (through `scripts/registry-id.sh`) refuses production with any
other id, and staging with `bynk`, including for a registry directory that
already exists under `~/.bynk-registry/<env>`. The root key stays offline; a
delegate signs:

```bash
bynk registry init ./reg --id bynk --key-out ~/secrets/root.key
bynk registry delegate ./reg --key ~/secrets/root.key --delegate-out ~/secrets/online.key
# before the first `add` (it writes archives where config.json points):
# set "dl": "_/dl" and "api": "_/api" in ./reg/config.json
bynk registry add ./reg ./packages/hello --key ~/secrets/online.key
seed/seed.sh ./reg --bucket <bucket-name>
```

`seed.sh` copies every file (skipping dot-directories) to an object keyed by
its relative path. It carries no keys: the directory arrives signed. It refuses
a directory holding a file under `_/catalogue/`, `_/served/` or `_/meta/`,
before it writes anything (`--restore`, for a directory read from the registry's
own backup, lets `_/meta/` through and nothing else: an object there is
believed, so never use it on a directory anyone else supplied): those are the service's own objects (the catalogue's
rows, markers and document, and the publish records), nothing can seed one, and
`_/dl/` is a registry directory's own and is copied. **A seeded package has no
catalogue row until an operator runs the backfill** (`POST
/_/operator/catalogue/backfill`, see "Catalogue"), which `seed.sh` says when it
finishes.
`WRANGLER` may name the command to run (`npx -y wrangler@4`).

**Moving an existing registry to `/_/` (#49).** The deploy that moved every
route under `/_/` and a `config.json` saying `"dl": "_/dl"` and
`"api": "_/api"` must ship together, staging first: the clients resolve both
against `config.json`'s own URL, and need no change. The upgrade does not move
an archive stored under `dl/` by an older deploy: the service serves it at
neither `/dl/` nor `/_/dl/`, and the read checks fail on a registry whose
probe package is still there. `go-live.sh` adds that package for production
(`bynk-probe/hello`, with `registry add`), so **production has an archive under
`dl/` if `go-live.sh` has run for it**; staging's archives are the conformance
publishes of earlier deploys, held only in its bucket, and each deploy
publishes fresh ones. Staging goes first, then production, each in this
order:

1. **Locally** (production), in its registry directory
   (`~/.bynk-registry/production/registry`): `mkdir -p _ && mv dl _/dl`, so that no
   archive is left under `dl/` (`go-live.sh` refuses a directory that still has
   one), then `go-live.sh production --only keys`, which sets `"dl": "_/dl"` and
   `"api": "_/api"` in the local `config.json`. Nothing remote changes.
2. **The archive goes with the seed** (production): the next step uploads
   `bynk-probe/hello` 0.1.0's archive to its new key, `_/dl/sha256/<hex>`, and
   leaves the old object. `seed.sh` writes `config.json` last, so it never points
   at an archive that isn't there.
3. **Switch `config.json` and deploy together**: `go-live.sh <env> --only seed`
   (uploads the archive, then the new `config.json`) in the same
   window as the deploy workflow: the workflow's production read check (`--read-only --package …`) runs right
   after the deploy, against the live `config.json`, and fetches that archive.
   `config.json` is cached for 60 seconds at the edge. Staging has no archive
   to copy (each deploy publishes its own): switch and deploy, and its
   conformance runs as usual.
4. **Purge the edge's copies of both URLs**, `/dl/sha256/<hex>` and
   `/_/dl/sha256/<hex>` (Cloudflare's purge by URL, or the zone's cache once):
   an archive is held for a year (`immutable`), and a copy at the old URL would
   outlive a later takedown, which purges only the new path.
5. **Delete every old object under `dl/sha256/`**, in the store and the backup
   bucket (the backup is never pruned). Left in place, they are a problem as
   soon as someone claims the organisation `dl` and publishes a package named
   `sha256`: the bucket would hold the file `dl/sha256` beside the keys
   `dl/sha256/<hex>`, which an export or a restore into a filesystem can't hold.
6. **Check**: `go-live.sh <env> --only verify,conformance`, and `bynk add` of
   `bynk-probe/hello` from the new `config.json`.

`scripts/check-upgrade.sh` proves the behaviour above: the older tree's archive
is served at neither path after the upgrade.

## Running it locally

```bash
BYNK=$(command -v bynk) scripts/check-read-path.sh
BYNK=$(command -v bynk) scripts/check-publish.sh
BYNK=$(command -v bynk) scripts/check-publication.sh
BYNK=$(command -v bynk) scripts/check-accounts.sh
BYNK=$(command -v bynk) scripts/check-trusted.sh
BYNK=$(command -v bynk) scripts/check-limits.sh
BYNK=$(command -v bynk) scripts/check-export.sh
BYNK=$(command -v bynk) scripts/check-withdraw.sh
```

builds a fixture registry (`conformance-fixture/hello`, two versions, one
yanked), seeds `bynk dev`'s local bucket, serves the service, and runs
`bynk registry conformance --read-only` against it, then checks the caching
headers each read path sends. To explore by hand, run
`bynk dev . -- --persist-to <dir>` and seed with
`seed/seed.sh <reg> --bucket registry-store-store --local --persist-to <dir>`.

`check-publish.sh` builds an empty registry with a delegate and an `api`,
serves it with two tokens, and runs the full `bynk registry conformance`; then
publishes, yanks and resolves a package with the real client; then restarts the
service with a key that isn't a delegate and checks it refuses to sign.
`BYNK_HOLD=1` leaves the service up after it starts, for exploring by hand.

`check-publication.sh` publishes a dependency's versions, yanks one and
withdraws another. It then uploads packages whose dependencies don't resolve
and checks each refusal, and checks that a yanked version in range and a
same-tree retry are accepted.

`check-accounts.sh` serves the same empty registry with `scripts/fake-github.py`
standing in for GitHub. It signs two people in through the device flow, has an
operator claim organisations (and a person's claim of any name but their own login's refused), has people claim their own logins, bound by id
(and checks each refusal: a stale login, an unmappable or reserved one, a name
held, GitHub failing or answering about another account, a deleted account, a
second name for one account, each leaving nothing behind), adds a member, mints
publish tokens, runs the full conformance with an account-minted token, and
checks that revoked tokens, blocked names, reserved names and signed-out
sessions are refused. The fake GitHub answers `GET /user/<id>`, and a script
bends it (`POST /_fake/rename`, `outage`, `gone`, `mismatch`, `next`).

`check-withdraw.sh` publishes two versions and exports them, takes one down
with a `withdraw` token (its purge is `bynk dev`'s no-op, so the refused purge
and its retry are unit tests), and checks the read checks (`read.withdrawn`), a fresh
client failing as `bynk.registry.withdrawn`, a stored tree still building, the
`410` and `409`, the backup without the archive, and the log; then exports an
organisation (bound to its owner's GitHub account) and restores it, from those exported bytes, into a fresh registry, keeping the binding.

R2, `bynk.crypto`, rate limiting and the edge cache are experimental in the
standard library, so `bynk.toml` opts in under `[unstable] allow`; this service
is the workload they graduate on.
