# A catalogue of packages (#30), fed by publish records (#31)

**Status: Settled** · Decided (13 December 2026) · Lane D30 · Refs #30, #31 (feeds #32, #36)

The maintainer answered every open question on 13 December 2026, accepting each recommendation, and adopted #49 (everything the service adds lives under `/_/`). This document now records those decisions, with a one-line reason for each at the end; the slice plan stands. The README stays the specification: the changes it will need are listed in section 9.

## 1. What the code shows

- **Packages can't be enumerated from outside.** `Directory` lists organisations only, and agents can't be listed. The only enumeration is a bucket listing (`Store.list`, as the export does), which returns each object's key and etag, up to 1,000 a page.
- **A purge comes only from a service handler.** The compiler refuses one from an agent, a cron or a queue (README, "Takedowns"). So whatever rebuilds the catalogue for a yank, takedown or block must run in that route's handler, after the agent call.
- **An R2 write that fails faults, and a fault can't be caught (ADR 0444).** `R2.put` returns the object, `putWith` an `Option` that is `None` only when its *condition* fails, and `IndexFiles.write` ignores the result. But a failed *call* can be handled as a value: `Agent(key).op.outcome(args)` returns `CallOutcome` (`Handled | Faulted | Unreachable`), legal between agents of one context (ADR 0944, v0.682; unit stubs `stub Agent.op(...) faulted`, ADR 0963). So "logged and swallowed" is built by putting each bucket write that must not fail its caller behind a small agent and calling it with `.outcome`: Decision 1.
- **`Tokens.check` returns only a denial.** `PublishToken.check` returns an enum, and `Grant` holds no minter. A trusted token is minted as `Operator` (`mintedBy 0`, the repository only in the free-text `note`), and token listings are pruned. A member can write any `note` they like, so **the note must never be parsed to attribute a publish**.
- **An added `store` field is additive.** The lock records `Organisation` shape 2 as `additive = true`, and ADR 0124 calls additive `store` evolution a safe deploy. `migrate from` is for non-additive changes (ADR 0552).

## 2. Decided by the maintainer (13 December)

Storage is option B: per-package rows written by `PackageIndex` in the same call as the index file, assembled into `/_/catalogue.json`, `@cache(maxAge: 60.seconds, scope: public)`, `by Visitor`, the same bytes for everyone. Rows live under `_/catalogue/<org>/<package>`. A failed row write is logged and swallowed, and the index file is the authority. A yank, un-yank, takedown, block or unblock reaches the catalogue within the 60-second bound (rebuild and purge); a publish may lag; the hourly pass is only a repair. The publisher is public at organisation level only ("trusted publisher: <repo>", "member of <org>", "operator"), captured at publish time, never a token digest, never in the index file or `config.json`. #32 is blocked on `bynk-registry-core`; its fields are limited on receipt, and no publish is refused for them.

## 3. Keys

Per #49 everything the service adds lives under `/_/` in URLs and `_/` in bucket keys; no `Org` can be `_` (`[a-z][a-z0-9-]*`), so these can't collide with `<org>/<package>` or `config.json`. This design builds on #49's merged paths (archives at `_/dl/sha256/<hex>`): S1 does not start before it lands, and every key below is built by `registry.paths`.

