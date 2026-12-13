# A catalogue of packages (#30), fed by publish records (#31)

**Status: Proposed** · 13 December 2026 · Lane D30 · Refs #30, #31 (feeds #32, #36)

A design for the maintainer to answer before code. It decides nothing outside the maintainer's decisions of 13 December (below); everything else is an option with a leaning, and the questions are collected at the end. The README stays the specification: the changes it will need are listed in section 9.

## 1. What the code shows

- **Packages can't be enumerated from outside.** `Directory` lists organisations only, and agents can't be listed. The only enumeration is a bucket listing (`Store.list`, as the export does), which returns each object's key and etag, up to 1,000 a page.
- **A purge comes only from a service handler.** The compiler refuses one from an agent, a cron or a queue (README, "Takedowns"). So whatever rebuilds the catalogue for a yank, takedown or block must run in that route's handler, after the agent call.
- **An R2 write that fails faults; nothing here can catch it.** `R2.put` returns the object, `putWith` an `Option` that is `None` only when its *condition* fails, and `IndexFiles.write` ignores the result. A transport fault fails the whole call. "Logged and swallowed" therefore needs more than a `let _ <-`: see OPEN QUESTION 1.
- **`Tokens.check` returns only a denial.** `PublishToken.check` returns an enum, and `Grant` holds no minter. A trusted token is minted as `Operator` (`mintedBy 0`, the repository only in the free-text `note`), and token listings are pruned. A member can write any `note` they like, so **the note must never be parsed to attribute a publish**.
- **An added `store` field is additive.** The lock records `Organisation` shape 2 as `additive = true`, and ADR 0124 calls additive `store` evolution a safe deploy. `migrate from` is for non-additive changes (ADR 0552).

## 2. Decided by the maintainer (13 December), not reopened

Storage is option B: per-package rows written by `PackageIndex` in the same call as the index file, assembled into `/catalogue.json`, `@cache(maxAge: 60.seconds, scope: public)`, `by Visitor`, the same bytes for everyone. Rows live under `_catalogue/<org>/<package>`. A failed row write is logged and swallowed, and the index file is the authority. A yank, un-yank, takedown, block or unblock reaches the catalogue within the 60-second bound (rebuild and purge); a publish may lag; the hourly pass is only a repair. The publisher is public at organisation level only ("trusted publisher: <repo>", "member of <org>", "operator"), captured at publish time, never a token digest, never in the index file or `config.json`. #32 is blocked on `bynk-registry-core`; its fields are limited on receipt, and no publish is refused for them.

## 3. Keys

All first-party objects live under keys starting `_`, which no `Org` can (`[a-z][a-z0-9-]*`), so they can't collide with `<org>/<package>`, `dl/…` or `config.json`.

