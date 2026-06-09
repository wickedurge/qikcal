# QikCalCore + Cmd+U Regression Tests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extract shared pipeline code into a local `QikCalCore` Swift Package, wire it into all three targets, and add a `QikCalTests` unit test target that runs the OCR+AI pipeline against fixture images on Cmd+U.

**Architecture:** A local Swift Package at `QikCalCore/` exposes `ParsedEventDetails`, `runPipelineOnImage`, and helpers as public API. The main app and share extension both import it (removing the current duplication). A new `QikCalTests` unit testing bundle imports `QikCalCore` and runs parameterized Swift Testing tests against images in `Tests/Fixtures/`. The in-app debug suite stays untouched until Cmd+U is verified green.

**Tech Stack:** Swift 5.0 (project setting), iOS 26.5 deployment target, Swift Package Manager, Swift Testing (`@Test`, `#expect`), FoundationModels (`@Generable`), Vision

---

### Task 1: Create QikCalCore Swift Package files

No Xcode required yet — just create the files on disk.

**Files:**
- Create: `QikCalCore/Package.swift`
- Create: `QikCalCore/Sources/QikCalCore/Pipeline.swift`

- [ ] **Step 1: Create the package directory structure**

```bash
mkdir -p QikCalCore/Sources/QikCalCore
```

- [ ] **Step 2: Write Package.swift**

Create `QikCalCore/Package.swift`:

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QikCalCore",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "QikCalCore", targets: ["QikCalCore"]),
    ],
    targets: [
        .target(name: "QikCalCore")
    ]
)
```

> If `.iOS(.v26)` doesn't compile, replace with `.iOS("26.0")`.

- [ ] **Step 3: Write Pipeline.swift**

Create `QikCalCore/Sources/QikCalCore/Pipeline.swift` with the full public API (copied and made public from `qikcal/ContentView.swift`):

```swift
import Foundation
import UIKit
import Vision
import FoundationModels

// MARK: - Model

@Generable
public struct ParsedEventDetails {
    @Guide(description: "The title or subject of the event, e.g. 'Coffee with Joe'")
    public var title: String
    @Guide(description: "The date of the event in YYYY-MM-DD format. If relative (e.g. 'tomorrow'), resolve using today's date provided in the prompt.")
    public var date: String
    @Guide(description: "The event start time in HH:mm 24-hour format. Only extract if the message body contains a time explicitly tied to the event — it will almost always follow a word like 'at', 'by', 'around', 'from', or 'starting'. Informal formats are fine: '425 pm' → '16:25', 'noon' → '12:00', '2pm' → '14:00'. Ignore all other numbers: message send timestamps ('Today 2:30 PM'), device status bar times, phone numbers, addresses. If uncertain, output empty string.")
    public var startTime: String
    @Guide(description: "ONLY for multi-day events spanning more than one calendar day, the last date in YYYY-MM-DD format. Must be a DIFFERENT date from the start date. Leave empty string for single-day events.")
    public var endDate: String
    @Guide(description: "The location or venue name, e.g. 'Joes Coffee Shop' or 'Central Park'. Leave empty string if not mentioned.")
    public var location: String
    @Guide(description: "Any extra notes or context from the message worth preserving.")
    public var notes: String
}

// MARK: - Pipeline

public func runPipelineOnImage(_ image: UIImage, statusUpdate: ((String) -> Void)? = nil) async throws -> ParsedEventDetails {
    guard let cgImage = image.cgImage else {
        throw NSError(domain: "QikCalCore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't get CGImage"])
    }

    statusUpdate?("Extracting text...")
    let rawText = try await extractText(from: croppingStatusBar(from: cgImage))
    let cleanedText = stripMessagingChrome(rawText)

    statusUpdate?("Parsing event...")
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    let today = formatter.string(from: Date())
    let weekdayFormatter = DateFormatter()
    weekdayFormatter.dateFormat = "EEEE"
    let todayWeekday = weekdayFormatter.string(from: Date())

    let session = LanguageModelSession {
        """
        You are a calendar assistant. Extract event details from the provided message text.
        Today's date is \(today) (\(todayWeekday)).
        When resolving day names like "Tuesday" or "next Friday", count forward from today to the next occurrence of that day. For example, if today is Monday June 8, then "Tuesday" = June 9, "Wednesday" = June 10, "next Monday" = June 15. Always pick the soonest upcoming occurrence unless "next" is specified.
        If information is missing (e.g. no location or no end date), use an empty string for that field.
        For multi-day events like 'August 7 to 9', set date to the first day and endDate to the last day.
        For startTime: only extract a time if it is explicitly tied to the event in the message body, typically preceded by words like "at", "by", "around", "from", or "starting". Any time that appears without that kind of contextual link — such as a message send timestamp, a device clock reading, or a standalone number — must be ignored. When in doubt, output empty string.
        Focus only on the message body content. Ignore all messaging app UI elements: contact names, timestamps, delivery status, and any other chrome.
        """
    }

    let response = try await session.respond(
        to: "Extract the calendar event details from this message:\n\n\(cleanedText)",
        generating: ParsedEventDetails.self
    )

    return response.content
}

