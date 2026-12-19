# Reading Trends

Choose a command in **Trends**, then select the range, time grouping, branch and measurement source. Choose a metric in the chart or click a row in the percentile table. **Inspect task** charts one exact task path. A task's duration includes its checks and any output restoration.

## Try a reproducible sample

Click **Sample trends** in the toolbar or **Explore sample trends** in the project menu. The sample creates an isolated in-memory history of 4,032 simulated runs on 21 completed local days. It is regenerated when the sample opens. It never registers a real project, installs a helper, executes Gradle or imports into the normal database. From a source checkout, use `swift run GradleLens --sample-trends`.

1. Select **:app:assembleDebug** and **Day**. Look for a jump in the middle of the chart. Switch to **Before first task**, **Executed task time** and **Task reuse** to see which measurements moved together.
2. Return to **Build time**. The median recovers near the end. The slowest runs still get worse. Select a late P99 point and choose **Show runs**, then **Highest value**. Open a slow run and inspect **:core:compileKotlin**. Use **Back to Trends** to return.
3. Compare with **:app:testDebugUnitTest** and **clean build**. Choose **:app:bundleRelease** for a separate example of measurements available from HTML profiles, including project configuration.
4. Compare day and week grouping. The full-range table stays the same. The chart recalculates each interval from its own observations.
5. Close the sample to see your own projects. For real Gradle evidence, use [BuildLab](REVIEW_CHECKLIST.md).

## How to interpret the numbers

- **P50** is the median. **P90** and **P99** describe the upper end of the distribution. With small samples P99 can approach the largest observation, and with one observation all three values are identical. Treat these as descriptions of the selected data.
- Each metric has one value per contributing run. Missing values are omitted. A complete task list with no restored tasks contributes zero restored tasks. Missing task evidence contributes no task count. A task that was never observed contributes no duration for that task.
- Values are sorted. For percentile fraction p, interpolate between neighboring values at zero-based position (n − 1) × p. For values 1 through 100 the results are 50.5, 90.1 and 99.01. Counts can be fractional after interpolation. The table uses all individual observations in the selected range. Interval percentiles are never averaged.
- Grouping uses the local calendar and run start time. Gaps stay disconnected. A single populated interval shows individual observations with percentile reference lines. **Build volume and outcomes** counts every record in the selection. The failure rate excludes unknown outcomes.
- Automatic duration matching uses the most recent eligible success. Its branch, measurement basis, command and recorded settings define which other successes qualify. With **All branches**, the volume includes other branches and the timing chart names the matched branch. Select a specific branch to change the reference. See [matching rules](ARCHITECTURE.md).
- A launcher capture measures client time. Automatic capture provides task span only. Task work sums overlapping durations. Busy time counts overlap once. The intervals before the first task and after the last are broad client measurements. They do not isolate initialization or configuration.
- **Task reuse** is the share of executed, restored and up-to-date task observations that were restored or up to date. It cannot tell you the cache hit rate among cacheable tasks, saved execution time or the cost of a cache lookup.
- HTML profiles give a separate descriptive distribution. Select **Profile total** under Source when a command has mixed sources. Failed profiles are excluded from timings. Unknown outcomes remain visible and might include failures. HTML and JSON can both describe one invocation. Use a single source for volume when recording both.

The design draws on [Develocity build performance trends](https://develocity.ai/blog/build-performance-trends/) and [Performance Insights](https://develocity.ai/product/performance-insights/). The local calculations use GradleLens evidence and the percentile convention above. Cache savings, classified cache misses, dependency download times and exact non-cacheable execution costs require additional evidence.
