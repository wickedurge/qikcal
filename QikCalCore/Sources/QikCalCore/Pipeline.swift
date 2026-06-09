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

public func runPipelineOnImage(_ image: UIImage, statusUpdate: (@Sendable (String) -> Void)? = nil) async throws -> ParsedEventDetails {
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
