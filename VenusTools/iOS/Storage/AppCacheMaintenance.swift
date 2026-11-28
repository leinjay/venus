import Foundation

enum AppCacheMaintenance {
    private static let uploadPrefix = "VenusASR-"
    private static let recordingExportPrefix = "VenusRecordingExport-"
    private static let legacyPlaybackComparisonPrefix = "VenusPlaybackComparison-"
    private static let chatVoicePrefix = "VenusChatVoice-"
    private static let legacyInferenceCleanupKey = "storage.legacyInferenceCacheRemoved"

    static func uploadDirectory(for jobID: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(uploadPrefix + jobID.uuidString, isDirectory: true)
    }

    static func recordingExportDirectory(for id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(recordingExportPrefix + id.uuidString, isDirectory: true)
    }

    static func chatVoiceURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(chatVoicePrefix + UUID().uuidString + ".m4a")
    }

    /// Run once per process, before recording jobs resume and before Vision can run.
    static func cleanAtLaunch() {
        let files = FileManager.default
        if let directories = try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil) {
            for directory in directories {
                let name = directory.lastPathComponent
                if isUploadDirectory(name) || hasTemporaryName(name, prefix: recordingExportPrefix) ||
                    hasTemporaryName(name, prefix: legacyPlaybackComparisonPrefix) ||
                    (directory.pathExtension == "m4a" && hasTemporaryName(directory.deletingPathExtension().lastPathComponent, prefix: chatVoicePrefix)) {
                    try? files.removeItem(at: directory)
                }
            }
        }
        removeLegacyInferenceCaches(files)
    }

    static func isUploadDirectory(_ name: String) -> Bool {
        hasTemporaryName(name, prefix: uploadPrefix)
    }

    private static func hasTemporaryName(_ name: String, prefix: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private static func removeLegacyInferenceCaches(_ files: FileManager) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: legacyInferenceCleanupKey),
              let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let identifier = Bundle.main.bundleIdentifier else { return }
        let appCaches = caches.appendingPathComponent(identifier, isDirectory: true)

        do {
            if files.fileExists(atPath: appCaches.path) {
                let properties = try appCaches.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                guard properties.isDirectory == true, properties.isSymbolicLink != true else { return }
                // Earlier local inference populated these framework caches. Rebuildable
                // Vision/GPU caches may be generated again by subsequent app use.
                for name in ["com.apple.e5rt.e5bundlecache", "com.apple.metalfe", "com.apple.metal"] {
                    let url = appCaches.appendingPathComponent(name, isDirectory: true)
                    if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
                }
            }
            defaults.set(true, forKey: legacyInferenceCleanupKey)
        } catch {
            NSLog("Legacy inference cache cleanup will retry at the next launch.")
        }
    }
}
