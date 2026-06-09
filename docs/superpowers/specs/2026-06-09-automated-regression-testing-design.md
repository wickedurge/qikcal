# Automated Regression Testing — Design Spec
_2026-06-09 (updated)_

## Problem

The pipeline has two separate implementations (main app and share extension) that can silently drift apart. Test cases live only in the simulator's in-app TestStore, which is wiped on reinstall and not source-controlled. Running the regression suite requires manually launching the app in debug mode and tapping "Run All."

## Goal

A regression suite that runs with Cmd+U before shipping a new build, covering both code paths, with no manual steps after initial fixture setup.

---

## Current State

An in-app debug suite already exists (TestCase.swift, TestSuiteView.swift, TesterTab inside ContentView.swift). It is gated behind a `debugMode` toggle in Settings. This suite stays in place and is not removed until the Cmd+U target is verified green.

---

## Architecture

### QikCalCore — Local Swift Package

A new local Swift Package at `QikCalCore/` shared by all three targets (main app, share extension, test target). Contains:

- `ParsedEventDetails` — the `@Generable` struct (moved from `ContentView.swift`)
- `runPipelineOnImage(_:statusUpdate:)` — the OCR + AI parsing function (moved from `ContentView.swift`)
- Helpers: `buildDate`, `isRecognisedTime`, `stripMessagingChrome`, `croppingStatusBar` (moved from `ContentView.swift`)

The share extension currently duplicates this logic with its own `CalendarEventDetails` struct and `parseEventDetails` function. Both are deleted; the extension imports `QikCalCore` instead.

```
QikCalCore (Swift Package)
  ParsedEventDetails, runPipelineOnImage,
  buildDate, isRecognisedTime, stripMessagingChrome, croppingStatusBar

Main App        ──imports──▶ QikCalCore
Share Extension ──imports──▶ QikCalCore
QikCalTests     ──imports──▶ QikCalCore  (Cmd+U)
```

### QikCalTests — Swift Testing Target

A new unit test target using Swift Testing (Xcode 17 / iOS 26). Imports `QikCalCore`. Loads fixture images from the test bundle and runs `runPipelineOnImage(_:)` against each one.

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

Fixtures are authored by hand in `fixtures.json`. No in-app export tool is in scope.

---

## Assertion Strategy

Fields are tiered by consequence:

| Field | Tier | Behaviour |
|-------|------|-----------|
| `date` | Hard | Test fails if wrong |
| `startTime` | Hard | Test fails if wrong (when `checkTime: true`) |
| `endDate` | Hard | Test fails if wrong (when non-empty expected) |
| `title` | Advisory | Mismatch printed, test passes |
| `location` | Advisory | Mismatch printed, test passes |

Rationale: dates and times directly determine when an event appears in the user's calendar and cannot be easily corrected after saving. Title and location are visible in the EKEventEditViewController before saving and can be edited by the user with minimal friction.

### Flakiness

Foundation Models is non-deterministic. Date/time fields are factual extractions and stable in practice. If flakiness is observed, the pipeline call can be retried (up to 2×) — deferred until needed.

---

## Cleanup (after Cmd+U is verified)

Once the test target is green:

- Remove `TestCase.swift`, `TestSuiteView.swift` from the main app target
- Remove the `TesterTab` and `DebugView` from `ContentView.swift`
- Remove the `debugMode` Settings toggle
- Remove the in-app `TestStore` UserDefaults key

---

## Automation

- **Trigger**: Cmd+U, run manually before cutting a release build.
- **Not** wired to Cmd+R — keeps the development loop fast.
- **Future option**: Xcode Cloud can run the suite automatically on merge to `main`, if CI is introduced later.

---

## Out of Scope

- UI automation (Photos picker, share sheet, EKEventEditViewController) — Apple-provided screens with no app logic.
- Per-commit automation — suite runtime (~30–60s) makes this impractical during active development.
- Mocking Foundation Models — tests run on the iOS 26 simulator on Apple Silicon (M1+), where the model is available.
- Export Fixtures button — fixtures are authored directly in `fixtures.json`.