| Key | What | Written by |
|---|---|---|
| `_catalogue/<org>/<package>` | one row | `PackageIndex`, in the same call as the index file |
| `_catalogue/_blocked/<org>` | marker: the organisation is blocked | the block, unblock, claim-with-block and restore handlers |
| `_catalogue/_ready` | marker: the rows have been backfilled | the backfill |
| `_served/catalogue.json` (and `catalogue.<n>.json`) | the assembled document | `Catalogue.sync` |
| `_meta/<org>/<package>` | per-version publish record (#31, section 8) | `PackageIndex` |

The served document sits outside `_catalogue/`, so rewriting it never changes the listing that decides whether it is current. `registry.paths` gains `catalogueRowKey(org, package)` and the other keys, each built through `isOrg` and `isPackage` like `indexKey`; no handler builds a key by hand.

## 4. The row and the document, version 1

A row (stored) and its entry in the document are the same fields; the row also carries `"row": 1`.

```json
{"row":1,"name":"acme/money","latest":"1.4.2","versions":7,"yanked":2,"withdrawn":1,"allYanked":false}
```

```json
{"version":1,"generated":1796000000000,"count":2,"next":null,
 "packages":[{"name":"acme/money","latest":"1.4.2","versions":7,"yanked":2,"withdrawn":1,"allYanked":false}, …]}
```

- `name` comes from the key, never from a line. `latest` is the highest non-yanked version by the semver order `registry.ranges` already has (pre-releases below releases), or `null`. `yanked` counts every yanked version, withdrawn ones included (a withdrawal is yanked too); `allYanked` is `yanked == versions`. Times are epoch milliseconds as an `Int`, as `SignedIn.expiresAt` is.
- **Extension.** Only additive, optional fields, which readers ignore if unknown: `published` (`{"at", "approximate"?, "by"?}` for the latest version, #31), then `description`, `license` and `repository` (#32, length-limited on receipt). The document's `version` and a row's `row` change only for a removal or a retype. The assembler decodes leniently, drops fields it doesn't know and skips, with a warning, a row whose `row` is newer than it understands. A row written by older code simply lacks the new fields.
- Entries are sorted by `name`, so the same rows give the same bytes. `next` is `null` or `"/catalogue.2.json"` (section 7).
- The document is a first-party extra, not the protocol. `bynk` doesn't read it, and mirrors and `bynk registry` directories won't have it.

## 5. Writing rows, assembling, and the 60-second bound

**Rows.** After each change to its lines (`append`, `setYanked`, `withdraw`, and a retry, which also repairs), `PackageIndex` writes the row through a new `CatalogueRows` capability (given `Store` and `Logger`), as the *last* effect of the call, so a failure can't stop the index file being written. A pure `catalogueRow(name, lines)` builds it, so it is unit-tested without a bucket.

**Assembly (`Catalogue.sync`).** List `_catalogue/` (key and etag only), digest the sorted `key:etag` pairs, and compare with the `rows-digest` in the served object's metadata. Equal: nothing to do, which is one list call. Different: read the rows and the blocked markers, apply the policy (section 6), write the document with `putWith` and `EtagMatches(previous etag)` (`Absent` for the first), so a racing sync can't overwrite a newer one, and retry the whole sync up to three times. It refuses to write until `_catalogue/_ready` exists, so a half-backfilled catalogue is never served as complete: `GET /catalogue.json` is `404` until then.

**Triggers.**

| Change | Where | Does |
|---|---|---|
| yank, un-yank | `api` handlers | `sync`, then the existing purge gains `"/catalogue."` and `"/_meta/<org>/<package>"` in the same call |
| takedown (and its repeat) | `Takedown.withdraw` | `sync` after the index change and before the archive delete; the one existing purge gains the same paths |
| block, unblock, claim with `block`, organisation restore | account and operator handlers | write or delete `_blocked/<org>`, `sync`, purge `"/catalogue."` |
| publish | `api` handler | nothing: the row is written, and the minute tick (below) assembles it, so a publish is seen within about two minutes |
| repair | a cron tick every minute, the hourly export pass | `sync` (cheap when current); the export pass also refreshes each package's row. Neither can purge: a cron's purge clears nothing |

**Purge budget.** `"/catalogue."` is a prefix purge that matches `/catalogue.json` and `/catalogue.<n>.json` and, since an organisation name has no `.`, no index file. Every trigger puts it into a purge call that already exists, so **no purge call is added**; block, unblock and restore are rare and make one each. A refused purge changes nothing: the origin object is already right, so the edge's copy still ages out within 60 seconds, as for an index file.

**Honest limits.** The bound holds when the inline `sync` succeeds. If it faults, the yank or takedown stands, the minute tick repairs it, and the catalogue is right within about two minutes: README must say so. The takedown answer gains `"catalogue": "rebuilt" | "stale"` (OPEN QUESTION 9); a repeat of a takedown always re-runs `sync` and the purge, so repeating until `rebuilt` finishes it. Each `sync` costs one list and, when something changed, one read per row. A toggling token is bounded by the 60-a-minute write limit, and an unchanged row rewrites to an unchanged etag, so repeats cost a list.

## 6. Blocked, withdrawn and all-yanked

Rows stay truthful (they record counts only); the assembler applies a policy, so changing the policy needs no rewrite of rows.

- **Blocked organisation:** its rows are left out. A block "doesn't hide an index file already in the bucket" (README), but nothing in a blocked name resolves here (the publication rule), so it must not be listed as installable. Fail closed: an unreadable marker listing aborts the `sync`, leaving the last good document.
- **Every version withdrawn** (`withdrawn == versions`): left out. A takedown is for malware or a legal reason, and the catalogue shouldn't advertise the name.
- **Every version yanked, some not withdrawn:** kept, with `latest: null` and `allYanked: true`. Yanked versions still resolve for existing locks, and a UI should say so.

These are leanings, listed under OPEN QUESTION 3.

## 7. Size and paging

A row is about 120 bytes now and about 1 KiB with #31 and #32 fields. **Ceilings:** a document page holds at most 1,000 entries or 1 MiB; an inline `sync` covers one listing page (1,000 keys), which keeps its reads well inside a Worker's subrequest budget (the export already spends about four R2 operations per object over a 1,000-object page). Past 1,000 packages the design needs the chunked, cron-driven assembly that the export uses, and `next` pages. Version 1 ships the `next` field (always `null`) and `GET /_status/catalogue` (`{rows, ceiling, generated, inSync}`, counts only, one list call), so the registry sees the ceiling coming at 800 rows, well before it is hit. Paged documents are `/catalogue.<n>.json`, one segment, not `/catalogue/<n>.json`, which a real organisation `catalogue` could claim.

## 8. #31: when, and by whom

**Where it lives.** `PackageIndex` gains `store published: Map[String, PublishRecord]`, keyed by version, beside `lines` and never in `Line` (the signed line and the index file are untouched):

```
PublishRecord = { at: Int, approximate: Bool, by: Option[Publisher],
                  yankedAt: Option[Int], withdrawnAt: Option[Int] }
Publisher     = Member | Trusted(repository: String) | OperatorToken
```

It is written in the same call as the line (`append` takes the record, so the line and its record commit together; a retry keeps the first record). `setYanked` and `withdraw` set `yankedAt` (cleared by an un-yank) and `withdrawnAt`. The handler passes `at` (it adds `Clock`) and the `Publisher`. Stored: kind and, for a trusted publisher, the repository; **no person's id or login, even privately**, since the export copies `agents/packages/` to the backup.

**Capture.** `Tokens.check` becomes `Effect[Result[Publisher, Denied]]`; its three callers (publish, yank, un-yank) change mechanically. The answer comes from the token, not from the note: `Grant` gains `by: Option[Publisher]`, set by `Accounts.mint` from its caller (a person means `Member`, the trusted exchange means `Trusted(repository)`, built from the claim and checked against `owner/name` shape and 140 characters, and anything minted otherwise means `OperatorToken`), and `PublishToken.check` returns `Allowed(by)`. An operator token from `REGISTRY_TOKENS` is `OperatorToken`. A grant minted before this change has no `by`, and records none (OPEN QUESTION 7).

**Is `migrate from` needed?** Expected no: the new `PackageIndex` store and the new `Grant` field are additions, which the lock classifies as additive (as `Organisation` shape 2 is). S3 and S4 must confirm it by building: if the compiler reports `bynk.agent.non_additive_state_change` for either, write `migrate from 1` (`PackageIndexV1 = {lines, adopted}`) or `migrate from 2` on `PublishToken`, as in `account_tokens.bynk`. Either way `bynk.schema.lock` changes and `check-upgrade.sh` proves it (section 10).

**Served.** `GET /_meta/<org>/<package>`: `@cache(60s, public)`, `by Visitor`, the same bytes for everyone, the same `isOrg`/`isPackage` checks, built from the bucket object `_meta/<org>/<package>` that `PackageIndex` projects as it does the index file. It answers `{"v":1,"versions":{"1.0.0":{"at":…,"approximate":false,"by":{"kind":"member","org":"acme"},"yankedAt":null,"withdrawnAt":null}}}`; `by` is `{"kind":"trusted","repository":"acme/money"}`, `{"kind":"member","org":"acme"}` or `{"kind":"operator"}`, so the UI chooses the words and escapes the repository. A yank or takedown purges it in its existing call. The catalogue row's `published` repeats the latest version's entry.

**Backfill, approximate and anonymous.** For a version with no record, `at` is the `uploaded` time of its archive (`dl/sha256/<hex>`), `approximate: true`, `by` absent. Two versions with one tree share an archive, so the later gets the earlier time (hence "approximate"), and a withdrawn version's archive is gone, so it gets no `at`. The pass is idempotent and never overwrites a precise record.

## 9. The bucket, export, restore, seed and the router

**Not "the bucket mirrors a static registry"?** The `_`-prefixed objects are an accepted, documented exception (OPEN QUESTION 2). Every one is derived, so the rule becomes: the store bucket holds a static registry's paths, plus first-party projections under keys starting `_`, all rebuildable from the index files and the organisations.

- **Export** skips keys starting `_` (a filter on the existing page loop; no `ExportPass` counter is added, so no stored shape changes). The backup still mirrors a registry, and `agents/` is unchanged.
- **Restore** brings back no projection. After restoring packages and organisations, the runbook ends with the backfill (`POST /_operator/catalogue/backfill`, `operate`, `AccountLimit`): it pages through the bucket's index keys (200 a call, a cursor in the answer), refreshes each row (`PackageIndex.refresh`), reconciles the blocked markers from `Directory` and `Organisation.status`, writes `_ready`, and syncs. It is idempotent.
- **`seed.sh`** refuses a file whose key starts `_` (nothing can seed a row or a marker), and its closing line says to run the backfill, because a seeded package never passes through a `PackageIndex` and has no row until then.
- **The router never serves these keys.** `files` maps only `indexKey`, `archiveKey` and `ConfigKey` to the bucket, and the catalogue and `_meta` routes name their one key each. `/_catalogue/acme/money`, `/_catalogue/_ready` and `/_served/catalogue.json` match no route, and `/_catalogue/x` fails `isOrg`. A test asserts it (section 10).

**README changes the code will need.** "The bucket mirrors a static registry" (the exception); a `/catalogue.json` and a `/_meta/…` row in "Reading" and in the cache table, with the 60-second bound and the purge text for yank, un-yank, takedown and block; a new "Catalogue" section (row, document, policy, ceiling, honest limits); the takedown answer; "Export and restore" (skip `_`, the backfill step) and "Seeding"; the operator routes; the layout table (the other lane adds the `design/` row; the new source files and `scripts/check-catalogue.sh` each get a row).

## 10. Tests

**Unit (`tests/`, stubs).**
- `catalogueRow`: latest by semver, a pre-release below a release, all yanked, all withdrawn, one version, counts.
- A failing row write still publishes: with `CatalogueRows.write` stubbed to report failure, `append` still answers `Fresh` and the index file is written (OPEN QUESTION 1 sets how a fault is stubbed).
- The assembler: the policy of section 6; a row with a newer `row`; a row that doesn't decode (skipped, warned, never fatal); sorted output is byte-identical; an equal digest writes nothing; a lost CAS retries, and three losses stop; no write without `_ready`; an unreadable marker listing leaves the old document.
- The router: `/catalogue.json` is `Raw` `application/json` and `404` before `_ready`. **No key under `_catalogue/`, `_served/` or `_meta/` is served by any route**: stub those keys present and request `/:org/:package` with `_catalogue`, `_meta`, `_served`, and the three-segment forms; all `NotFound` and the bucket is never asked. `!isOrg("_catalogue")`, `!isOrg("catalogue.json")`, `indexKey("_catalogue", "x") == None`.
- Refusals: yank and un-yank with a missing, wrong-organisation or lapsed token, and a block by a non-owner, change no row, marker or document; a withdrawn version can't be un-yanked and the row doesn't move.
- #31: a retry keeps the first record; `Tokens.check` returns `Member`, `Trusted(repo)`, `OperatorToken`, and **a member who writes `trusted: evil/repo` as their note is still `Member`**; no digest appears in any record, meta object or row.

**End to end (`scripts/check-catalogue.sh`, in CI).** Publish, yank, un-yank, withdraw, block and unblock, each followed by a read of `/catalogue.json` within seconds with the edge's headers (`public, max-age=60`, a weak `ETag`, `304` on a match, the same bytes with and without a token); a purge that `bynk dev` no-ops, so staging's edge check adds `/catalogue.json` to the `HIT` then fresh-after-yank check; `check-read-path.sh` asserts the `404`s above; `check-export.sh` asserts no `_` key in the backup and that a restore plus backfill gives the same catalogue.

**Upgrade (`check-upgrade.sh`).** The base tree publishes two versions of a package, yanks one and blocks a second organisation holding a package, then this tree serves the same state: `/catalogue.json` is `404`; the backfill makes it list the package with the right counts, omit the blocked organisation's, and survive a second backfill unchanged; a publish after the upgrade appears within the tick; a pre-upgrade token still publishes and records no publisher (S4). The script also builds under the lock and fails if a slice's state change is non-additive without its `migrate from`.

## 11. Slices, in merge order, one PR each

| # | Slice | Acceptance |
|---|---|---|
| **S1** | **#30 rows and the document.** Keys; `catalogueRow`; `CatalogueRows` in `PackageIndex`; `Catalogue.sync`; `GET /catalogue.json`; the minute tick; the backfill route; `GET /_status/catalogue`; the export skip and `seed.sh` guard; README | A publish writes a row and the tick serves it; `404` before the backfill, correct after; the document matches section 4; every unit test of section 10 that doesn't need S2; no schema-lock change; `check-upgrade.sh` backfill case; **not released before S2** |
| **S2** | **#30 the bound.** Sync and purge on yank, un-yank, takedown, block, unblock, claim-with-block and restore; markers; the takedown answer's `catalogue` field | Each change is in the document on the next read (no later than the purge), the purge call count is unchanged, a refused purge still leaves the change, and the staging edge check covers `/catalogue.json` |
| **S3** | **#31 times and `_meta`.** `published`, the projection, `GET /_meta/…`, the catalogue's `published.at`, the approximate backfill | Time and yank times recorded with the line; a retry keeps the first; the backfill is approximate and anonymous; additive confirmed by the build or a `migrate from`; `bynk.schema.lock` and `check-upgrade.sh` updated |
| **S4** | **#31 publisher.** `Grant.by`; `Tokens.check` returns the publisher; `by` in meta and catalogue | The three kinds attributed from the token, not the note; an old grant records none; no person id or digest stored or served; refusal tests above |

#32 follows the `bynk-registry-core` release and a one-line toolchain bump: it adds optional fields to the row and `_meta`, limited on receipt, with no new key.

---

## OPEN QUESTIONS

1. **How is a failed row write swallowed, when R2 faults can't be caught?** `Store.put` faults, and a fault in the agent call fails the publish; the same holds for the inline `sync` on a yank. (A) Ask `bynk-lang/bynk` for a non-faulting R2 write (a `Result`, or `Effect.attempt`), and bump the toolchain before S1. (B) Ship S1 with the row write last in the call, so the index file is already written, and rely on the retry (D10) and the tick to repair: a fault surfaces as a `500` for a change that committed. A test stubs the capability, not the fault. (C) Derive rows from index files in the tick only (an agent call per package a minute); no. **Recommend A, requested now, with B so S1 isn't blocked.** README then says what a client sees until A lands.
2. **Are `_catalogue/`, `_served/` and `_meta/` an accepted exception, or a second bucket?** (A) An exception, documented, with the export skip and `seed.sh` guard above. (B) A `Catalogue = R2` bucket: the store bucket stays an exact mirror and export, restore and seed are untouched, but each environment needs a new bucket, a `bynk.deploy.lock` change and a `go-live.sh` step. **Recommend A.**
3. **What do blocked, fully-withdrawn and all-yanked packages show?** Blocked: omit (rec), mark `"blocked": true`, or list normally. Fully withdrawn: omit (rec) or mark. All-yanked: keep with `allYanked` (rec) or omit.
4. **Repair cadence.** (A) A cron every minute running `sync` (one list call when current), so a lagging catalogue is right in about two minutes. (B) Hourly only, so a publish takes up to an hour. (C) Rebuild in the `GET` handler when stale; a read path that writes. **Recommend A.**
5. **Ceiling.** Build paged, chunked assembly in S1, or ship the `next` field and the 800-row alarm and build it when needed? **Recommend the alarm now, paging later.** Is 1,000 the right ceiling to plan to?
6. **The public repository name.** "trusted publisher: <repo>" publishes the name of a repository an owner registered, which may be private. (A) As decided, shape-checked, with a README note that registering publishes it. (B) Say "trusted publisher" without the name. **Recommend A with the note; the maintainer may prefer B.**
7. **A grant minted before S4 has no publisher.** Record none (rec), or "member of <org>" when `mintedBy` isn't `0`? The first is true; the second is a guess about tokens the note can't vouch for.
8. **Names and units.** `/_meta/<org>/<package>` or a longer path; epoch milliseconds (rec, as the account API) or ISO-8601 for `at`.
9. **Takedown answer.** Add `"catalogue": "rebuilt" | "stale"` (rec; a stale one counts as interrupted, and a repeat finishes it), or fold a failed `sync` into `"edge": "purge_failed"`?
10. **Backfill trigger.** An operator route plus the export's daily refresh (rec), or the export alone, which leaves a new deploy with no catalogue for up to a day.
11. **Should a person's GitHub id also be stored privately, never served?** Section 8 assumes not. (A) Record only what is shown: kind and, for a trusted publisher, the repository (rec). Nothing personal is held, so nothing needs retention rules, and the export's `agents/packages/` copy carries none. (B) Also store the minter's numeric GitHub id in the `PublishRecord`, for operators' audit and a later opt-in. It is personal data kept for the life of the version; the backup is never pruned (README, "Export and restore"), so it could not be erased on request, and a restore would bring it back; it would also need an operator-only read and a stated retention. (C) Store a keyed hash of the id: it can't be listed, but it is still personal data and still can't be undone. Under A an opt-in later records forward only (earlier versions stay anonymous); B's only gain is attribution for versions published before an opt-in exists. The audit need is largely met already: a token lists its minter (`mintedBy`) while it lives. **Recommend A**; choose B only with a stated retention, and keep the id out of `_meta`, the catalogue and the export's public-facing parts.
