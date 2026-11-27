import AudioToolbox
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
        return try importItem(item, from: staging, into: audioDirectory)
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
        var imported: [Item] = []
        var seen = existingIDs
        for item in items where seen.insert(item.id).inserted {
            imported.append(try importItem(item, from: batch, into: audioDirectory))
        }
        return imported
    }

    private static func importItem(_ item: Item, from batch: URL, into audioDirectory: URL) throws -> Item {
        guard (item.audioFileName as NSString).lastPathComponent == item.audioFileName,
              (item.audioFileName as NSString).deletingPathExtension == item.id.uuidString else {
            throw InboxError.damagedBatch
        }
        let source = batch.appendingPathComponent(item.audioFileName)
        let destination = audioDirectory.appendingPathComponent("\(item.id.uuidString).m4a")
        func result(duration: TimeInterval) -> Item {
            Item(id: item.id, title: item.title, createdAt: item.createdAt,
                 duration: duration, audioFileName: destination.lastPathComponent)
        }
        // A previous attempt may have finished writing the audio before the catalog was saved.
        if let duration = aacM4ADuration(at: destination) { return result(duration: duration) }

        let temporary = audioDirectory.appendingPathComponent(".\(item.id.uuidString).import.m4a")
        if fileManager.fileExists(atPath: temporary.path) { try fileManager.removeItem(at: temporary) }
        defer { discardBatch(temporary) }
        if aacM4ADuration(at: source) != nil {
            try fileManager.copyItem(at: source, to: temporary)
        } else {
            try encodeAAC(from: source, to: temporary)
        }
        guard let duration = aacM4ADuration(at: temporary) else { throw InboxError.invalidAudio }
        try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: temporary.path)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary, options: .usingNewMetadataOnly)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
        return result(duration: duration)
    }

    private static func encodeAAC(from source: URL, to destination: URL) throws {
        var input: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(source as CFURL, &input) == noErr, let input else { throw InboxError.invalidAudio }
        defer { ExtAudioFileDispose(input) }
        var sourceFormat = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout.size(ofValue: sourceFormat))
        guard ExtAudioFileGetProperty(input, kExtAudioFileProperty_FileDataFormat, &formatSize, &sourceFormat) == noErr,
              sourceFormat.mChannelsPerFrame > 0 else { throw InboxError.invalidAudio }

        let output = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: min(sourceFormat.mChannelsPerFrame, 2)
        ])
        let format = output.processingFormat
        guard ExtAudioFileSetProperty(input, kExtAudioFileProperty_ClientDataFormat, formatSize, format.streamDescription) == noErr,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw InboxError.invalidAudio }
        while true {
            try Task.checkCancellation()
            var frames = buffer.frameCapacity
            buffer.frameLength = frames
            let status = ExtAudioFileRead(input, &frames, buffer.mutableAudioBufferList)
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            guard frames > 0 else { return }
            buffer.frameLength = frames
            try output.write(from: buffer)
        }
    }

    private static func aacM4ADuration(at url: URL) -> TimeInterval? {
        var handle: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &handle) == noErr, let handle else { return nil }
        defer { AudioFileClose(handle) }
        var container = AudioFileTypeID()
        var size = UInt32(MemoryLayout.size(ofValue: container))
        guard AudioFileGetProperty(handle, kAudioFilePropertyFileFormat, &size, &container) == noErr,
              container == kAudioFileM4AType, let audio = try? AVAudioFile(forReading: url) else { return nil }
        switch audio.fileFormat.settings[AVFormatIDKey] as? AudioFormatID {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD, kAudioFormatMPEG4AAC_ELD_SBR,
             kAudioFormatMPEG4AAC_ELD_V2, kAudioFormatMPEG4AAC_Spatial:
            let duration = Double(audio.length) / audio.fileFormat.sampleRate
            return duration.isFinite && duration > 0 ? duration : nil
        default:
            return nil
        }
    }

    static func discardBatch(_ batch: URL) {
        try? fileManager.removeItem(at: batch)
    }
}