// MARK: - Helpers

public func extractText(from cgImage: CGImage) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
        let request = VNRecognizeTextRequest { request, error in
            if let error { continuation.resume(throwing: error); return }
            let text = (request.results as? [VNRecognizedTextObservation])?
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n") ?? ""
            continuation.resume(returning: text)
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do { try handler.perform([request]) }
        catch { continuation.resume(throwing: error) }
    }
}

public func croppingStatusBar(from image: CGImage) -> CGImage {
    let cropFraction = 0.08
    let cropY = Int(Double(image.height) * cropFraction)
    let rect = CGRect(x: 0, y: cropY, width: image.width, height: image.height - cropY)
    return image.cropping(to: rect) ?? image
}

public func isRecognisedTime(_ s: String) -> Bool {
    guard !s.isEmpty else { return false }
    let t = s.trimmingCharacters(in: .whitespaces)
    let hallucinations = ["00:00", "0:00", "noon", "midnight", "morning", "evening", "afternoon"]
    if hallucinations.contains(t.lowercased()) { return false }
    if t.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { return true }
    let lower = t.lowercased()
    return lower.hasSuffix("am") || lower.hasSuffix("pm")
}

public func stripMessagingChrome(_ text: String) -> String {
    let noisePatterns: [String] = [
        #"^iMessage$"#,
        #"^Today \d{1,2}:\d{2} [AP]M$"#,
        #"^Yesterday \d{1,2}:\d{2} [AP]M$"#,
        #"^Delivered$"#,
        #"^Read$"#,
        #"^Sent$"#,
    ]
    return text
        .components(separatedBy: "\n")
        .filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !noisePatterns.contains { pattern in
                trimmed.range(of: pattern, options: .regularExpression) != nil
            }
        }
        .joined(separator: "\n")
}

public func buildDate(dateString: String, timeString: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")

    if !dateString.isEmpty && !timeString.isEmpty {
        let is24Hour = timeString.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil
        if is24Hour {
            formatter.dateFormat = "yyyy-MM-dd H:mm"
            if let date = formatter.date(from: "\(dateString) \(timeString)") { return date }
        }
        for fmt in ["yyyy-MM-dd h:mm a", "yyyy-MM-dd h:mma", "yyyy-MM-dd ha"] {
            formatter.dateFormat = fmt
            if let date = formatter.date(from: "\(dateString) \(timeString)") { return date }
        }
    }

    if !dateString.isEmpty {
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: dateString) { return date }
    }

    return Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
}
```

- [ ] **Step 4: Commit**

```bash
git add QikCalCore/
git commit -m "feat: add QikCalCore Swift Package with public pipeline API"
```

---

### Task 2: Add QikCalCore to the Xcode project

**Do these steps in Xcode — no code changes.**

- [ ] **Step 1: Add the local package**

In Xcode:
1. File > Add Package Dependencies...
2. Click **Add Local...** (bottom-left of the sheet)
3. Navigate to `QikCalCore/` inside the project folder and click **Add Package**
4. In the "Add to Target" sheet, check **qikcal** (the main app) and click **Add Package**

You should see `QikCalCore` appear under "Package Dependencies" in the Project Navigator.

- [ ] **Step 2: Link QikCalCore to the share extension**

In Xcode:
1. Select the `QikCalExtension` target in the project editor
2. Go to **General** tab > **Frameworks, Libraries, and Embedded Content**
3. Click **+** > search for `QikCalCore` > click **Add**

- [ ] **Step 3: Verify both targets link the package**

Check that both `qikcal` and `QikCalExtension` targets show `QikCalCore` in their Frameworks list. No commit needed for this step — the project file change is saved automatically by Xcode.

- [ ] **Step 4: Commit the project file**

```bash
git add qikcal.xcodeproj/project.pbxproj
git commit -m "chore: link QikCalCore package to qikcal and QikCalExtension targets"
```

---

### Task 3: Refactor ContentView.swift

Remove pipeline code that now lives in QikCalCore. Add `import QikCalCore`.

**Files:**
- Modify: `qikcal/ContentView.swift`

- [ ] **Step 1: Add import and remove duplicated declarations**

In `qikcal/ContentView.swift`:

1. Add `import QikCalCore` after the existing imports at the top of the file.

2. Delete the entire `// MARK: - Shared Model` section (the `@Generable struct ParsedEventDetails` block, approximately lines 11–25).

