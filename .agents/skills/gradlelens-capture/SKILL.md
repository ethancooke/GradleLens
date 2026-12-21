---
name: gradlelens-capture
description: "Work on GradleLens init scripts, launcher, probes, report schemas, indexing and SQLite history. Use when changing how Gradle events become stored evidence or assessing capture feasibility."
---

# Preserve a faithful invocation

Read [AGENTS.md](../../../AGENTS.md), [run evidence and retention](../../../docs/ARCHITECTURE.md) and [privacy](../../../PRIVACY.md). Check the current producer and decoder before choosing a field. For API feasibility start with [local probe results](../../../docs/CAPTURE_BASELINE.md).

## Describe the field before collecting it

Record its question, signal, source, scope (invocation, build, project, configuration, task or attempt), identity, unit, lifetime, availability, redaction and compatible versions. Choose a known value, a negative control and a case where the observer has no access. Show what the developer sees in each case.

- Automatic capture uses a user-home init script. Keep project files untouched. An optional bundled collector must work offline through that entry point. A different package format does not unlock new public APIs.
- Prefer public Gradle APIs verified on the repo matrix. Test unfamiliar callbacks in `Scripts/Probes/` with a disposable fixture. Compare control and observed exits, warnings, outputs, selection and configuration reuse. Never resolve a configuration, request an artifact or execute extra project code to fill a missing field.
- Treat configuration as replayable. Create run identity at execution, keep runtime evidence out of cached parameters, and expect asynchronous completion events. Verify warm reuse, a failure with no tasks, concurrent clients, composite builds, excluded projects and failed writes. A broken observer must leave the Gradle result intact.
- Automatic inclusion checks use the current canonical project list. Check the launcher override separately. Never test installation in the real Gradle home by default.

## Verify the shipped pair

The Java sources live in [packaging-lab](../../../Scripts/Probes/packaging-lab/src/com/gradlelens/collector). The app ships [the bootstrap and prebuilt JAR](../../../Sources/GradleLensCore/Resources). Assign one rebuild owner. Use [build-collector.sh](../../../Scripts/Probes/packaging-lab/build-collector.sh) with a scratch output first and compare decompressed class entries. Check collector version, installer recognition of previously shipped digests and launcher behavior after an upgrade. Never replace a user's helper during testing.

Bootstrap class loading precedes inclusion. An unsupported daemon JVM can fail even an excluded project. Exercise the installed pair with supported and incompatible JVMs, missing or damaged artifacts and an excluded sibling. Check a clean control and preserve both success and failure exits.

## Protect boundaries

At the original contract, schema 1 is legacy, schema 2 is work evidence and schema 3 wraps a schema 2 event with client timing and exit. Verify these in `EventParser.swift`. The nested run UUID identifies history. The staging UUID associates a launcher session. Milliseconds enter JSON and seconds enter Swift. Preserve work failure and final client status separately. HTML profiles and manually selected files cannot be attached by timestamp.

For a new field, distinguish absent, disabled, partial, observed empty and observed nonempty as applicable. Keep unsupported versions visible as import issues. When normalizing differently, change the index stamp and test reimport, old snapshots with no source, duplicate IDs, transaction rollback and reopening the database. Report schema, collector version, normalization stamp and SQLite user version serve different purposes. Change only those required.

## Known traps to exercise

- Reuse can skip callbacks entirely. A configuration timestamp can be stale. An active flag cannot establish a hit.
- A task can have both restoration and up-to-date flags. Prioritize restoration. An execution does not prove a cache lookup.
- A restored JUnit file can accompany zero new test events. Repeated names alone do not establish retry intent. Preserve individual attempts and task scope.
- A graph with zero edges was observed. No callback leaves coverage unknown. Never diff missing coverage as removal. Keep requested and selected versions separate per configuration.

Use allowlisted categories and bounded inputs. Seed a fake secret and check reports, snapshots and any export. Keep raw values, source text, exception bodies, URLs and console streams out of default capture. Follow [verification](../gradlelens-verify/SKILL.md) before making a compatibility claim. Record limitations even if the happy path works.
