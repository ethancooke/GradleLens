---
name: gradlelens-analyze
description: "Explain GradleLens slowdowns, task or cache changes and build failures, or implement metrics, matched baselines, comparisons and percentile trends. Use when deciding what the evidence actually supports."
---

# Explain the difference without guessing

Use [AGENTS.md](../../../AGENTS.md), [matching rules](../../../docs/ARCHITECTURE.md) and [metric definitions](../../../docs/TRENDS.md). For missing dependency graphs or cache events, check [what the probes observed](../../../docs/CAPTURE_BASELINE.md) and verify what the installed helper actually records. Check the actual records or fixture behind a claim. If only a chart is available, describe the symptom and the smallest evidence needed to distinguish causes.

1. **Identify the observations.** Name the selected project, ordered tasks, working directory, exclusions, branch, JVM, Gradle, worker and option context, measurement basis, time range, eligible sample count and omissions. Successful comparable runs support a performance verdict. A failed candidate can be inspected against a success without a speed verdict. Matching unknowns do not prove identical inputs.
2. **Choose the reference.** Inspect `BuildInsights.swift` and `BuildComparator.swift`. For a sustained slowdown, exclude all three recent successes from the baseline. Check at least five earlier matches and the documented threshold. Use an actual earlier run near the median for a task comparison. Comparing yesterday's slow build to today's can hide the regression.
3. **Reconcile elapsed change.** Work sums task durations. Busy time is the union of intervals. Overlap equals work minus busy time. Span equals busy time plus internal gaps. A complete client record may also have time before and after the tasks. Use signed deltas, subtract the change in overlap, and reconcile the net change before rounding. Do not label pre-task time as configuration or infer a critical path from overlap.
4. **Trace evidence.** Separate slower executions, lost reuse, new observations, changed inputs and ordering. Check Gradle's reasons against their own execution history. The user-selected comparison may be a different pair. For script/property evidence both launcher runs need tracing and local source previews require matching fingerprints. A repeated flag or script edit alone establishes association.
5. **Give a next check.** State the measured change, supporting observations, uncertainty and a reversible experiment. Example: two 2 s tasks change from parallel to serial. Work stays 4 s, overlap falls 2 s and span rises 2 s. Inspect ordering and workers before attributing a compiler slowdown.

For tests, compare independent same-name cases in different suites against a genuine retry. Trace task, suite, class, method and available stable IDs across collector, snapshots, explorer, history and shared results. Preserve ambiguous attempts and failed observations. A later pass alone cannot erase an independent failure. A restored task contributes no fresh test outcomes. Partial coverage cannot establish that everything passed.

For trends, use one eligible observation per run per metric. Drop unavailable values, preserve measured zeroes, show counts and gaps. Interpolate sorted values at `(n − 1) × p`. For 1…100 expect 50.5, 90.1 and 99.01. Recompute from individual samples for the full range. Keep volume and known-outcome denominators distinct. Task reuse is not a cache hit rate.

For code changes test identical pairs, mismatched scopes, a missing snapshot, failure exclusions and a controlled regression in the [review scenarios](../../../docs/REVIEW_CHECKLIST.md). Keep synthetic and machine evidence distinguishable.