3. Delete the entire `// MARK: - Core Pipeline Logic` section (`runPipelineOnImage` function and its body, approximately lines 350–386).

4. Delete the entire `// MARK: - Helpers` section at the bottom of the file (the four helper functions `extractText`, `croppingStatusBar`, `isRecognisedTime`, `stripMessagingChrome`, `buildDate`, and the `#Preview` block — approximately lines 390–470). Re-add the preview at the end:

```swift
#Preview {
    ContentView()
}
```

The file should now open with:

```swift
import SwiftUI
import PhotosUI
import Vision
import FoundationModels
import EventKit
import EventKitUI
import UIKit
import QikCalCore
```

> `Vision` and `FoundationModels` are no longer used directly in this file after the removal. Remove those two imports if Xcode shows "unused import" warnings.

- [ ] **Step 2: Build and verify**

In Xcode, press **Cmd+B**.

Expected: Build succeeds with no errors. If you see "cannot find type 'ParsedEventDetails' in scope" or similar, it means the import was missed or the QikCalCore package isn't linked to the target — revisit Task 2.

- [ ] **Step 3: Commit**

```bash
git add qikcal/ContentView.swift
git commit -m "refactor: import QikCalCore in ContentView, remove duplicated pipeline code"
```

---

### Task 4: Refactor ShareViewController.swift

Replace the extension's duplicate pipeline implementation with calls to QikCalCore.

**Files:**
- Modify: `QikCalExtension/ShareViewController.swift`

- [ ] **Step 1: Write the new ShareViewController.swift**

Replace the entire file with the following (the `extractImage()` and EventKit UI code stays; everything else is replaced by QikCalCore calls):

