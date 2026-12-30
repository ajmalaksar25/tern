---
name: verify-tern-completion
description: "Run when changing Tern's Blood completion parser, the accessibility rows it reads or the planner's explicit Done when checks."
---

# Verify completion evidence

A condition must return the first matching static text row with the requested subject and complete value, or no row. A loose suffix can report success when a message still says “Not sent”.

From the root on an Apple silicon Mac with Command Line Tools, use `bash setup.sh` if the pinned compiler is missing. Run `bash tests/verify-outcomes.sh`. Expect Blood 0.0.26 (26b18274) and 62,640 checks. The script compiles a fresh copy of the working engine in a temporary directory. A C harness calls the actual exported function because this toolchain has no general verifier for Blood.

## Scope and evidence

- Last checked against product commit `cae3c0555496dd0b71ce2c711b5380ee0bfc48e3`. Read `engine/decision.blood` (completion and done), `engine/core.blood` (lower and send), `mac/Desktop.swift` (Screen.init), and `mac/Agent.swift` (Blood.completed and Agent.reason).
- The exhaustive boundary is the compiled slip_complete function, including decoding and output. The input domain consists of all ordered lists of zero through three rows with repetition from the 17 tagged examples in `tests/outcomes.c`. Each is checked against two subjects, three verbs and two expected values. The tags state eligibility independently of the parser.
- A named status must identify itself. A plain label is an exact standalone value. Repeated rows use first-match semantics. Several conflicting status labels, missing controls, new formats, Unicode equivalence, unchecked verbs, long buffers and other UI roles require separate investigation.
- The planned `@verify` step and preflight in `Agent.perform` also use `Blood.completed` on a fresh observation. Run `python3 tests/parity.py` to cover a changed search and the final result label.
- The enumeration assumes the host supplies fresh, correctly scoped accessibility rows. It cannot prove the window identity, actual message delivery or the model's interpretation. After rebuilding, run `bash tests/outcomes.sh` to test the visible negative label and the separate Guide-to-action flow in a disposable Mac fixture. No real send is needed.

## Failure and maintenance

Read the printed goal, rows, expected and returned witness. Replay the row through the corresponding fixture when possible. A wrong match on a reachable row is a product bug. If the producer now emits another form, inspect that code and extend the example set and truth tags. Never change expected results just to get a pass. Document any intentional property change with its product evidence.

Run `git log cae3c05..HEAD -- engine mac` and `git diff cae3c05 -- engine mac`. Trace moved callers and any new writers of the screen data. After a skipped change use /maintain-formal-verification-skill. Advance both revision references only after checking the mapping, reviewing changes and rerunning the check and mutation. Commit verification changes separately.

To confirm sensitivity, copy the engine sources, check script and harness to a temporary tree with the same paths and link its .deps/blood to the compiler. In the temporary decision.blood only, replace `if value == condition {` with `if value == condition || value.ends_with(" $condition") {`. The same command in that tree must reject “Not sent” as evidence for “Sent”. Discard the temporary tree and rerun on the real working tree.
