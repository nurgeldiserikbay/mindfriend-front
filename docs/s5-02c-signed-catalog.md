# S5-02c Signed catalog verification and revocation (client)

Docs: ADR-14, 23 (ENG-14), 28, 30 (U06, UX18), 33 (SEC07). Migration V6.
Server side: mindfriend-admin S5-02a (signing), mindfriend-back S5-02b
(distribution).

## What the app does

- `CatalogVerifier` checks a release `{body, signature, keyId}` against
  pinned Ed25519 keys (package `cryptography`) before reading the body, then
  requires the canonical form, matching key id and the
  `mindfriend.catalog/1` shape. Any failure rejects the whole release.
- `CatalogRepository.apply` accepts only a strictly newer, unexpired
  sequence (`catalog_state`, V6), marks matching local packages revoked for
  good, and cancels planned tasks of affected enrollments from today on
  (ENG-14). The scheduler already makes no new tasks for revoked content.
- U06: a task of revoked content shows a withdrawal notice instead of its
  steps and offers only "Remove from plan" (UX18). History and journal
  entries stay.

## What it does not do yet

- No network fetch: the app makes no cloud calls until cloud release is
  accepted (AGENTS.md). The verifier and repository take a release from
  whichever transport comes later.
- `pinnedContentKeys` is empty in every build, so no release verifies:
  the owner has not run the key ceremony yet (INF07; mechanism and runbook
  in mindfriend-admin `api/docs/inf07-content-keys.md`). Pin the active and
  the `next` key together, so a compromised key can be revoked.
- Remote packages are not installed: the catalog has card ids but no card
  bodies (gap C60); bundled content stays the source.
- KK copy of the notice needs native review, as all KK/EN copy.

## Contract gaps

- C59 `catalog_state` (last accepted sequence, key id, expiry) is not in
  the shared SQLite draft.

## INF07 key revocation (migration V10)

- A release may carry `revokedKeyIds`. The verifier refuses a release that
  revokes its own signing key and malformed lists.
- `CatalogRepository.apply` records revoked key ids in
  `catalog_revoked_key` and refuses any later release signed with one of
  them (`revoked_key`), even with a higher sequence. A later release that no
  longer lists a key does not un-revoke it.

## A10 safety directory in the release

- A release may carry `safetyDirectory {revision, contentHash, publishedAt,
  entries}` (mindfriend-admin #8). The verifier checks the doc 55 row shape
  strictly and that `contentHash` is the SHA-256 of the canonical entries;
  any mismatch rejects the whole release.
- Not installed: the support screen keeps the bundled package
  (`assets/safety`) until production keys are pinned, like card texts.