```swift
import UIKit
import EventKit
import EventKitUI
import QikCalCore

class ShareViewController: UIViewController {

    private var pendingDetails: ParsedEventDetails?

    // MARK: - UI

    private let containerView: UIView = {
        let v = UIView()
        v.backgroundColor = .systemBackground
        v.layer.cornerRadius = 16
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }()

    private let spinner: UIActivityIndicatorView = {
        let s = UIActivityIndicatorView(style: .large)
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }()

    private let statusLabel: UILabel = {
        let l = UILabel()
        l.text = "Reading screenshot..."
        l.textAlignment = .center
        l.font = .systemFont(ofSize: 16, weight: .medium)
        l.textColor = .secondaryLabel
        l.translatesAutoresizingMaskIntoConstraints = false
        return l
    }()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        processSharedImage()
    }

    // MARK: - UI Setup

    private func setupUI() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.4)

        view.addSubview(containerView)
        containerView.addSubview(spinner)
        containerView.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            containerView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            containerView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            containerView.widthAnchor.constraint(equalToConstant: 260),
            containerView.heightAnchor.constraint(equalToConstant: 140),

            spinner.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: containerView.centerYAnchor, constant: -16),

            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 16),
            statusLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -16),
        ])

        spinner.startAnimating()
    }

    // MARK: - Main Pipeline

    private func processSharedImage() {
        Task {
            do {
                guard let image = try await extractImage() else {
                    await showError("Couldn't load the image.")
                    return
                }

                let eventDetails = try await runPipelineOnImage(image) { [weak self] status in
                    Task { await self?.updateStatus(status) }
                }

                await presentEventEditor(with: eventDetails)
            } catch {
                await showError("Something went wrong: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Extract Image from Share Context

    private func extractImage() async throws -> UIImage? {
        guard
            let extensionItem = extensionContext?.inputItems.first as? NSExtensionItem,
            let itemProvider = extensionItem.attachments?.first(where: {
                $0.hasItemConformingToTypeIdentifier("public.image")
            })
        else { return nil }

        return try await withCheckedThrowingContinuation { continuation in
            itemProvider.loadDataRepresentation(forTypeIdentifier: "public.image") { data, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, let image = UIImage(data: data) {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Present EventKit UI

    @MainActor
    private func presentEventEditor(with details: ParsedEventDetails) {
        let store = EKEventStore()

        store.requestFullAccessToEvents { granted, error in
            guard granted, error == nil else {
                Task { await self.showError("Calendar access denied.") }
                return
            }

            DispatchQueue.main.async {
                let debugMode = UserDefaults(suiteName: "group.RJ.qikcal")?.bool(forKey: "debugMode") ?? false
                if debugMode {
                    let alert = UIAlertController(
                        title: "Extracted Details",
                        message: "title: \(details.title)\ndate: \(details.date)\nstartTime: \(details.startTime)\nendDate: \(details.endDate)\nlocation: \(details.location)\nnotes: \(details.notes)",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in
                        self.createAndPresentEvent(details: details, store: store)
                    })
                    self.present(alert, animated: true)
                } else {
                    self.createAndPresentEvent(details: details, store: store)
                }
            }
        }
    }

    private func createAndPresentEvent(details: ParsedEventDetails, store: EKEventStore) {
        pendingDetails = details
        let event = EKEvent(eventStore: store)
        event.title = details.title.isEmpty ? "New Event" : details.title
        event.location = details.location.isEmpty ? nil : details.location
        event.notes = details.notes.isEmpty ? nil : details.notes

        let isMultiDay = !details.endDate.isEmpty && details.endDate != details.date
        let hasTime = isRecognisedTime(details.startTime)

        event.startDate = buildDate(dateString: details.date, timeString: details.startTime)

        if isMultiDay {
            event.isAllDay = true
            event.endDate = buildDate(dateString: details.endDate, timeString: "")
        } else if hasTime {
            event.endDate = event.startDate.addingTimeInterval(60 * 60)
        } else {
            event.isAllDay = true
            event.endDate = event.startDate
        }

        let editVC = EKEventEditViewController()
        editVC.event = event
        editVC.eventStore = store
        editVC.editViewDelegate = self

        present(editVC, animated: true)
        spinner.stopAnimating()
    }

    // MARK: - Status / Error

    @MainActor
    private func updateStatus(_ message: String) {
        statusLabel.text = message
    }

    @MainActor
    private func showError(_ message: String) {
        spinner.stopAnimating()
        statusLabel.text = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            self.extensionContext?.completeRequest(returningItems: nil)
        }
    }
}

// MARK: - EKEventEditViewDelegate

extension ShareViewController: EKEventEditViewDelegate {
    func eventEditViewController(
        _ controller: EKEventEditViewController,
        didCompleteWith action: EKEventEditViewAction
    ) {
        if action == .saved, let details = pendingDetails {
            saveRecentEvent(from: details)
        }
        controller.dismiss(animated: true) {
            self.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func saveRecentEvent(from details: ParsedEventDetails) {
        guard let defaults = UserDefaults(suiteName: "group.RJ.qikcal") else { return }
        let key = "qikcal_recent_events"

        struct Entry: Codable {
            let id: UUID
            let title: String
            let date: String
            let startTime: String
            let location: String
            let createdAt: Date
        }

        let entry = Entry(id: UUID(), title: details.title, date: details.date,
                          startTime: details.startTime, location: details.location, createdAt: Date())
        var entries: [Entry] = []
        if let data = defaults.data(forKey: key) {
            entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        entries.insert(entry, at: 0)
        if entries.count > 50 { entries = Array(entries.prefix(50)) }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: key)
        }
    }
}
```

- [ ] **Step 2: Build and verify**

In Xcode, press **Cmd+B**.

Expected: Build succeeds with no errors. If you see "cannot find 'runPipelineOnImage' in scope", the QikCalCore package isn't linked to the extension — revisit Task 2 Step 2.

- [ ] **Step 3: Commit**

