# S2-03: check-in, progress, weekly review and proposals

Source: mindfriend-docs @ 6f2aef3. Docs 23 (engine), 44 (weekly review), 52 (measures), 54 (perceived_burden / wellbeing_change), 28 (Proposal, CheckIn, Observation).

## What is implemented

| Area | Code | Tests |
|---|---|---|
| Completion rate (done / ended, cancelled and future excluded, null when nothing ended) | `lib/core/engine/progress.dart` `completion` | ENG-07, ENG-08 |
| Window summary and baseline comparison (≥4 full days per window, partial excluded from the mean, missing never zero, % only when baseline mean ≠ 0, different source or scope never compared) | `summarizeWindow`, `compareWindows` | ENG-09, ENG-10, BR-T18, MET-06, OBS-06, MET-07 |
| Weekly review rules (hold > high burden / worse wellbeing > easier > low coverage > unknown > stage ready > keep; never raises the cap) | `lib/core/engine/weekly_review.dart` | WR-01..03, ENG-11, PER-02/03 |
| Doc 54 mapping: burden 0–1 low, 2 medium, 3–4 high; wellbeing 0–1 worse, 2 same, 3–4 better; anything else rejected | `burdenFrom`, `wellbeingFrom` | WR-04 |
| Check-ins (0–4, correction replaces by revision), manual observations (null → `missing`, counts are integers 0–1000, minutes bounded by the local day length incl. DST) | `lib/data/review_repository.dart` | WR-04/05, OBS-03/04, MET-03, OBS-10 |
| Proposals: one pending per enrollment, `base_revision` = plan revision, 7-day expiry, accept rechecks status / expiry / revision / terminal / hold atomically; stale accept changes nothing | `createProposal`, `accept`, `reject` | ENG-12, BR-T08, PER-10 |
| Review offered after 7 local dates since start or the last review; ignoring it changes nothing | `reviewDue` | BR-T07 |
| Low ratings never set a safety hold; the journal is not an input | `decide` | PER-14, SIG-04 |
| U08/U09/U10 screen: completion text, today's program check-in, weekly questions, proposal with reasons, accept / keep as is, stale message | `lib/features/progress/` | `test/app/progress_flow_test.dart` |

## Decisions taken without a final answer (marked for review)

- Review interval is 7 local dates (doc 23 default). Proposal expiry is 7 days; doc 44 does not fix a value.
- "Coverage adequate" = at least one check-in in the last 7 days or at least one ended task. Doc 44 names the rule but not a threshold.
- Stage readiness = every card of the current stage has been offered at least once. The advance proposal still needs acceptance.
- The `keep` proposal is shown with a single "OK" button; accepting it only closes the review.
- Question wording for the five program measures and the two weekly measures is a draft. KK and EN need native review (same as earlier PRs).

## Not in this PR

- Manual observation entry UI. The data layer and the comparison are ready and tested; the input screen comes with the journal PR so all free-entry surfaces are reviewed together.
- Observation charts. Progress is text only for now (doc 30 allows text-first).
