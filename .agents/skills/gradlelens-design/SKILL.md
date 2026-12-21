---
name: gradlelens-design
description: "Design, implement or critique GradleLens macOS UI and UX, including navigation, timelines, charts, diagnostics, empty states and accessibility."
---

# Design for a developer between builds

Start with [AGENTS.md](../../../AGENTS.md), [design principles](../../../docs/PRINCIPLES.md) and the closest current screen. Identify the user's question and what they should be able to point to within 30 seconds. Review the existing route before adding new navigation.

## Shape the investigation

- A slow build opens with a plain-language finding, magnitude, comparison scope and evidence. Offer one useful next move such as reviewing the typical run or inspecting a task. Keep details expandable. Example: “Checkout validation took 1.6 s longer. It also stopped overlapping with catalog validation.” Show both observations without summing them as independent savings.
- A failure leads with what failed and the next inspectable location. Separate a task failure, configuration failure, client exit and unavailable result. Give a safe route to the original evidence. A selected log stays visibly separate.
- A trend point leads to its contributing runs and the same filters on return. State the metric, unit, sample count, interval, baseline and exclusions close to the value. Label simulated data. Show a gap for missing observations and a warning for sparse tails. Make useful detail accessible without hover.
- Show distinct states for no matching data, capture disabled, unsupported source, partial evidence, loading and an actual zero. Give recovery instructions that fit that state. Disclose what enabling deeper collection saves before the user acts.

## Verify the route

Start from the running app's Overview, Runs, Trends or Settings. Name the control that opens the feature and the action that gets back. Verify a real record and the same action with missing evidence. Inspect the parent call site for default-empty histories or freshly recreated selection state. Refresh, switch builds, then return. Distinguish testing an isolated view's layout from reaching it through the installed app. For a deep link test cold and warm opens in the packaged app.

## Implement and inspect

Follow the native SwiftUI patterns in `RunComponents.swift`, `BuildDetailView.swift`, `BuildCompareView.swift` and `TrendView.swift` as relevant. Keep selection in the existing view model. Prefer native controls, readable hierarchy, aligned values, selectable paths and consistent duration formatting. A background import should preserve selection and scroll context. Give every status a text equivalent. Check focus order, keyboard activation, VoiceOver descriptions, contrast, resizing, long module names and light/dark appearance.

For an isolated trends review use `swift run GradleLens --sample-trends`. For true slowdown and failure paths use the printed review command from [BuildLab](../../../docs/REVIEW_CHECKLIST.md). Check back navigation after drilling in. Exercise a negative state. Inspect a rendered view or screenshot when possible and add view-model tests for state transitions. Report what you saw separately from what you only compiled. Include a short review route and expected finding. Keep private project data out of screenshots.