```bash
git add QikCalExtension/ShareViewController.swift
git commit -m "refactor: replace duplicate pipeline in share extension with QikCalCore"
```

---

### Task 5: Create QikCalTests target and fixture structure

**Mix of Xcode GUI steps and file creation.**

- [ ] **Step 1: Create the unit test target in Xcode**

In Xcode:
1. File > New > Target...
2. Choose **Unit Testing Bundle** (under iOS)
3. Set Product Name: `QikCalTests`
4. Language: **Swift**
5. Ensure "Target to be Tested" is **qikcal**
6. Click **Finish**

Xcode creates `QikCalTests/QikCalTestsTests.swift` (a placeholder) and adds the target to the project.

- [ ] **Step 2: Link QikCalCore to QikCalTests**

In Xcode:
1. Select the `QikCalTests` target > **General** tab > **Frameworks, Libraries, and Embedded Content**
2. Click **+** > search for `QikCalCore` > click **Add**

- [ ] **Step 3: Create the fixture directory structure**

```bash
mkdir -p Tests/Fixtures/Images
```

- [ ] **Step 4: Create an empty fixtures.json**

Create `Tests/Fixtures/fixtures.json`:

```json
[]
```

- [ ] **Step 5: Add the Fixtures folder as a bundle resource in Xcode**

In Xcode:
1. Select the `QikCalTests` target > **Build Phases** tab > **Copy Bundle Resources**
2. Click **+** > **Add Other...**
3. Navigate to `Tests/Fixtures/` in the project folder
4. Select the `Fixtures` folder and click **Add**
5. In the dialog that appears, choose **Create folder references** (the folder icon turns blue — this preserves the directory structure inside the bundle)

- [ ] **Step 6: Commit**

```bash
git add Tests/ qikcal.xcodeproj/project.pbxproj
git commit -m "chore: add QikCalTests target and empty fixture structure"
```

---

### Task 6: Write the test code

**Files:**
- Create: `QikCalTests/PipelineTests.swift`
- Delete: `QikCalTests/QikCalTestsTests.swift` (Xcode-generated placeholder)

- [ ] **Step 1: Delete the placeholder file**

In Xcode, delete `QikCalTests/QikCalTestsTests.swift` (move to Trash).

- [ ] **Step 2: Create PipelineTests.swift**

Create `QikCalTests/PipelineTests.swift`:

```swift
import Testing
import QikCalCore
import UIKit
import Foundation

// Provides a class identity for Bundle(for:) — Swift Testing uses structs which have no class identity.
private class BundleLocator: NSObject {}

struct FixtureExpectation: Codable {
    var image: String
    var date: String
    var startTime: String
    var checkTime: Bool
    var endDate: String
    var title: String
    var location: String
}

extension FixtureExpectation: CustomTestStringConvertible {
    var testDescription: String { image }
}

private func loadFixtures() -> [FixtureExpectation] {
    let bundle = Bundle(for: BundleLocator.self)
    guard
        let url = bundle.url(forResource: "fixtures", withExtension: "json", subdirectory: "Fixtures"),
        let data = try? Data(contentsOf: url),
        let fixtures = try? JSONDecoder().decode([FixtureExpectation].self, from: data)
    else { return [] }
    return fixtures
}

struct PipelineTests {
    @Test(arguments: loadFixtures())
    func pipeline(fixture: FixtureExpectation) async throws {
        let bundle = Bundle(for: BundleLocator.self)
        let name = (fixture.image as NSString).deletingPathExtension
        let ext = (fixture.image as NSString).pathExtension
        guard let imageURL = bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/Images") else {
            Issue.record("Fixture image not found in bundle: \(fixture.image)")
            return
        }
        guard let image = UIImage(contentsOfFile: imageURL.path) else {
            Issue.record("Could not load UIImage from \(imageURL.path)")
            return
        }

        let result = try await runPipelineOnImage(image)

        // Hard assertions — date and time determine when the event lands in the calendar
        if !fixture.date.isEmpty {
            #expect(result.date == fixture.date, "Date mismatch for \(fixture.image): expected \"\(fixture.date)\", got \"\(result.date)\"")
        }
        if fixture.checkTime {
            let expectedHasTime = !fixture.startTime.isEmpty
            let actualHasTime = isRecognisedTime(result.startTime)
            #expect(expectedHasTime == actualHasTime, "Time presence mismatch for \(fixture.image)")
            if expectedHasTime && actualHasTime {
                #expect(result.startTime == fixture.startTime, "Start time mismatch for \(fixture.image): expected \"\(fixture.startTime)\", got \"\(result.startTime)\"")
            }
        }
        if !fixture.endDate.isEmpty {
            #expect(result.endDate == fixture.endDate, "End date mismatch for \(fixture.image): expected \"\(fixture.endDate)\", got \"\(result.endDate)\"")
        }

        // Advisory — title and location are visible in the calendar editor before saving
        if !fixture.title.isEmpty && !result.title.lowercased().contains(fixture.title.lowercased()) {
            print("⚠️ [\(fixture.image)] Title advisory: expected \"\(fixture.title)\", got \"\(result.title)\"")
        }
        if !fixture.location.isEmpty && !result.location.lowercased().contains(fixture.location.lowercased()) {
            print("⚠️ [\(fixture.image)] Location advisory: expected \"\(fixture.location)\", got \"\(result.location)\"")
        }
    }
}
```

