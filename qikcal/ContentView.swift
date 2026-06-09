import SwiftUI
import PhotosUI
import EventKit
import EventKitUI
import UIKit
import QikCalCore

// MARK: - Event Editor Wrapper

struct EventEditorView: UIViewControllerRepresentable {
    let event: EKEvent
    let store: EKEventStore
    @Environment(\.dismiss) var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let vc = EKEventEditViewController()
        vc.event = event
        vc.eventStore = store
        vc.editViewDelegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: EKEventEditViewController, context: Context) {}

    class Coordinator: NSObject, EKEventEditViewDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            dismiss()
        }
    }
}

// MARK: - Root

struct ContentView: View {
    @AppStorage("debugMode", store: UserDefaults(suiteName: "group.RJ.qikcal")) private var debugMode = false

    var body: some View {
        if debugMode {
            DebugView()
        } else {
            MainAppView()
        }
    }
}

private struct DebugView: View {
    @StateObject private var testStore = TestStore()

    var body: some View {
        TabView {
            TesterTab(testStore: testStore)
                .tabItem { Label("Test", systemImage: "photo") }
            TestSuiteView(store: testStore, pipelineRunner: { image in
                try await runPipelineOnImage(image, statusUpdate: nil)
            })
                .tabItem { Label("Suite", systemImage: "checklist") }
            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
    }
}

// MARK: - Tester Tab

private struct TesterTab: View {
    @ObservedObject var testStore: TestStore

    @State private var photoItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var status: String = "Pick a screenshot to test"
    @State private var details: ParsedEventDetails?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showEditor = false
    @State private var pendingEvent: EKEvent?
    @State private var store = EKEventStore()
    @State private var showSaveSheet = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("Pick Screenshot", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .onChange(of: photoItem) { _, item in
                    guard let item else { return }
                    Task { await runPipeline(from: item) }
                }

                if isLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                if let error = errorMessage {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }

                if let d = details {
                    GroupBox("Extracted Details") {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            row("Title", d.title)
                            row("Date", d.date)
                            row("Time", d.startTime)
                            row("End Date", d.endDate)
                            row("Location", d.location)
                            row("Notes", d.notes)
                        }
                    }
                    .font(.footnote)

                    Button("Open in Calendar") {
                        buildAndPresent(from: d)
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Save as Test Case") {
                        showSaveSheet = true
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("QikCal Tester")
            .sheet(isPresented: $showEditor) {
                if let event = pendingEvent {
                    EventEditorView(event: event, store: store)
                }
            }
            .sheet(isPresented: $showSaveSheet) {
                if let d = details, let image = pickedImage {
                    SaveTestCaseView(
                        testStore: testStore,
                        details: d,
                        image: image,
                        isPresented: $showSaveSheet
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value.isEmpty ? "—" : value).gridColumnAlignment(.leading)
        }
    }

    // MARK: - Pipeline

    private func runPipeline(from item: PhotosPickerItem) async {
        await MainActor.run {
            isLoading = true
            details = nil
            errorMessage = nil
            pickedImage = nil
            status = "Loading image..."
        }

        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let uiImage = UIImage(data: data) else {
                throw NSError(domain: "QikCal", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't load image"])
            }

            await MainActor.run {
                pickedImage = uiImage
                status = "Extracting text..."
            }

            let extracted = try await runPipelineOnImage(uiImage) { newStatus in
                Task { @MainActor in status = newStatus }
            }

            await MainActor.run {
                details = extracted
                isLoading = false
            }
        } catch {
            await MainActor.run {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func buildAndPresent(from d: ParsedEventDetails) {
        store.requestFullAccessToEvents { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async {
                let event = EKEvent(eventStore: store)
                event.title = d.title.isEmpty ? "New Event" : d.title
                event.location = d.location.isEmpty ? nil : d.location
                event.notes = d.notes.isEmpty ? nil : d.notes

                let isMultiDay = !d.endDate.isEmpty && d.endDate != d.date
                let hasTime = isRecognisedTime(d.startTime)

                event.startDate = buildDate(dateString: d.date, timeString: d.startTime)
                if isMultiDay {
                    event.isAllDay = true
                    event.endDate = buildDate(dateString: d.endDate, timeString: "")
                } else if hasTime {
                    event.endDate = event.startDate.addingTimeInterval(3600)
                } else {
                    event.isAllDay = true
                    event.endDate = event.startDate
                }

                pendingEvent = event
                showEditor = true
            }
        }
    }
}

// MARK: - Save Test Case Sheet

struct SaveTestCaseView: View {
    @ObservedObject var testStore: TestStore
    let details: ParsedEventDetails
    let image: UIImage
    @Binding var isPresented: Bool

    @State private var name: String = ""
    @State private var expectedTitle: String
    @State private var expectedDate: String
    @State private var expectedStartTime: String
    @State private var expectedEndDate: String
    @State private var expectedLocation: String
    @State private var checkTime: Bool

    init(testStore: TestStore, details: ParsedEventDetails, image: UIImage, isPresented: Binding<Bool>) {
        self.testStore = testStore
        self.details = details
        self.image = image
        self._isPresented = isPresented
        self._expectedTitle = State(initialValue: details.title)
        self._expectedDate = State(initialValue: details.date)
        self._expectedStartTime = State(initialValue: details.startTime)
        self._expectedEndDate = State(initialValue: details.endDate)
        self._expectedLocation = State(initialValue: details.location)
        self._checkTime = State(initialValue: !details.startTime.isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Test Case") {
                    TextField("Name", text: $name)
                }

                Section("Expected Values") {
                    LabeledContent("Title") {
                        TextField("partial match", text: $expectedTitle)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Date") {
                        TextField("YYYY-MM-DD", text: $expectedDate)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Start Time") {
                        TextField("HH:mm or empty", text: $expectedStartTime)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("End Date") {
                        TextField("YYYY-MM-DD", text: $expectedEndDate)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Location") {
                        TextField("partial match", text: $expectedLocation)
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("Check time field", isOn: $checkTime)
                }
            }
            .navigationTitle("Save Test Case")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { isPresented = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { saveTestCase() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func saveTestCase() {
        let id = UUID()
        guard let filename = testStore.saveImage(image, for: id) else { return }

        let expectation = TestExpectation(
            title: expectedTitle,
            date: expectedDate,
            startTime: expectedStartTime,
            checkTime: checkTime,
            endDate: expectedEndDate,
            location: expectedLocation
        )

        let testCase = TestCase(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            imageFilename: filename,
            expectation: expectation,
            createdAt: Date()
        )

        testStore.add(testCase)
        isPresented = false
    }
}

#Preview {
    ContentView()
}
