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