| Key | What | Written by |
|---|---|---|
| `_/catalogue/<org>/<package>` | one row | `PackageIndex`, in the same call as the index file |
| `_/catalogue/_blocked/<org>` | marker: the organisation is blocked | the `Organisation` agent, inside the call that changes `blocked` (as rows are written inside `PackageIndex`), so markers follow the agent's order |
| `_/catalogue/_ready` | marker: the rows have been backfilled | the backfill |
| `_/served/catalogue.json` (and `catalogue.<n>.json`) | the assembled document | `Catalogue.sync` |
| `_/meta/<org>/<package>` | per-version publish record (#31, section 8): **data, not derived** | `PackageIndex`, in the same call as the line |

The served document sits outside `_/catalogue/`, so rewriting it never changes the listing that decides whether it is current. `registry.paths` gains `catalogueRowKey(org, package)` and the other keys, each built through `isOrg` and `isPackage` like `indexKey`; no handler builds a key by hand.

## 4. The row and the document, version 1

A row (stored) and its entry in the document are the same fields; the row also carries `"row": 1`.

```json
{"row":1,"name":"acme/money","latest":"1.4.2","versions":7,"yanked":2,"withdrawn":1,"allYanked":false}
```

```json
{"version":1,"generated":1796000000000,"count":2,"next":null,
 "packages":[{"name":"acme/money","latest":"1.4.2","versions":7,"yanked":2,"withdrawn":1,"allYanked":false}, …]}
```

- `name` comes from the key, never from a line. `latest` is the highest non-yanked version by the semver order `registry.ranges` already has in the sense of "the highest release, else the highest pre-release" (so `2.0.0-beta.1` is never `latest` while any release is live), or `null`. `yanked` counts every yanked version, withdrawn ones included (a withdrawal is yanked too); `allYanked` is `yanked == versions`. Times are epoch milliseconds as an `Int`, as `SignedIn.expiresAt` is.
- **Extension.** Only additive, optional fields, which readers ignore if unknown: `published` (`{"at", "approximate"?, "by"?}` for the latest version, #31), then `description`, `license` and `repository` (#32, length-limited on receipt). The document's `version` and a row's `row` change only for a removal or a retype. The assembler decodes leniently, drops fields it doesn't know and skips, with a warning, a row whose `row` is newer than it understands. A row written by older code simply lacks the new fields.
- Entries are sorted by `name`, so the same rows give the same bytes. `next` is `null` or `"/_/catalogue.2.json"` (section 7).
- The document is a first-party extra, not the protocol. `bynk` doesn't read it, and mirrors and `bynk registry` directories won't have it.

## 5. Writing rows, assembling, and the 60-second bound

**Rows.** After each change to its lines (`append`, `setYanked`, `withdraw`, and a retry, which also repairs), `PackageIndex` writes the row by calling a stateless `CatalogueWriter(name)` agent's `row` operation with `.outcome(...)`, as the *last* effect of the call. `Handled` is success; `Faulted` or `Unreachable` is logged (`Logger.warn`) and ignored, so the publish answers as it would have. The same writer's `marker` operation writes the `_blocked/<org>` marker for `Organisation`. A pure `catalogueRow(name, lines)` builds the row, so it is unit-tested without a bucket.

**Assembly (`Catalogue.sync`).** List `_/catalogue/` (key and etag only), digest the sorted `key:etag` pairs, and compare with the `rows-digest` in the served object's metadata. Equal: nothing to do, which is one list call. Different: read the rows and the blocked markers, apply the policy (section 6), write the document with `putWith` and `EtagMatches(previous etag)` (`Absent` for the first), so a racing sync can't overwrite a newer one, and retry the whole sync up to three times. It refuses to write until `_/catalogue/_ready` exists, so a half-backfilled catalogue is never served as complete: `GET /_/catalogue.json` is `404` until then.

**Triggers.**

| Change | Where | Does |
|---|---|---|
| yank, un-yank | `api` handlers | `Catalogue("main").sync` with `.outcome`, then the existing purge, which gains `"/_/meta/<org>/<package>"` and, when `sync` was `Handled`, `"/_/catalogue."`: one purge call, as today. A failed `sync` costs the catalogue only |
| takedown (and its repeat) | `Takedown.withdraw` | index change, archive delete, quota refund, log, **then** `sync`, then the one existing purge, which gains `"/_/catalogue."` and the `_/meta` path. The catalogue fails last and alone: a malware takedown never waits on it |
| block, unblock, claim with `block`, organisation restore | account and operator handlers | the agent writes or deletes the marker; the handler then `sync`s and purges `"/_/catalogue."`, **only if the marker changed** |
| publish | `api` handler | nothing: the row is written, and the minute tick (below) assembles it, so a publish is seen within about two minutes |
| repair | a cron tick every minute, the hourly export pass | `sync` (cheap when current); the export pass also refreshes each package's row **and reconciles every marker from `Directory` and `Organisation.status`**, so drift is bounded by a day's pass, not by an operator remembering the backfill. Neither can purge: a cron's purge clears nothing |

**Purge budget.** `"/_/catalogue."` is a prefix purge that matches `/_/catalogue.json` and `/_/catalogue.<n>.json` and, since an organisation name has no `.`, no index file. A takedown puts it into its one existing purge call. A yank adds none. Block, unblock, claim-with-block and restore add a purge that today has none: block and unblock are owner routes limited only by the account limit (60 a minute per IP), so an owner can reach a new purge path that draws on the same Cloudflare budget (about 25 in a burst) a takedown needs. Hence the purge happens only when the marker actually changed, and a repeat of the same block purges nothing. A refused purge changes nothing: the origin object is already right, so the edge's copy still ages out within 60 seconds, as for an index file.

**Honest limits.** `sync` is an operation of a singleton `Catalogue("main")` agent, called with `.outcome`, so a fault, a busy agent (one writer at a time is intended) or a lost CAS comes back as a value, never a failed handler. The bound holds when it is `Handled`. Otherwise the change stands, the handler purges what it can, the minute tick repairs the catalogue within about two minutes, and README says so. The takedown answer gains `"catalogue": "rebuilt" | "stale"` (Decision 9), which is producible. **The log must carry it.** README's repeat logic answers `409 withdrawn` once the log shows the takedown done, so `TakedownRecord` gains `catalogue: String` (`rebuilt`, `stale`, and `none` for a record written before), and the repeat counts `stale` as interrupted and re-runs `sync` and the purge. That is a stored-shape change to `Takedowns`: S2 confirms by building whether it is additive, else writes `migrate from 1` (`TakedownRecordV1`), and `check-upgrade.sh` has the base tree log a takedown, which this tree reads and a repeat of which still answers `409`. Each `sync` costs one list and, when something changed, one read per row. A toggling token is bounded by the 60-a-minute write limit, and an unchanged row rewrites to an unchanged etag, so repeats cost a list.

## 6. Blocked, withdrawn and all-yanked

Rows stay truthful (they record counts only); the assembler applies a policy, so changing the policy needs no rewrite of rows.

- **Blocked organisation:** its rows are left out. A block "doesn't hide an index file already in the bucket" (README), but nothing in a blocked name resolves here (the publication rule), so it must not be listed as installable. Fail closed: an unreadable marker listing aborts the `sync`, leaving the last good document.
- **Every version withdrawn** (`withdrawn == versions`): left out. A takedown is for malware or a legal reason, and the catalogue shouldn't advertise the name.
- **Every version yanked, some not withdrawn:** kept, with `latest: null` and `allYanked: true`. Yanked versions still resolve for existing locks, and a UI should say so.

These are decided (Decision 3).

## 7. Size and paging

A row is about 120 bytes now and about 1 KiB with #31 and #32 fields. **Ceilings:** a document page holds at most 1,000 entries or 1 MiB; an inline `sync` covers one listing page (1,000 keys), which keeps its reads well inside a Worker's subrequest budget (the export already spends about four R2 operations per object over a 1,000-object page). Past 1,000 packages the design needs the chunked, cron-driven assembly that the export uses, and `next` pages. Version 1 ships the `next` field (always `null`) and `GET /_/status/catalogue` (`{rows, ceiling, generated, inSync}`, counts only, one list call), so the registry sees the ceiling coming at 800 rows, well before it is hit. Paged documents are `/_/catalogue.<n>.json`, served from `_/served/catalogue.<n>.json`.

## 8. #31: when, and by whom

**Where it lives.** `PackageIndex` gains `store published: Map[String, PublishRecord]`, keyed by version, beside `lines` and never in `Line` (the signed line and the index file are untouched):

```
PublishRecord = { at: Int, approximate: Bool, by: Option[Publisher],
                  yankedAt: Option[Int], withdrawnAt: Option[Int] }
Publisher     = Member | Trusted(repository: String) | OperatorToken
```

It is written in the same call as the line (`append` takes the record, so the line and its record commit together; a retry keeps the first record). `setYanked` and `withdraw` set `yankedAt` (cleared by an un-yank) and `withdrawnAt`. The handler passes `at` (it adds `Clock`) and the `Publisher`. Stored: kind and, for a trusted publisher, the repository; **no person's id or login, even privately**, since the export copies `agents/packages/` to the backup.

**Capture.** `Tokens.check` becomes `Effect[Result[Publisher, Denied]]`; its three callers (publish, yank, un-yank) change mechanically. The answer comes from the token, not from the note: `Grant` gains `by: Option[Publisher]`, set by `Accounts.mint` from its caller (a person means `Member`, the trusted exchange means `Trusted(repository)`, built from the claim and checked against `owner/name` shape and 140 characters, and anything minted otherwise means `OperatorToken`), and `PublishToken.check` returns `Allowed(by)`. An operator token from `REGISTRY_TOKENS` is `OperatorToken`. A grant minted before this change has no `by`, and records none (Decision 7).

**Is `migrate from` needed?** Expected no: the new `PackageIndex` store and the new `Grant` field are additions, which the lock classifies as additive (as `Organisation` shape 2 is). S3 and S4 must confirm it by building: if the compiler reports `bynk.agent.non_additive_state_change` for either, write `migrate from 1` (`PackageIndexV1 = {lines, adopted}`) or `migrate from 2` on `PublishToken`, as in `account_tokens.bynk`. Either way `bynk.schema.lock` changes and `check-upgrade.sh` proves it (section 10).

**Served.** `GET /_/meta/<org>/<package>`: `@cache(60s, public)`, `by Visitor`, the same bytes for everyone, the same `isOrg`/`isPackage` checks, built from the bucket object `_/meta/<org>/<package>` that `PackageIndex` projects as it does the index file. It answers `{"v":1,"versions":{"1.0.0":{"at":…,"approximate":false,"by":{"kind":"member","org":"acme"},"yankedAt":null,"withdrawnAt":null}}}`; `by` is `{"kind":"trusted","repository":"acme/money"}`, `{"kind":"member","org":"acme"}` or `{"kind":"operator"}`, so the UI chooses the words and escapes the repository. A yank or takedown purges it in its existing call. The catalogue row's `published` repeats the latest version's entry.

**Backfill, approximate and anonymous.** For a version with no record, `at` is the `uploaded` time of its archive (`_/dl/sha256/<hex>`), `approximate: true`, `by` absent. Two versions with one tree share an archive, so the later gets the earlier time (hence "approximate"), and a withdrawn version's archive is gone, so it gets no `at`. The pass is idempotent and never overwrites a precise record.

## 9. The bucket, export, restore, seed and the router

**"The bucket mirrors a static registry" gains an exception** (Decision 2): the store bucket holds a static registry's paths (index files, `config.json` and the archives under `_/dl/`), plus first-party objects under `_/catalogue/`, `_/served/` and `_/meta/`. The first two are derived and rebuildable from the index files and the organisations; **`_/meta/` is not**: it projects the `published` records in `PackageIndex` agent state, the authority for #31.

- **Export** skips keys under `_/catalogue/` and `_/served/`, which are derived (archives under `_/dl/` are copied as today) (a filter on the existing page loop; no `ExportPass` counter is added, so no stored shape changes), and **copies `_/meta/` as it does an index file**. The backup is a registry plus `_/meta/`; `agents/` is unchanged.
- **Restore** copies `_/meta/` back with the packages, and each `PackageIndex` adopts its `published` records from `_/meta/` on its first call, as it adopts lines from the index file (S3 adds this and a restore-drill assertion that precise times and publishers survive). `_/meta/` is the backup's authority for #31 until the export also writes `published` into `agents/packages/`; without this a restore would turn every precise time into an approximate one with no publisher. After restoring packages and organisations, the runbook ends with the backfill (`POST /_/operator/catalogue/backfill`, `operate`, `AccountLimit`): it pages through the bucket's index keys (200 a call, a cursor in the answer), refreshes each row (`PackageIndex.refresh`), reconciles the blocked markers from `Directory` and `Organisation.status`, writes `_ready`, and syncs. It is idempotent.
- **`seed.sh`** refuses a file under `_/catalogue/`, `_/served/` or `_/meta/` (nothing can seed a row, a marker or a record; `_/dl/` is a registry directory's own and is copied), and its closing line says to run the backfill, because a seeded package never passes through a `PackageIndex` and has no row until then.
- **The router never serves these keys.** `files` maps only `indexKey`, `archiveKey` and `ConfigKey` to the bucket, and the catalogue and `/_/meta` routes name their one key each. `/_/catalogue/acme/money`, `/_/catalogue/_ready` and `/_/served/catalogue.json` match no route. `/_/meta/…` is served only by its route, through `isOrg` and `isPackage`. A test asserts it (section 10).

**README changes the code will need.** "The bucket mirrors a static registry" (the exception); a `/_/catalogue.json` and a `/_/meta/…` row in "Reading" and in the cache table, with the 60-second bound and the purge text for yank, un-yank, takedown and block; a new "Catalogue" section (row, document, policy, ceiling, honest limits); the takedown answer; "Export and restore" (skip `_`, the backfill step) and "Seeding"; the operator routes; the layout table (the other lane adds the `design/` row; the new source files and `scripts/check-catalogue.sh` each get a row).

## 10. Tests

**Unit (`tests/`, stubs).**
- `catalogueRow`: latest by semver, a newer pre-release never beats a live release (`2.0.0-beta.1` with `1.4.2` gives `1.4.2`), only pre-releases live gives the highest of them, all yanked, all withdrawn, one version, counts.
- A failing row write still publishes: `stub CatalogueWriter.row(_) faulted`, and again `unreachable`, and `append` still answers `Fresh`, the index file is written and the warning is logged; likewise a faulting `marker` leaves a block standing, and a faulting `sync` leaves a yank, an un-yank and a takedown answering as before, the takedown with `"catalogue": "stale"`.
- The assembler: the policy of section 6; a row with a newer `row`; a row that doesn't decode (skipped, warned, never fatal); sorted output is byte-identical; an equal digest writes nothing; a lost CAS retries, and three losses stop; no write without `_ready`; an unreadable marker listing leaves the old document.
- The router: `/_/catalogue.json` is `Raw` `application/json` and `404` before `_ready`. **No key under `_/catalogue/` or `_/served/` is served by any route**: stub those keys present and request `/_/catalogue/acme/money`, `/_/catalogue/_ready` and `/_/served/catalogue.json`; all `NotFound`. `/_/meta/` is served only through its route: `/_/meta/_/x` and `/_/meta/Acme/money` are `NotFound` and the bucket is never asked, and `/_/meta/acme/money` serves exactly its own object. `!isOrg("_")` and `indexKey("_", "x") == None`.
- Ordering: a takedown whose `sync` faults has already deleted the archive, refunded the quota and logged; a yank's index purge is issued before `sync`. A block repeated purges nothing, and a block and an unblock applied in either order leave the marker equal to the agent's state.
- Refusals: yank and un-yank with a missing, wrong-organisation or lapsed token, and a block by a non-owner, change no row, marker or document; a withdrawn version can't be un-yanked and the row doesn't move.
- #31: a retry keeps the first record; `Tokens.check` returns `Member`, `Trusted(repo)`, `OperatorToken`, and **a member who writes `trusted: evil/repo` as their note is still `Member`**; no digest appears in any record, meta object or row.

**End to end (`scripts/check-catalogue.sh`, in CI).** Publish, yank, un-yank, withdraw, block and unblock, each followed by a read of `/_/catalogue.json` within seconds with the edge's headers (`public, max-age=60`, a weak `ETag`, `304` on a match, the same bytes with and without a token); a purge that `bynk dev` no-ops, so staging's edge check adds `/_/catalogue.json` to the `HIT` then fresh-after-yank check; `check-read-path.sh` asserts the `404`s above; `check-export.sh` asserts no `_/catalogue/` or `_/served/` key in the backup, and that `_/meta/` and `_/dl/` are in it and that a restore plus backfill gives the same catalogue.

**Upgrade (`check-upgrade.sh`).** The base tree publishes two versions of a package, yanks one and blocks a second organisation holding a package, then this tree serves the same state: `/_/catalogue.json` is `404`; the backfill makes it list the package with the right counts, omit the blocked organisation's, and survive a second backfill unchanged; a publish after the upgrade appears within the tick; a pre-upgrade token still publishes and records no publisher (S4). The script also builds under the lock and fails if a slice's state change is non-additive without its `migrate from`.

## 11. Slices, in merge order, one PR each

| # | Slice | Acceptance |
|---|---|---|
| **S1** | **#30 rows and the document**, after #49 has merged. Keys; `catalogueRow`; `CatalogueWriter` and `Catalogue` agents, called with `.outcome`, and a spike proving a faulting write leaves a publish at `201` (Decision 1); `Catalogue.sync`; `GET /_/catalogue.json`; the minute tick; the backfill route; `GET /_/status/catalogue`; the export skip and `seed.sh` guard; README | A publish writes a row and the tick serves it; `404` before the backfill, correct after; the document matches section 4; every unit test of section 10 that doesn't need S2; no schema-lock change; `check-upgrade.sh` backfill case; **not released before S2** |
| **S2** | **#30 the bound.** Sync and purge on yank, un-yank, takedown, block, unblock, claim-with-block and restore; markers written in the `Organisation` agent and reconciled by the export pass; the takedown answer's and log's `catalogue` field, with its migration check | Each change is in the document on the next read (no later than the purge), the purge call count is unchanged, a refused purge still leaves the change, and the staging edge check covers `/_/catalogue.json` |
| **S3** | **#31 times and `_/meta`.** `published`, the projection, `GET /_/meta/…`, the catalogue's `published.at`, the approximate backfill | Time and yank times recorded with the line; a retry keeps the first; the backfill is approximate and anonymous; `_/meta/` is exported and a restore keeps precise times and publishers (adoption on first call); additive confirmed by the build or a `migrate from`; `bynk.schema.lock` and `check-upgrade.sh` updated |
| **S4** | **#31 publisher.** `Grant.by`; `Tokens.check` returns the publisher; `by` in meta and catalogue | The three kinds attributed from the token, not the note; an old grant records none; no person id or digest stored or served; refusal tests above |

#32 followed the `bynk-registry-core` release (bynk 1.2.0) and a one-line toolchain bump: it adds optional fields to the row and `_/meta`, limited on receipt, with no new key.

---

## Decisions on the open questions (13 December 2026)

The maintainer accepted every recommendation.

1. **Swallowing a failed write: (D), agents called with `.outcome` (ADR 0944), proved by an S1 spike, with (B) as the fallback.** It works at v0.940.0 with no toolchain change and no second context, where (A) waits on a release and (E) `Queue.send` faults too. If the spike shows a faulting `Store.put` behind `.outcome` still fails the publish, S1 falls back to (B): the row last in the call, repaired by the retry, a fault a `500` for a committed change.
2. **The `_/catalogue/`, `_/served/` and `_/meta/` objects are a documented exception, in the store bucket.** A second bucket would need a new bucket, a `bynk.deploy.lock` change and a `go-live.sh` step in each environment for no gain, and the export skip and `seed.sh` guard keep the exception small.
3. **Omit blocked organisations and fully withdrawn packages; keep an all-yanked package with `allYanked`.** Nothing in a blocked name resolves here and a takedown shouldn't be advertised; yanked versions still resolve for existing locks.
4. **A cron every minute runs `sync`.** It is one list call when current and bounds a lagging catalogue to about two minutes; an hourly pass would make a publish wait an hour, and a read path that writes is worse.
5. **The 800-row alarm and the `next` field now; paged, chunked assembly later; a ceiling of 1,000.** Paging isn't needed at today's size, and the alarm gives warning well before the ceiling.
6. **Publish "trusted publisher: <repo>", shape-checked and limited to 140 characters, with a README note that registering a trusted publisher publishes its repository's name.** It is what was decided for attribution, and the note makes the consequence plain to an owner.
7. **A grant minted before S4 records no publisher.** That is true; "member of <org>" would be a guess the note can't vouch for.
8. **Epoch milliseconds for `at`, and `/_/meta/<org>/<package>` for the read.** As the account API's `expiresAt`, needing no date formatting; the path follows #49.
9. **The takedown answer and log gain `catalogue: rebuilt | stale`.** A stale one counts as interrupted and a repeat finishes it, which keeps `edge` meaning only the edge.
10. **An operator backfill route (`POST /_/operator/catalogue/backfill`) plus the export's refresh.** A new deploy needs a catalogue now, not within a day.
11. **A person's GitHub id is not stored, even privately: record only what is shown.** Stored, it would be personal data kept for the life of the version and in a backup that is never pruned, so it could not be erased on request; an opt-in later records forward only, and `mintedBy` already serves the audit need while a token lives.
