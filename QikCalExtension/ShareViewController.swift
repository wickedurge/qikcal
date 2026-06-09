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
                Task { @MainActor in self.showError("Calendar access denied.") }
                return
            }

            DispatchQueue.main.async {
                let debugMode = UserDefaults(suiteName: "group.RJ.qikcal")?.bool(forKey: "debugMode") ?? false
                if debugMode {
                    let debugAlert = UIAlertController(
                        title: "Extracted Details",
                        message: "title: \(details.title)\ndate: \(details.date)\nstartTime: \(details.startTime)\nendDate: \(details.endDate)\nlocation: \(details.location)\nnotes: \(details.notes)",
                        preferredStyle: .alert
                    )
                    debugAlert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in
                        self.createAndPresentEvent(details: details, store: store)
                    })
                    self.present(debugAlert, animated: true)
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
