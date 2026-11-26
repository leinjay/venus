import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum SharedAudioInbox {
    struct Item: Codable, Sendable {
        let id: UUID
        let title: String
        let createdAt: Date
        let duration: TimeInterval
        let audioFileName: String
    }

    enum InboxError: LocalizedError {
        case unavailable
        case invalidAudio
        case damagedBatch

        var errorDescription: String? {
            switch self {
            case .unavailable: return "无法访问 Venus 的共享空间，请确认 Venus 和录音分享扩展已正确签名。"
            case .invalidAudio: return "无法读取这段音频。"
            case .damagedBatch: return "共享音频文件不完整。"
            }
        }
    }

    private static let groupIdentifier = "group.com.venus.VenusTools"
    private static let manifestName = "manifest.json"
    private static let m4aIdentifiers = ["public.mpeg-4-audio", AVFileType.m4a.rawValue]
    private static let fileManager = FileManager.default

    private static var directory: URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)?
            .appendingPathComponent("SharedAudioInbox", isDirectory: true)
    }

    static func beginBatch() throws -> URL {
        guard let directory else { throw InboxError.unavailable }
        return try beginBatch(in: directory)
    }

    private static func beginBatch(in directory: URL) throws -> URL {
        let batch = directory.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: batch, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        return batch
    }

    static func supportsAudioType(_ identifier: String) -> Bool {
        m4aIdentifiers.contains(identifier) || UTType(identifier)?.conforms(to: .audio) == true
    }

    static func stageAudio(_ url: URL, suggestedName: String?, typeIdentifier: String? = nil, in batch: URL) throws -> Item {
        guard url.isFileURL, let audio = try? AVAudioFile(forReading: url) else { throw InboxError.invalidAudio }
        let duration = Double(audio.length) / audio.fileFormat.sampleRate
        guard duration.isFinite, duration > 0 else { throw InboxError.invalidAudio }

        let name = suggestedName.map { ($0 as NSString).lastPathComponent }?.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        let extensionFromFile = url.pathExtension.lowercased()
        let extensionFromName = (name as NSString?)?.pathExtension.lowercased() ?? ""
        let fileExtension: String?
        if extensionFromFile == "m4a" || typeIdentifier.map(m4aIdentifiers.contains) == true {
            fileExtension = "m4a"
        } else if UTType(filenameExtension: extensionFromFile)?.conforms(to: .audio) == true {
            fileExtension = extensionFromFile
        } else if UTType(filenameExtension: extensionFromName)?.conforms(to: .audio) == true {
            fileExtension = extensionFromName
        } else {
            fileExtension = typeIdentifier.flatMap { identifier in
                supportsAudioType(identifier) ? UTType(identifier)?.preferredFilenameExtension : nil
            }
        }
        let fileName = [id.uuidString, fileExtension].compactMap { $0 }.joined(separator: ".")
        let title: String
        if let name, !name.isEmpty {
            let hasAudioExtension = extensionFromName == fileExtension || UTType(filenameExtension: extensionFromName)?.conforms(to: .audio) == true
            title = hasAudioExtension ? (name as NSString).deletingPathExtension : name
        } else {
            title = "通话录音"
        }

        let destination = batch.appendingPathComponent(fileName)
        try fileManager.copyItem(at: url, to: destination)
        do {
            try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)
        } catch {
            discardBatch(destination)
            throw error
        }
        return Item(id: id, title: title, createdAt: Date(), duration: duration, audioFileName: fileName)
    }

    static func stageExternalAudio(_ url: URL, suggestedName: String? = nil, in batch: URL) throws -> Item {
        guard url.isFileURL else { throw InboxError.invalidAudio }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        var readError: NSError?
        var staged: Result<Item, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &readError) { readableURL in
            staged = Result { try stageAudio(readableURL, suggestedName: suggestedName ?? url.lastPathComponent, in: batch) }
        }
        if let readError { throw readError }
        guard let staged else { throw InboxError.invalidAudio }
        return try staged.get()
    }

    static func importAudioFile(_ url: URL, into audioDirectory: URL) throws -> Item {
        let staging = try beginBatch(in: audioDirectory)
        defer { discardBatch(staging) }
        let item = try stageExternalAudio(url, in: staging)
        try fileManager.moveItem(at: staging.appendingPathComponent(item.audioFileName),
                                 to: audioDirectory.appendingPathComponent(item.audioFileName))
        return item
    }

    static func finishBatch(_ batch: URL, items: [Item]) throws {
        let manifest = batch.appendingPathComponent(manifestName)
        try JSONEncoder().encode(items).write(to: manifest, options: .atomic)
        let destination = batch.deletingLastPathComponent()
            .appendingPathComponent(String(batch.lastPathComponent.dropFirst()), isDirectory: true)
        try fileManager.moveItem(at: batch, to: destination)
    }

    static func pendingBatches() throws -> [URL] {
        guard let directory, fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { UUID(uuidString: $0.lastPathComponent) != nil }
    }

    static func stageForImport(_ batch: URL, in audioDirectory: URL, excluding existingIDs: Set<UUID>) throws -> [Item] {
        let manifest = batch.appendingPathComponent(manifestName)
        let items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: manifest))
        let pending = items.filter { !existingIDs.contains($0.id) }
        for item in pending {
            guard (item.audioFileName as NSString).lastPathComponent == item.audioFileName,
                  (item.audioFileName as NSString).deletingPathExtension == item.id.uuidString,
                  item.duration.isFinite, item.duration > 0 else { throw InboxError.damagedBatch }
            let source = batch.appendingPathComponent(item.audioFileName)
            let destination = audioDirectory.appendingPathComponent(item.audioFileName)
            if fileManager.fileExists(atPath: destination.path) { continue }

            let temporary = audioDirectory.appendingPathComponent(".\(item.id.uuidString).shared-audio")
            defer { discardBatch(temporary) }
            if fileManager.fileExists(atPath: temporary.path) { try fileManager.removeItem(at: temporary) }
            try fileManager.copyItem(at: source, to: temporary)
            try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: temporary.path)
            try fileManager.moveItem(at: temporary, to: destination)
        }
        return pending
    }

    static func discardBatch(_ batch: URL) {
        try? fileManager.removeItem(at: batch)
    }
}
