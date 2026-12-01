# S4-05 Cloud client

The app talks to mindfriend-back only in builds that set a cloud address.
Without it there is no HTTP client, no account screen and no traffic, so
local use is unchanged (FR-01, doc 28). Hosting is an owner decision; no
address is built in.

```sh
flutter run --dart-define=MF_CLOUD_BASE_URL=https://api.example \
            --dart-define=MF_CLOUD_TERMS_VERSION=<version>
```

`http://` is accepted only for `localhost`, `127.0.0.1` and `10.0.2.2` in
non-public builds; any other value disables cloud.

## S4-05a Sign-in and session (U18)

- `lib/cloud/cloud_api.dart`: JSON client for `/v1`; errors carry only
  status and contract code, never bodies, tokens or e-mail. No redirects.
- `lib/cloud/cloud_auth.dart`: e-mail code → verify → explicit cloud terms
  for a new account (202, UX28/AUTH-26) → tokens. One idempotency key per
  intent, reused on retry. `CloudSession` refreshes at most once at a time,
  persists the rotated refresh token, retries transient failures with the
  same key, signs out on a rejected refresh, and repeats a call once after
  401 with the same idempotency key.
- `lib/cloud/credentials.dart`: refresh credential in the OS keystore next
  to the workspace key (`<workspace>.cloud`); access token in memory only;
  random per-install device id.
- Workspaces: signing in opens a separate encrypted account workspace
  (`WorkspaceManager.createAccount`, registry entry with the account id;
  `sync_state` row). Guest data is not copied (L07, AUTH-12); import comes
  in S4-05c. Signing in again reuses the same workspace. Eligibility time
  and language carry over.
- Sign-out ends the server session when reachable and removes the local
  credential either way (AUTH-11). The user chooses to keep or delete the
  account's local copy, then returns to the guest workspace if there is one.

Tests: `test/cloud/cloud_client_test.dart` (config, envelope, auth steps,
AUTH-06/07/11, refresh failure), `test/app/account_flow_test.dart` (no
cloud → no entry; separate workspace and isolation; UX28 terms and
decline; sign-out keep/delete; wrong code).

### Against a local server

`test/cloud/e2e_test.dart` (tag `e2e`) runs against a mindfriend-back
started with the development outbox mailer; it is skipped unless both
variables are set:

```sh
MF_E2E_URL=http://localhost:3900 MF_E2E_OUTBOX=/path/to/outbox \
  flutter test test/cloud/e2e_test.dart
```

Checked on 2026-12-01 against back `420731a`: new account via terms,
session list, refresh rotation, sign-out, old refresh token rejected.

## S4-05b: consent and sync

Scope: observations and check-ins of a signed-in account workspace.

- `lib/cloud/sync_engine.dart`:
  - `ConsentClient` records `sync` / `diary_sync` decisions on the server
    first (`POST /v1/consents`) and locally only after the ack. Revoking
    `sync` drops the unsent outbox. Granting asks whether entries recorded
    before the grant are also sent; without that explicit choice they are
    baselined and never uploaded (no retroactive upload).
  - `SyncEngine.collect()` compares each entry's local revision with
    `sync_shadow` (migration 7) and queues outbox rows with stable
    operation ids; `run()` sends them in batches, applies results, remote
    changes and the cursor in one transaction, and retries with the same
    operation ids after a failure (SYNC-06).
  - Conflicts (SYNC-08) are kept for the user: "keep mine" re-sends on top
    of the server revision, "use cloud" applies the stored remote payload.
  - `resetRequired` replays the snapshot (SYNC-12): synced entries missing
    on the server are removed locally, local edits are kept and re-sent.
  - Guest workspaces never sync (L07, SYNC-13); without consent nothing is
    sent.
- UI: account screen sync section (consent switch, "Sync now", status,
  conflicts); privacy screen shows the real consent state.
- Sync runs after sign-in, on opening a signed-in workspace and on "Sync
  now". There is no background timer yet.

