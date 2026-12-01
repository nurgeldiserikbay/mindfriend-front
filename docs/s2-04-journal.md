# S2-04: journal, task artifacts and manual observations

Source: mindfriend-docs @ 6f2aef3. Docs 22 (completion artifacts, ART-01..05), 26/28 (journal_entry), 30 (U14, UX16), 33 (SEC11), 52 (metrics).

## Journal encryption (proposed ADR-28)

- The whole database is already encrypted with SQLCipher-compatible sqlite3mc (ADR-24 candidate). On top of that, journal text is encrypted per field with AES-256-GCM, using its own 32-byte key from the OS keystore (`<workspace>.journal`).
- Layout: format byte `1` | 12-byte random nonce | ciphertext with 16-byte tag. The associated data is `mf.journal|id|kind|occurrence_id|key_version`, so a ciphertext copied to another row does not decrypt.
- The plaintext is JSON with `text`, `local_date` and `updated_at`. Dates are inside the ciphertext, not in columns.
- `key_version` = 1. Rotation is not implemented yet.
- A key is created only while the journal is empty. If entries exist and the key is gone, the journal is **locked**: entries stay, nothing is regenerated or deleted, and the rest of the app works (U14 "Key unavailable: safe recovery, no reset").

## Artifacts (doc 22)

- An optional result for a task in progress or done is stored as `journal_entry(kind='task_artifact', occurrence_id)`.
- ART-01: done without text creates no row.
- ART-02: a test scans every text and blob column in every table. The artifact text appears nowhere except inside the ciphertext.
- ART-03: nothing goes to `outbox`. Sync starts in S4 and only with `diary_sync` consent.
- ART-04: removing a task keeps its artifact.
- ART-05 (export) waits for U17 export.

## Manual observations

- Progress shows today's question for the program metric: P01 screen_minutes, P02 tasks_started, P03 focus_intervals, P04 routine_events. P05 has no observation.
- "Don't know" stores `missing`, never 0. Invalid values are rejected with a message, and unknown metric ids are rejected (MET-01).
- The comparison text explains why there is no comparison: no baseline, too few days, or data collected differently.

## Open points

- Doc 52 lists two check-ins for P05 (`perceived_tension`, `perceived_functioning`). The catalog has one, so only tension is asked. This needs a catalog decision.
- Journal sync consent UI belongs to U17 (S4+).
