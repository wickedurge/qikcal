import Foundation
import UIKit
import SwiftUI
import Combine
import QikCalCore

// MARK: - Data Types

struct TestExpectation: Codable {
    var title: String
    var date: String
    var startTime: String
    var checkTime: Bool
    var endDate: String
    var location: String
}

struct TestCase: Codable, Identifiable {
    var id: UUID
    var name: String
    var imageFilename: String
    var expectation: TestExpectation
    var createdAt: Date
}

struct FieldResult: Identifiable {
    var id = UUID()
    var field: String
    var expected: String
    var actual: String
    var passed: Bool
    var isWarning: Bool = false
}

struct TestResult: Identifiable {
    var id = UUID()
    var testCase: TestCase
    var extracted: ParsedEventDetails?
    var fieldResults: [FieldResult]
    var error: String?
    var passed: Bool { fieldResults.filter { !$0.isWarning }.allSatisfy { $0.passed } }
    var hasWarnings: Bool { fieldResults.contains { $0.isWarning && !$0.passed } }
}

// MARK: - TestStore

final class TestStore: ObservableObject {
    @Published private(set) var testCases: [TestCase] = []

    private let defaultsKey = "qikcal_test_cases"

    init() {
        load()
    }

    func add(_ testCase: TestCase) {
        testCases.append(testCase)
        save()
    }

    func remove(at offsets: IndexSet) {
        testCases.remove(atOffsets: offsets)
        save()
    }

    func removeAll() {
        testCases.removeAll()
        save()
    }

    func save() {
        guard let data = try? JSONEncoder().encode(testCases) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([TestCase].self, from: data) else { return }
        testCases = decoded
    }

    func saveImage(_ image: UIImage, for id: UUID) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        let filename = "\(id.uuidString).jpg"
        let url = documentsURL(for: filename)
        do {
            try data.write(to: url, options: .atomic)
            return filename
        } catch {
            return nil
        }
    }

    func loadImage(filename: String) -> UIImage? {
        let url = documentsURL(for: filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func documentsURL(for filename: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(filename)
    }
}

// MARK: - Comparison

func compareResult(_ extracted: ParsedEventDetails, against expectation: TestExpectation) -> [FieldResult] {
    var results: [FieldResult] = []

    if !expectation.title.isEmpty {
        let passed = extracted.title.lowercased().contains(expectation.title.lowercased())
        results.append(FieldResult(field: "Title", expected: expectation.title, actual: extracted.title, passed: passed, isWarning: !passed))
    }

    if !expectation.date.isEmpty {
        let passed = extracted.date == expectation.date
        results.append(FieldResult(field: "Date", expected: expectation.date, actual: extracted.date, passed: passed))
    }

    if expectation.checkTime {
        let hasTime = isRecognisedTime(extracted.startTime)
        let expectsTime = !expectation.startTime.isEmpty
        let passed = hasTime == expectsTime
        let expectedDesc = expectsTime ? expectation.startTime : "(none)"
        let actualDesc = extracted.startTime.isEmpty ? "(none)" : extracted.startTime
        results.append(FieldResult(field: "Start Time", expected: expectedDesc, actual: actualDesc, passed: passed))
    }

    if !expectation.endDate.isEmpty {
        let passed = extracted.endDate == expectation.endDate
        results.append(FieldResult(field: "End Date", expected: expectation.endDate, actual: extracted.endDate, passed: passed))
    }

    if !expectation.location.isEmpty {
        let passed = extracted.location.lowercased().contains(expectation.location.lowercased())
        results.append(FieldResult(field: "Location", expected: expectation.location, actual: extracted.location, passed: passed))
    }

    return results
}

