import SwiftUI
import PhotosUI
import EventKit
import EventKitUI
import QikCalCore

// MARK: - Root

struct MainAppView: View {
    var body: some View {
        TabView {
            HomeTab()
                .tabItem { Label("Home", systemImage: "house") }
            RecentEventsTab()
                .tabItem { Label("Recent", systemImage: "clock") }
            SettingsTab()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
    }
}

// MARK: - Home Tab

private struct HomeTab: View {
    @State private var calendarStatus = EKEventStore.authorizationStatus(for: .event)
    @State private var photoItem: PhotosPickerItem?
    @State private var isProcessing = false
    @State private var processStatus = ""
    @State private var errorMessage: String?
    @State private var pendingEvent: EKEvent?
    @State private var eventStore = EKEventStore()
    @State private var showEditor = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    heroSection
                    if isProcessing {
                        processingCard
                    }
                    if let error = errorMessage {
                        errorCard(error)
                    }
                    if calendarStatus != .fullAccess {
                        permissionCard
                    }
                    howToUseSection
                }
                .padding()
                .padding(.bottom, 16)
            }
            .navigationTitle("QikCal")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showEditor) {
                if let event = pendingEvent {
                    EventEditorView(event: event, store: eventStore)
                }
            }
        }
    }

    private var heroSection: some View {
        VStack(spacing: 16) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 72))
                .foregroundStyle(.blue)
                .padding(.top, 16)
            Text("QikCal")
                .font(.largeTitle.bold())
            Text("Turn screenshots into calendar events instantly.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Scan Screenshot", systemImage: "viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isProcessing)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await processPhoto(item) }
            }
        }
    }

    private var processingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(processStatus.isEmpty ? "Processing..." : processStatus)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func errorCard(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            Text(message).font(.footnote)
            Spacer()
            Button { errorMessage = nil } label: {
                Image(systemName: "xmark").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Calendar Access Needed", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text("QikCal needs access to your calendar to create events from screenshots.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Grant Access") { requestCalendarAccess() }
                .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private struct Step {
        let number: Int
        let title: String
        let body: String
    }

    private let steps: [Step] = [
        Step(number: 1, title: "Pick or share a screenshot",
             body: "Tap Scan Screenshot above, or use the Share button in any app and choose QikCal."),
        Step(number: 2, title: "QikCal reads the text",
             body: "The app uses on-device OCR and AI to extract the event details."),
        Step(number: 3, title: "Confirm and save",
             body: "Review the extracted details, make any edits, then tap Add to save to your calendar."),
    ]

    private var howToUseSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("How to Use")
                .font(.headline)
            ForEach(steps, id: \.number) { step in
                HStack(alignment: .top, spacing: 16) {
                    Text("\(step.number)")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.blue, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(step.title).font(.subheadline.bold())
                        Text(step.body).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Actions

    private func processPhoto(_ item: PhotosPickerItem) async {
        isProcessing = true
        errorMessage = nil
        processStatus = "Loading image..."

        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let uiImage = UIImage(data: data) else {
                throw NSError(domain: "QikCal", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't load image"])
            }

            let details = try await runPipelineOnImage(uiImage) { status in
                processStatus = status
            }

            isProcessing = false
            buildAndPresent(from: details)
        } catch {
            isProcessing = false
            errorMessage = error.localizedDescription
        }
    }

    private func buildAndPresent(from d: ParsedEventDetails) {
        eventStore.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async {
                guard granted else {
                    errorMessage = "Calendar access denied."
                    return
                }
                let event = EKEvent(eventStore: eventStore)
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

    private func requestCalendarAccess() {
        Task {
            let store = EKEventStore()
            _ = try? await store.requestFullAccessToEvents()
            calendarStatus = EKEventStore.authorizationStatus(for: .event)
        }
    }
}

// MARK: - Recent Events Tab

private struct RecentEventsTab: View {
    @StateObject private var store = RecentEventsStore()
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if store.events.isEmpty {
                    ContentUnavailableView(
                        "No Recent Events",
                        systemImage: "calendar",
                        description: Text("Events you add via the QikCal share extension will appear here.")
                    )
                } else {
                    List(store.events) { event in
                        RecentEventRow(event: event)
                    }
                }
            }
            .navigationTitle("Recent")
            .toolbar {
                if !store.events.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("Clear All", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog("Clear all recent events?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Clear All", role: .destructive) { store.clearAll() }
            }
            .onAppear { store.load() }
        }
    }
}

private struct RecentEventRow: View {
    let event: RecentEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.title.isEmpty ? "Untitled Event" : event.title)
                .font(.body)
            HStack(spacing: 12) {
                if !event.date.isEmpty {
                    Label(event.date, systemImage: "calendar")
                }
                if !event.startTime.isEmpty {
                    Label(event.startTime, systemImage: "clock")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if !event.location.isEmpty {
                Label(event.location, systemImage: "mappin")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Settings Tab

struct SettingsTab: View {
    @AppStorage("debugMode", store: UserDefaults(suiteName: "group.RJ.qikcal")) private var debugMode = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Debug Mode", isOn: $debugMode)
                } header: {
                    Text("Developer")
                } footer: {
                    Text("Shows the pipeline tester and test suite tools.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
                }
            }
            .navigationTitle("Settings")
        }
    }
}
