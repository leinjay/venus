import UIKit
import UniformTypeIdentifiers

final class AudioShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let closeButton = UIButton(type: .system)
    private var hasStarted = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        statusLabel.text = "正在保存到 Venus…"
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        closeButton.setTitle("关闭", for: .normal)
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        closeButton.isHidden = true

        let status = UIStackView(arrangedSubviews: [spinner, statusLabel, closeButton])
        status.axis = .vertical
        status.spacing = 16
        status.alignment = .center
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        let guide = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            status.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            status.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasStarted else { return }
        hasStarted = true
        spinner.startAnimating()

        Task {
            do {
                try await saveAudio()
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                spinner.stopAnimating()
                statusLabel.text = error.localizedDescription
                closeButton.isHidden = false
            }
        }
    }

    private func saveAudio() async throws {
        let inputItems = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let batch = try SharedAudioInbox.beginBatch()
        defer { SharedAudioInbox.discardBatch(batch) }
        var items: [SharedAudioInbox.Item] = []
        var fileError: Error?
        for provider in inputItems.flatMap({ $0.attachments ?? [] }) {
            let types = provider.registeredTypeIdentifiers
            let audioTypes = types.filter(SharedAudioInbox.supportsAudioType)
            let fileTypes = [UTType.fileURL.identifier, UTType.data.identifier].filter(types.contains)
            let candidates = audioTypes + fileTypes
            guard !candidates.isEmpty else { continue }
            do {
                items.append(try await stageFirstAudio(from: provider, types: candidates, in: batch))
            } catch {
                if !audioTypes.isEmpty { throw error }
                fileError = fileError ?? error
            }
        }
        guard !items.isEmpty else { throw fileError ?? SharedAudioInbox.InboxError.invalidAudio }
        try SharedAudioInbox.finishBatch(batch, items: items)
    }

    private func stageFirstAudio(from provider: NSItemProvider, types: [String], in batch: URL) async throws -> SharedAudioInbox.Item {
        var lastError: Error = SharedAudioInbox.InboxError.invalidAudio
        for type in types {
            do {
                return try await stageAudio(from: provider, type: type, in: batch)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func stageAudio(from provider: NSItemProvider, type: String, in batch: URL) async throws -> SharedAudioInbox.Item {
        let name = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            if type == UTType.fileURL.identifier {
                provider.loadItem(forTypeIdentifier: type) { value, error in
                    continuation.resume(with: Result {
                        if let error { throw error }
                        let url = (value as? URL) ?? (value as? Data).flatMap {
                            URL(dataRepresentation: $0, relativeTo: nil)
                        }
                        guard let url, url.isFileURL else { throw SharedAudioInbox.InboxError.invalidAudio }
                        return try SharedAudioInbox.stageExternalAudio(url, suggestedName: name, in: batch)
                    })
                }
            } else {
                _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    continuation.resume(with: Result {
                        if let error { throw error }
                        guard let url else { throw SharedAudioInbox.InboxError.invalidAudio }
                        // The provider removes its temporary file when this callback returns.
                        return try SharedAudioInbox.stageAudio(url, suggestedName: name, typeIdentifier: type, in: batch)
                    })
                }
            }
        }
    }

    @objc private func close() {
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}
