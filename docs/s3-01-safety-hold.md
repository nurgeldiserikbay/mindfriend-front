# S3-01a: safety hold, explicit danger signal, offline resources

Source: mindfriend-docs @ d34e321. Docs 45, 54 (ADR-21/22), 55, 30 (U11, U15, UX23).

## Implemented

| Requirement | Code | Tests |
|---|---|---|
| SIG-A button "unsafe now" in U15 activates the hold immediately, offline, with no questions | `features/support/support_screen.dart` | SIG-02 widget |
| SIG-B is an optional check-in question, off by default and enabled in Settings | `features/progress/progress_screen.dart`, settings | SIG-B widget |
| Opening U15, choosing a country, low ratings or journal text never set a hold | — | SIG-01, SIG-04 |
| `safety_control` is the only authority. Activation in one transaction: hold on, epoch + 1, program paused (`cause=paused_by_hold`), planned tasks cancelled, pending proposals expired, enrollment projection written | `data/safety_repository.dart` | HOLD-01, HOLD-09 |
| Exact retry is a no-op; a new signal increments the epoch | `safety_operation` (migration V4) | HOLD-02 |
| Release needs explicit confirmation and the epoch the user saw, so a newer activation wins | `release` | HOLD-03, HOLD-05 |
| After release the program stays paused; resume is separate and blocked while held | `HoldReleaseScreen` | HOLD-04, UX23 |
| A hold without a program blocks new enrollment and queues nothing for the cloud | — | HOLD-10 |
| Stopping the program keeps the workspace hold | — | HOLD-12 |
| Bundled resource package with only the doc 55 candidates, all `pending`. Shown in dev builds marked DRAFT, hidden in public builds, emergency first, labels by UI locale with RU fallback | `core/safety/safety_resources.dart`, `assets/safety/` | CR-02, CR-03, CR-05 |
| Integrity pin: SHA-256 of the bundled file. A changed file is rejected, and U15 falls back to the generic text | `bundledSafetyResourcesSha256` | CR-06 (hash; signatures with S5-02) |
| Tap on a number opens the system dialer (`tel:`). Nothing is logged | `url_launcher` | — |

## Notes

- No contact is approved. A public build shows only generic guidance until a reviewer approves entries (doc 55). Adding or approving a number changes the hash pin and needs review.
- Restrictions do not exist yet (S3-02). When they do, activation must also disable them (HOLD-06).
- Coaching notifications are not scheduled with the OS yet. The reminder policy already returns nothing under hold; OS cancellation comes with the notification PR.
- All safety wording is a draft and needs clinical review (45, 54). KK/EN wording needs native review.
