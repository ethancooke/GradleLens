<h1 align="center">
  <img src="Resources/AppIcon-source-1024.png" width="64" height="64" alt=""><br>
  GradleLens
</h1>

<p align="center">
  <strong>Find failed tasks, compare Gradle builds and track slowdowns on your Mac.</strong><br>
  Native macOS app. Local history. No account, server or telemetry.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#try-the-sample">Try the sample</a> ·
  <a href="docs/GETTING_STARTED.md">Getting started</a> ·
  <a href="PRIVACY.md">Privacy</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/trends-dark.png">
  <img src="docs/images/trends-light.png" width="100%" alt="GradleLens showing 21 days of simulated assembleDebug builds. The median returns to about 18 seconds while daily P99 climbs above 50 seconds.">
</picture>

**The median recovered. Why are some builds still taking over 50 seconds?** Select a spike in **Trends** to see the runs behind it, then inspect the tasks that took the longest.

## Install

GradleLens runs on **Apple Silicon Macs with macOS 14 or later**. Download the disk image from [Releases](https://github.com/ethancooke/GradleLens/releases), open it and drag **GradleLens** into Applications.

This README describes the current checkout. To try features that haven't reached a packaged release, [build from source](#build-from-source).

## Try the sample

Open **Sample trends** in the toolbar to explore 4,032 simulated runs across 21 days. The sample runs in memory, keeps your project history separate and requires no Gradle installation.

1. Select `:app:assembleDebug` and group by **Day**. The blue P50 line shows the median. The orange P99 line shows how long it took 99% of matching builds to finish.
2. Select the highest orange point near the end of the chart. Choose **Show runs**, then **Highest value**.
3. Open a slow run and inspect `:core:compileKotlin`. Use **Back to Trends** to compare **Build time**, **Executed task time** and **Task reuse**.

The [Trends guide](docs/TRENDS.md) explains how GradleLens calculates P50, P90 and P99, matches successful builds and handles missing measurements.

## Use your own projects

Open **Manage projects** to find recent Android Studio or IntelliJ projects, watch a folder or add a project manually. Check the projects you want to follow and choose **Apply**. Uncheck a project to pause collection and keep its history.

| What you want to see | How to collect it |
| --- | --- |
| End-to-end build time and final exit status | Choose **Capture a run** and run the copied command in Terminal from the project root. Repeat the same command to establish a baseline. |
| Task timings and outcomes from everyday IDE and terminal builds | Enable automatic capture in **Manage projects** and install the optional helper. GradleLens imports new reports while the app is open. |
| Phase timings from existing builds | Open a project with Gradle HTML reports from `./gradlew --profile build`. Profile timings appear separately in Trends. |

**The app never starts Gradle.** The optional helper loads in every build that uses the selected Gradle home, even when the app is closed. It writes automatic reports only for checked project roots. See [capture setup and compatibility](docs/GETTING_STARTED.md) and [what stays on disk](PRIVACY.md).

### Investigate a run

- **Runs** shows the failing task, recorded execution reasons and overlapping work. Inspect a console log or JUnit XML file in memory for more detail.
- **Compare** shows changes since the previous matching success. Pin a baseline to compare two runs manually. GradleLens flags differences that make a timing comparison unreliable.
- **Trends** charts build volume, outcomes and percentiles by command, branch and time interval. Select an individual task to follow it across builds.
- **Workspace now** shows the current Git state, project structure and local build cache inventory.

## Build from source

Use Xcode 26 or later with Swift 6.2 or newer.

```sh
git clone https://github.com/ethancooke/GradleLens.git
cd GradleLens
swift run GradleLens --sample-trends
```

Run `swift run GradleLens` for the normal app, `swift test` for the test suite or `xed .` to open the package in Xcode.

### Verify capture with real builds

With JDK 21 and a compatible Gradle distribution on your path, run the two-module [BuildLab](Examples/BuildLab) fixture.

```sh
Scripts/test-capture.sh
```

The script uses an isolated Gradle home, exercises cache reuse and changed inputs, and triggers three intentional failures. It prints a command to open the results with an in-memory history. Follow the [review checklist](docs/REVIEW_CHECKLIST.md) to verify each scenario.

[![Build](https://github.com/ethancooke/GradleLens/actions/workflows/build.yml/badge.svg)](https://github.com/ethancooke/GradleLens/actions/workflows/build.yml)

[Architecture](docs/ARCHITECTURE.md) · [Development](docs/DEVELOPMENT.md) · [Signing and releases](docs/RELEASING.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

Licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE).
