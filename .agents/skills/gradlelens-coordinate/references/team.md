# Planning a team of up to 20

Treat this as capacity planning. One developer can take several roles. Give each worker the same verified baseline and only the relevant decisions and test inputs. Do not split work just to occupy every slot. Use [the example plan](example.json) for helper compatibility (7.1). The fixtures and compatibility tests are proposed paths. Inspect the tree and reconcile the proposal before editing.

## Example allocation for a larger release

The first few people settle what is observable. Later contributors can work concurrently once their upstream decisions are accepted. The table illustrates responsibilities. Turn each selected role into exact write paths before assignment.

| Slot | Responsibility | Evidence needed before integration |
| --- | --- | --- |
| 01 | Product lead and roadmap owner | Scoped user question, milestone, exclusions and decision criteria |
| 02 | Contract owner | Field semantics, versions, consent and representative payloads |
| 03 | Gradle feasibility | Public API probe with a control and a counterexample |
| 04 | Privacy reviewer, read only | Data flow, sensitive surfaces and negative checks |
| 05 | UX investigation, read only | Current route, friction and a measurable first diagnosis |
| 06 | Fixture owner | Known change and unchanged control in disposable projects |
| 07 | Init script owner | Event coverage and build parity on the tested matrix |
| 08 | Launcher owner | Session matching, client timing and unchanged exit behavior |
| 09 | Decoder owner | Valid, corrupt, partial, older and future envelopes |
| 10 | History owner | Atomic migration, source cleanup and restart |
| 11 | Indexing owner | Repeat import, unsupported evidence and no silent duplicates |
| 12 | Comparison owner | Same-scope baseline and withheld verdict for an unfair comparison |
| 13 | Metrics owner | Independent arithmetic and coverage counts |
| 14 | View-model owner | Stable selection and correct cancellation after refresh |
| 15 | Run detail owner | Direct explanation, evidence limits and a useful next action |
| 16 | Comparison screen owner | Consistent A/B direction, navigation and keyboard behavior |
| 17 | Setup and recovery owner | Temporary-home install, exclusion, upgrade and safe removal |
| 18 | Independent evaluator, read only | Try to falsify claims using a fresh fixture and the combined change |
| 19 | Documentation owner | Replayed instructions, privacy disclosure and manual checklist |
| 20 | Integrator | Shared wiring, integration order, combined checks and release decision |

**Start** with roles 01–06 as needed. Evidence probes influence the contract. Before choosing production fields, resolve uncertain API access and agree on compatibility and fixtures. A coordinator records this decision once and supplies it to every dependent worker.

**Build** roles 07–17 against accepted interfaces. A mock can unblock UI work but cannot prove integration. Give tests the same ownership treatment as production code. Reserve shared views, app routing, build manifests and CI for a named owner. If two changes need the same file, combine them or use separate plans with an integration checkpoint.

**Finish** with roles 18–20 and the roadmap owner. The evaluator starts from the developer's question and sees the evidence without being told the expected diagnosis. Return regressions to the responsible owner, rerun affected checks after fixes, then report only verified coverage.

## Handoff example

> Assignment 7.1, bootstrap. Record the revision and changed paths. Attach the clean and installed results for each daemon JVM, including the excluded sibling. Give the integration owner the previous digest, any unmet coverage and the exact replay commands. The health owner still needs to demonstrate recovery from the actual app.

In the example, fixtures and risk analysis start independently. Health depends on the risk analysis. Bootstrap waits for both initial results. Integration depends on health and bootstrap. Reconcile the installation paths before running the combined matrix. A green bootstrap test alone leaves the workflow open.

Do not paste example results as observed evidence. In each real handoff include the base revision and relevant uncommitted inputs, exact paths changed, accepted interface, executed checks, expected vs observed results, risks and next owner. Flag any unapproved new field or ownership change before it reaches other workers.