Not synced yet (recorded as gaps in docs):
- Journal entries: need the cross-device journal key scheme (ADR-28).
- Program enrollments and tasks: the back has no enrollment-creation
  endpoint and `taskCreate` is pending, so a device cannot create them
  remotely.

Tests: `test/cloud/sync_engine_test.dart` (11),
`test/app/account_flow_test.dart` (consent with explicit choice and
revoke). The e2e file also covers two devices of one account exchanging a
check-in; both e2e tests passed on 2026-12-01 against a local back.

## S4-05c: guest import (U19)

- `lib/cloud/guest_import.dart`: `GuestImport.select` reads the guest
  workspace (`WorkspaceManager.readOther`, without switching) and leaves
  out entries the account already has; `run` sends the chosen categories
  in chunks of at most 500 records, each `POST /v1/me/import/preview` then
  `/commit` with `noConflict`.
- `AppSession.importGuest` pulls first (so a retry skips what an earlier
  attempt committed), imports, then pulls the records into the account
  workspace through sync. The guest copy stays on the device.
- UI: the account screen offers "Bring guest entries" only with the sync
  consent and only when there is something left to bring; nothing is
  chosen by default and the confirm button stays disabled until a
  category is picked.
- Categories now: observations and check-ins. Journal, restrictions and
  credentials are never categories (doc 38). Goals are unused locally.
  Enrollments and tasks are left out until the account workspace receives
  them through sync (same gap as S4-05b).

Tests: `test/cloud/guest_import_test.dart`, the U19 widget test in
`test/app/account_flow_test.dart`, and an e2e test (guest check-in
imported, pulled by sync, not offered again), passed on 2026-12-01
against a local back.

## S4-05d: cloud export and account deletion

- `lib/cloud/account_client.dart`: `requestExport` (one idempotency key
  per intent, so a retry returns the same job), `exportStatus`,
  `download` (one-time token issued and redeemed at once, never stored;
  the archive arrives as bytes), `deleteAccount` (`DELETE /v1/me`).
- Recent authentication: the server allows these only within 10 minutes of
  a code sign-in and answers `recent_auth_required` otherwise. There is no
  separate step-up endpoint, so the app asks for a new code
  (`ReauthDialog`), checks that it is the same account
  (`CloudSession.reauthenticated`), ends the previous server session and
  repeats the action once. An address without an account stops at the
  terms step; nothing is created.
- UI (account screen, "Your cloud data"): request, check, download (share
  sheet with a `.zip`); delete account with a typed confirmation word and
  a separate choice to also delete this account's copy on the device.
  After deletion the credential is removed and the guest workspace (or
  onboarding) opens; guest data is never touched.

Tests: widget tests for re-auth + export + download and for deletion;
`cloud_client_test` (re-auth must keep the account); e2e on 2026-12-01
against a local back with the worker: export prepared and downloaded
(zip), export request replay, deletion revokes the session. The local
back needs an initialised deletion ledger file (deployment step).

## S5-02d: signed catalog download

- `lib/cloud/catalog_client.dart`: `GET /v1/catalog` (public, no token,
  nothing about the user is sent), `If-None-Match` from the last applied
  sequence, 304 means nothing new. The envelope is verified on the device
  with `CatalogVerifier` before anything is read; releases not newer than
  the last one are ignored.
- Keys: `pinnedContentKeys` is still empty (key custody is an owner
  decision, INF07). Non-public builds can add development keys with
  `--dart-define=MF_CONTENT_KEYS='{"<key id>":"<SPKI base64>"}'`; public
  builds ignore it. With no keys nothing is fetched.
- `AppSession.refreshCatalog` runs once after the app opens a workspace,
  only with a cloud address and keys, and applies the release with
  `CatalogRepository.apply` (revocations stop new tasks, UX18). Failures
  are recorded as a code and never affect local use. Card bodies are still
  not in the catalog (C60), so packages stay the bundled ones.

Tests: `test/cloud/catalog_client_test.dart` (keys, 304, older release,
unknown key, tampered body, revocation applied through the session).