- [ ] **Step 3: Build and verify**

In Xcode, press **Cmd+B**.

Expected: Build succeeds. If `loadFixtures()` returns `[]` (no fixtures yet), no test cases will be generated — that is correct at this stage.

- [ ] **Step 4: Run Cmd+U with empty fixtures**

Press **Cmd+U**.

Expected: Test suite runs, 0 tests execute, 0 failures. The test navigator shows `QikCalTests` with a green indicator (vacuously passing because no fixtures exist yet).

- [ ] **Step 5: Commit**

```bash
git add QikCalTests/ qikcal.xcodeproj/project.pbxproj
git commit -m "feat: add PipelineTests Swift Testing suite (empty fixtures)"
```

---

### Task 7: Add first fixture and confirm Cmd+U

This is a manual step — you need a real screenshot to test against.

**Files:**
- Modify: `Tests/Fixtures/fixtures.json`
- Add image: `Tests/Fixtures/Images/<filename>.jpg`

- [ ] **Step 1: Choose a screenshot**

Take or find a screenshot of a message containing a calendar event. Save it to `Tests/Fixtures/Images/`. Example filename: `coffee_with_joe.jpg`.

- [ ] **Step 2: Update fixtures.json**

Edit `Tests/Fixtures/fixtures.json` to declare expected values for the image. Fields with empty strings are skipped. Set `checkTime: false` if the message has no explicit event time.

Example:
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

- [ ] **Step 3: Verify the image is in the bundle**

In Xcode, confirm the image file appears under the blue `Fixtures` folder reference in the `QikCalTests` group in the Project Navigator. If it doesn't appear, drag it into Xcode under `Tests/Fixtures/Images/` and confirm it's added to the `QikCalTests` target.

- [ ] **Step 4: Run Cmd+U**

Press **Cmd+U** (or Product > Test).

Expected:
- One test appears in the Test Navigator: `pipeline(fixture: coffee_with_joe.jpg)` (or whatever your filename is)
- It passes green if the pipeline correctly extracts the date (and time, if `checkTime: true`)
- Advisory mismatches for title/location appear in the test output log but do not fail the test

If a hard assertion fails, the test output shows the expected vs actual value. Check whether the fixture's `date` value matches the format the pipeline produces (`YYYY-MM-DD`).

- [ ] **Step 5: Commit**

```bash
git add Tests/Fixtures/
git commit -m "test: add first fixture image for regression suite"
```

---

### Notes

- **Running tests requires the iOS 26 simulator on Apple Silicon** — FoundationModels is not available on Intel or on-device for this use case.
- **Flakiness:** If a hard assertion (date/time) fails intermittently, re-run once before investigating. Non-determinism in FoundationModels is rare for factual date extraction but possible.
- **Adding more fixtures:** Copy a screenshot to `Tests/Fixtures/Images/`, add an entry to `fixtures.json`, and run Cmd+U. No code changes needed.
- **Cleanup (after Cmd+U is confirmed green):** Remove `TestCase.swift`, `TestSuiteView.swift`, the `TesterTab`/`DebugView` blocks from `ContentView.swift`, and the `debugMode` Settings toggle. This is a separate task not covered by this plan.
