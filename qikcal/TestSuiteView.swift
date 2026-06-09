import SwiftUI
import UIKit
import QikCalCore

// MARK: - TestSuiteView

struct TestSuiteView: View {
    @ObservedObject var store: TestStore
    let pipelineRunner: (UIImage) async throws -> ParsedEventDetails

    @State private var results: [UUID: TestResult] = [:]
    @State private var isRunning = false
    @State private var runProgress: String = ""
    @State private var selectedCase: TestCase?
    @State private var shareText: String?
    @State private var showShare = false
    @State private var showDeleteAllConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if store.testCases.isEmpty {
                    ContentUnavailableView(
                        "No Test Cases",
                        systemImage: "checklist",
                        description: Text("Save test cases from the Test tab.")
                    )
                } else {
                    List {
                        ForEach(store.testCases) { testCase in
                            Button {
                                selectedCase = testCase
                            } label: {
                                TestCaseRow(testCase: testCase, result: results[testCase.id], store: store)
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete(perform: store.remove)
                    }
                }
            }
            .navigationTitle("Test Suite")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        if !results.isEmpty {
                            Button("Share Results", systemImage: "square.and.arrow.up") {
                                shareText = formatResults()
                                showShare = true
                            }
                        }
                        Button("Delete All", systemImage: "trash", role: .destructive) {
                            showDeleteAllConfirm = true
                        }
                        .disabled(store.testCases.isEmpty)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(runProgress)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button("Run All") {
                            Task { await runAll() }
                        }
                        .disabled(store.testCases.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showShare) {
                if let text = shareText {
                    ShareSheet(items: [text])
                }
            }
            .sheet(item: $selectedCase) { testCase in
                TestCaseDetailView(testCase: testCase, result: results[testCase.id], store: store)
            }
            .confirmationDialog("Delete all test cases?", isPresented: $showDeleteAllConfirm, titleVisibility: .visible) {
                Button("Delete All", role: .destructive) {
                    store.removeAll()
                    results = [:]
                }
            }
        }
    }

    private func formatResults() -> String {
        let passed = results.values.filter { $0.passed }.count
        let total = results.count
        var lines = ["QikCal Test Results — \(passed)/\(total) passed\n"]
        for testCase in store.testCases {
            guard let result = results[testCase.id] else { continue }
            let icon = result.passed ? "✅" : "❌"
            lines.append("\(icon) \(testCase.name)")
            if let error = result.error {
                lines.append("   Error: \(error)")
            } else {
                for f in result.fieldResults where !f.passed {
                    lines.append("   \(f.field): expected \"\(f.expected)\" got \"\(f.actual)\"")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func runAll() async {
        await MainActor.run {
            isRunning = true
            results = [:]
        }

        let cases = store.testCases
        for (index, testCase) in cases.enumerated() {
            await MainActor.run {
                runProgress = "Running \(index + 1)/\(cases.count)..."
            }

            guard let image = store.loadImage(filename: testCase.imageFilename) else {
                let result = TestResult(
                    testCase: testCase,
                    extracted: nil,
                    fieldResults: [],
                    error: "Image not found"
                )
                await MainActor.run { results[testCase.id] = result }
                continue
            }

            do {
                let extracted = try await pipelineRunner(image)
                let fieldResults = compareResult(extracted, against: testCase.expectation)
                let result = TestResult(
                    testCase: testCase,
                    extracted: extracted,
                    fieldResults: fieldResults,
                    error: nil
                )
                await MainActor.run { results[testCase.id] = result }
            } catch {
                let result = TestResult(
                    testCase: testCase,
                    extracted: nil,
                    fieldResults: [],
                    error: error.localizedDescription
                )
                await MainActor.run { results[testCase.id] = result }
            }
        }

        await MainActor.run {
            isRunning = false
            runProgress = ""
        }
    }
}

// MARK: - ShareSheet

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - TestCaseRow

private struct TestCaseRow: View {
    let testCase: TestCase
    let result: TestResult?
    let store: TestStore

    var body: some View {
        HStack(spacing: 12) {
            if let image = store.loadImage(filename: testCase.imageFilename) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(testCase.name).font(.body)
            }
            Spacer()
            if let result {
                resultBadge(passed: result.passed, hasWarnings: result.hasWarnings, error: result.error)
            } else {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func resultBadge(passed: Bool, hasWarnings: Bool, error: String?) -> some View {
        if error != nil {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if passed && hasWarnings {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.yellow)
        } else if passed {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }
}

// MARK: - TestCaseDetailView

struct TestCaseDetailView: View {
    let testCase: TestCase
    let result: TestResult?
    let store: TestStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let image = store.loadImage(filename: testCase.imageFilename) {
                    Section {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                Section("Expected") {
                    LabeledContent("Title", value: testCase.expectation.title.isEmpty ? "—" : testCase.expectation.title)
                    LabeledContent("Date", value: testCase.expectation.date.isEmpty ? "—" : testCase.expectation.date)
                    LabeledContent("Time", value: testCase.expectation.checkTime ? (testCase.expectation.startTime.isEmpty ? "none" : testCase.expectation.startTime) : "not checked")
                    LabeledContent("End Date", value: testCase.expectation.endDate.isEmpty ? "—" : testCase.expectation.endDate)
                    LabeledContent("Location", value: testCase.expectation.location.isEmpty ? "—" : testCase.expectation.location)
                }
                .font(.footnote)

                if let result {
                    if let error = result.error {
                        Section("Error") {
                            Text(error).foregroundStyle(.red).font(.footnote)
                        }
                    } else if !result.fieldResults.isEmpty {
                        Section("Field Results") {
                            ForEach(result.fieldResults) { fieldResult in
                                FieldResultRow(fieldResult: fieldResult)
                            }
                        }
                    }

                    if let extracted = result.extracted {
                        Section("Extracted") {
                            LabeledContent("Title", value: extracted.title.isEmpty ? "—" : extracted.title)
                            LabeledContent("Date", value: extracted.date.isEmpty ? "—" : extracted.date)
                            LabeledContent("Time", value: extracted.startTime.isEmpty ? "—" : extracted.startTime)
                            LabeledContent("End Date", value: extracted.endDate.isEmpty ? "—" : extracted.endDate)
                            LabeledContent("Location", value: extracted.location.isEmpty ? "—" : extracted.location)
                            LabeledContent("Notes", value: extracted.notes.isEmpty ? "—" : extracted.notes)
                        }
                        .font(.footnote)
                    }
                } else {
                    Section {
                        Text("Not yet run.").foregroundStyle(.secondary).font(.footnote)
                    }
                }
            }
            .navigationTitle(testCase.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - FieldResultRow

private struct FieldResultRow: View {
    let fieldResult: FieldResult

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: fieldResult.passed ? "checkmark.circle.fill" : (fieldResult.isWarning ? "exclamationmark.circle.fill" : "xmark.circle.fill"))
                .foregroundStyle(fieldResult.passed ? .green : (fieldResult.isWarning ? .yellow : .red))
                .font(.body)

            VStack(alignment: .leading, spacing: 2) {
                Text(fieldResult.field)
                    .font(.footnote.bold())
                HStack(spacing: 4) {
                    Text("Expected:")
                        .foregroundStyle(.secondary)
                    Text(fieldResult.expected)
                }
                .font(.caption)
                HStack(spacing: 4) {
                    Text("Actual:")
                        .foregroundStyle(.secondary)
                    Text(fieldResult.actual)
                }
                .font(.caption)
            }
        }
    }
}
