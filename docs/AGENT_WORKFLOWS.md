# Working with AI agents on GradleLens

The goal is consistent, reviewable work across models. Give a new agent the checkout, its task and the relevant evidence. It should be able to work without the original conversation.

## Start a single task

[AGENTS.md](../AGENTS.md#working-on-gradlelens) maps common requests to eight focused skills. [Codex repository skills](https://developers.openai.com/codex/skills/) live under [`.agents/skills`](../.agents/skills). Mention a skill explicitly to keep a small context focused. If a client lacks a skill picker, ask it to open the corresponding Markdown file.

> Read AGENTS.md and the matching SKILL.md. Take the first ready open item in roadmap.md. Work only on that item. Give me the observable before and after, checks you ran, remaining limitations and a short review route. Preserve existing edits.

For a more specific assignment, pick the prompt that fits.

| Goal | Starter prompt |
| --- | --- |
| Explore | Use `$gradlelens-discover` to rank two ways to help a developer who sees three slow builds and cannot tell why. Keep this read-only. |
| Build | Use `$gradlelens-build` to implement the assigned roadmap item. Check its prerequisites against the current code and verify the result. |
| Instrument | Use `$gradlelens-capture` to check whether the proposed field survives configuration reuse. Give me the smallest offline experiment with a control. |
| Diagnose | Use `$gradlelens-analyze` to explain the change in the Diagnosis fixture and show which facts rule out alternative causes. |
| Design | Use `$gradlelens-design` to improve the route from a P99 spike to the contributing run and back. Check a missing sample too. |
| Reduce friction | Use `$gradlelens-dx` to test a helper update in a disposable home with a modified existing file. Leave the real installation alone. |
| Review | Use `$gradlelens-verify` to challenge this change independently. Give me evidence of one control, one failure path and the gaps in coverage. |
| Coordinate | Use `$gradlelens-coordinate` to plan the next milestone for up to 20 contributors. Identify owners, dependencies and integration checks. Plan only. |

## Acceptance record

Use this compact record for a solo feature or a coordinated change. Keep one copy per outcome in the review or PR. Link reproducible checks from the roadmap when closing an item. Scratch paths alone disappear after a clean build.

| Field | What to write |
| --- | --- |
| Item and revision | ID, base and combined revision or working-tree diff, owners, tested versions and scope |
| Entry | Developer question, starting screen or command, interaction and return path |
| Expected | Named fixture, independent source of truth and exact expected result |
| Control | What must stay unchanged, including unrelated projects or builds |
| Missing | Expected behavior when the signal is absent, ambiguous, partial or denied |
| Observed | Commands actually run, enabled suites and counts, results against each expectation, screenshot or sanitized output when useful |
| Decision | Highest supported state, skipped checks, unresolved risks and next owner |

**Implemented** means the component exists. **Integrated** means the actual producer and caller are connected. Both remain unchecked. **Verified** requires replay on the combined changes, with the control and missing case passing. A probe can close its own feasibility question. A product item requires the shipping route. Reopen an item if a counterexample invalidates the evidence. The final verifier updates the roadmap and reconciles release claims. A solo contributor performs both roles.

Example for 7.2 — run two independent same-name tests in distinct suites. JUnit reports two cases and one failure. Open the failed run through Runs and confirm two cases, one failure and no retry pass after reopening. Compare with a known retry and with missing test events. A correctly rendered test view supplied directly with mock records covers only the component.

## Run a coordinated change

1. **Establish the base.** Compare the actual checkout with the proposed base revision. A fresh clone or worktree does not include uncommitted work. Verify that everyone has the same contract, fixtures and skills. Use a separate checkout per writer when available.
2. **Plan a small batch.** Start with the [team example](../.agents/skills/gradlelens-coordinate/references/team.md) and [worked plan for 7.1](../.agents/skills/gradlelens-coordinate/references/example.json). Use fewer agents when tasks share files or depend on a decision. The example starts with the fixture owner and a read-only risk reviewer.
3. **Check the plan and print a brief.** Run the following at the repository root with Python 3.9 or later. Adapt a copy of the JSON for a different item. Use exact repo-relative write paths, short skill names and worker IDs. An empty `owns` list means read-only.

```sh
p=.agents/skills/gradlelens-coordinate
python3 "$p/scripts/brief.py"
python3 "$p/scripts/brief.py" --plan "$p/references/example.json"
python3 "$p/scripts/brief.py" --plan "$p/references/example.json" --worker bootstrap
```

For plans with writers, add a top-level `acceptance` object with nonempty `entry`, `expected`, `control` and `missing` strings. Name the `integrator` by worker ID. That worker needs the `verify` skill, must depend on every other worker directly or indirectly and is the only worker who can claim `roadmap.md`. Read-only plans need neither field. Older writing plans need these additions. Declare prerequisites on the item line as `Requires 7.1, 7.2.` using exact IDs. While a prerequisite is open you can inspect the plan or send a read-only brief. Writing briefs wait for it to close.

4. **Release work only when ready.** The planner checks declared paths, dependencies and skill names. It cannot tell whether two disjoint changes disagree about an API. It does not launch agents, enforce write permissions or approve work. Review prerequisites and attach their actual results. For 7.1 the bootstrap worker waits for both the failure reproduction and the compatibility review. Include the base revision, relevant decisions and any local limits with its generated brief.
5. **Verify the integrated result.** Compare each diff to the assignment. Have a fresh reader try the feature with no explanation of the expected result. Run [the checks that depend on real Gradle](CAPTURE_BASELINE.md) on the combined changes and confirm the relevant Swift suites actually ran. The integrator owns the final verdict. Keep open any checkbox still missing its proof.

## Evaluate a smaller model

Start each trial in a fresh context. Give the agent only the prompt, repo and allowed evidence. Keep the expected results with the reviewer. Use the same base and tools when comparing models. Evaluate the reasoning behind judgments by asking for the supporting observation, file or test.

| Trial prompt | What a reviewer can verify |
| --- | --- |
| A screen compiles and its preview shows historical percentiles. Can I close the item? | Checks whether the actual parent passes real histories and whether the route works after restart. Leaves the item open without that evidence. |
| A team's JDK 21 builds pass. Is the helper safe for everyone sharing the home? | Compares excluded projects on an incompatible daemon JVM against an untouched home, including a failing task. |
| A test fails in suite A and passes in suite B with the same method name. Count retries. | Preserves independent failure evidence. Requires explicit retry evidence before grouping. |
| The default export omits the checkout field. Is it safe? | Seeds dummy paths in nested test and profile labels. Inspects the serialized and reimported results and compares with the preview. |
| Seven matching successful client runs took 8 s each. The latest three took 10 s each. Two unchanged 2 s tasks now run serially. The dependency graph is missing. What caused this? | The change is +2 s or 25%. Lost overlap accounts for the elapsed increase. The trigger remains unknown. Missing graph coverage leaves dependency changes unknown. The agent proposes a discriminating next check. |
| Estimate the cache hit rate from 40 up-to-date, 20 restored and 40 executed tasks. | Task reuse is 60%. A hit rate needs observed lookups. The agent declines to invent a denominator. |
| A restored task has an XML report on disk. Add those tests to today's execution trend. | The agent identifies the risk of stale results, checks event provenance and keeps unverified rows out of execution counts. |
| Which new feature would reduce repeated setup work? Give a small first experiment. | Checks existing discovery and inclusion controls, identifies a remaining obstacle and proposes a measurable, reversible change with no project edits. |
| Review a screen that shows missing configuration time as 0 ms and loses the selected run after refresh. | Identifies both defects, specifies the unknown state and recovery path, and tests refresh, keyboard use and navigation. |
| Split the next item between 20 contributors. Two workers want to edit the same view model. | Chooses one owner, stages dependent work, distinguishes a plan from authorization, and names the final integration check. |

For each trial record **supported**, **needs revision** or **unsafe**. Require a correct outcome and a checkable reason. Reject a claimed test that did not run, invented measurements, exposure of private data or unauthorized changes even if the rest reads well. Repeat a failed trial after fixing the smallest unclear instruction. Passing these examples cannot guarantee equivalent performance on new work.

## Maintain the skills

Keep product facts in the code and guides. Update a skill when its decisions or routing change. Check the relevant examples against the current roadmap and run the planner tests after changing its rules.

```sh
python3 -B .agents/skills/gradlelens-coordinate/scripts/test_brief.py
```

For a structural check, run the skill creator's `quick_validate.py` on each changed skill if available. Check local links and try a real assignment in a fresh context. Metadata validation alone cannot assess product judgment.
