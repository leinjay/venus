import AVFoundation
import Foundation

enum RecordingAudioShare {
    static func prepare(from sources: [URL], title: String) async throws -> URL {
        guard let first = sources.first else { throw ModelFailure("没有可共享的音频。") }
        let directory = AppCacheMaintenance.recordingExportDirectory(for: UUID())
        let stem = RecordingExportFile.name(from: title)
        let destination = directory.appendingPathComponent(stem)
            .appendingPathExtension(sources.count == 1 ? first.pathExtension : "m4a")
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            if sources.count == 1 {
                try files.copyItem(at: first, to: destination)
            } else {
                try await concatenate(sources, to: destination)
            }
            try Task.checkCancellation()
            return destination
        } catch {
            discard(destination)
            throw error
        }
    }

    static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private static func concatenate(_ sources: [URL], to destination: URL) async throws {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ModelFailure("无法合并录音。")
        }
        var end = CMTime.zero
        for source in sources {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: source)
            guard let audio = try await asset.loadTracks(withMediaType: .audio).first else {
                throw ModelFailure("有一段录音无法读取。")
            }
            let range = try await audio.load(.timeRange)
            guard range.duration.isNumeric, range.duration > .zero else {
                throw ModelFailure("有一段录音没有可播放的音频。")
            }
            try track.insertTimeRange(range, of: audio, at: end)
            end = end + range.duration
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw ModelFailure("无法导出录音。")
        }
        if #available(iOS 18, *) {
            try await exporter.export(to: destination, as: .m4a)
        } else {
            exporter.outputURL = destination
            exporter.outputFileType = .m4a
            await withTaskCancellationHandler {
                await exporter.export()
            } onCancel: { exporter.cancelExport() }
            try Task.checkCancellation()
            guard exporter.status == .completed else { throw exporter.error ?? ModelFailure("无法导出录音。") }
        }
    }
}

enum RecordingExportFile {
    static func name(from title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let sanitized = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var name = ""
        var byteCount = 0
        for character in sanitized {
            byteCount += String(character).utf8.count
            guard byteCount <= 140 else { break }
            name.append(character)
        }
        return name.isEmpty ? "录音" : name
    }
}
