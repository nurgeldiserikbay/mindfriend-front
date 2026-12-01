# S3-01b: OS reminders, privacy screen, local export and deletion

Source: mindfriend-docs @ d34e321. Docs 16, 23 (Notification policy), 28, 30 (U16, U17), 45.

## Reminders (BR-16)

- Off by default. Turning them on asks the OS for permission first; if refused, they stay off and the user sees why.
- `NotificationSync` reconciles the policy result (opt-in, no hold, quiet hours, at most 2 a day, no past times) with `notification_job` after every local change.
  - OS calls happen outside DB transactions.
  - A job is marked `cancelled` only after the OS cancel succeeded.
  - A failed schedule is retried on the next reconcile.
- Under a safety hold the desired set is empty, so every scheduled reminder is cancelled.
- Lock-screen text is neutral ("There is a small task for today"), with private visibility on Android.
- Fixed bug: task transitions used to mark jobs `cancelled` in the database while the OS reminder stayed scheduled. Only the reconcile step changes job status now.
- Android setup:
  - inexact scheduling, so no exact-alarm permission;
  - `POST_NOTIFICATIONS`;
  - boot receiver;
  - core library desugaring;
  - `tel:` query for U15.
- None of this is verified on a device yet; that is part of the S3-02 spike.

## Privacy (U17, local part)

- The screen shows that everything is local and encrypted, and lists every consent purpose (sync, diary sync, usage, restrictions, AI, analytics) as off.
- Export: a readable JSON with user tables and the decrypted journal and artifacts (ART-05). The user is warned that the file is not encrypted before the share sheet opens.
- Delete: one confirmation, then the database files, both keys and the registry entry are removed and the app returns to onboarding. Nothing exists in the cloud for a guest. Cloud deletion with pending state (UX27) comes with S4.
