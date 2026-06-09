# Automated Regression Testing — Design Spec
_2026-06-09_

## Problem

The pipeline has two separate implementations (main app and share extension) that can silently drift apart. Test cases live only in the simulator's TestStore, which is wiped on reinstall and not source-controlled. Running the regression suite requires manually launching the app in debug mode and tapping "Run All."

## Goal

A regression suite that runs with Cmd+U before shipping a new build, covering both code paths, with no manual steps after initial fixture setup.

---

## Architecture

### QikCalCore — Local Swift Package

A new local Swift Package at `QikCalCore/` shared by all three targets (main app, share extension, test target). Contains:

- `ParsedEventDetails` — the single `@Generable` struct (replaces the share extension's duplicate `CalendarEventDetails`)
- `runPipeline(image:)` — the OCR + AI parsing function (replaces both `runPipelineOnImage` in the main app and `parseEventDetails` in the share extension)
- Helpers: `buildDate`, `isRecognisedTime`, `stripMessagingChrome`, `croppingStatusBar`
- Comparison logic: `compareResult`, `TestExpectation`, `FieldResult`, `TestResult`

Both the main app and share extension shed their duplicated copies and import `QikCalCore`.

### QikCalTests — Swift Testing Target

A new test target using Swift Testing (Xcode 17 / iOS 26). Imports `QikCalCore`. Loads fixture images from the test bundle and runs `runPipeline(image:)` against each one.

---

## Fixtures

Test images are stored at `Tests/Fixtures/Images/` and bundled as resources in the `QikCalTests` target. A `Tests/Fixtures/fixtures.json` manifest declares expected values per image:

```json
[
  {
    "image": "coffee_with_joe.jpg",
    "date": "2026-06-15",
    "startTime": "14:00",
    "checkTime": true,
    "endDate": "",
    "title": "Coffee with Joe",
    "location": ""
  }
]
```

Fields with empty strings are not checked. `checkTime: false` skips time assertion entirely.

### Fixture Migration

An **Export Fixtures** button in the debug UI writes the current TestStore to a JSON file (matching the `fixtures.json` schema) that can be saved to the project. This avoids re-entering expected values that already exist in the app.

---

## Assertion Strategy

Fields are tiered by consequence:

| Field | Tier | Behaviour |
|-------|------|-----------|
| `date` | Hard | Test fails if wrong |
| `startTime` | Hard | Test fails if wrong (when `checkTime: true`) |
| `endDate` | Hard | Test fails if wrong (when non-empty expected) |
| `title` | Advisory | Mismatch logged, test passes |
| `location` | Advisory | Mismatch logged, test passes |

Rationale: dates and times directly determine when an event appears in the user's calendar and cannot be easily corrected after saving. Title and location are visible in the EKEventEditViewController before saving and can be edited by the user with minimal friction.

### Flakiness

Foundation Models is non-deterministic. Date/time fields are factual extractions and stable in practice, but occasional flakiness is possible. If it becomes a problem, the pipeline call can be retried (up to 2×) and results compared — deferred until observed.

---

## Automation

- **Trigger**: Cmd+U, run manually before cutting a release build.
- **Not** wired to Cmd+R — keeps the development loop fast.
- **Future option**: Xcode Cloud can run the suite automatically on merge to `main`, if CI is introduced later.

---

## Out of Scope

- UI automation (Photos picker, share sheet, EKEventEditViewController) — these are Apple-provided screens that don't contain app logic and are not affected by code changes.
- Per-commit automation — suite runtime (~30–60s for a typical fixture set) makes this impractical during active development.
- Mocking Foundation Models — tests run on the iOS 26 simulator on Apple Silicon (M1+), where the model is available.
