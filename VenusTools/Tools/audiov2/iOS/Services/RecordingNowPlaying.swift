import MediaPlayer
import UIKit

@MainActor
final class RecordingNowPlaying {
    enum Command: Sendable {
        case play, pause, toggle
        case seek(TimeInterval)
    }

    private var targets: [(MPRemoteCommand, Any)] = []
    private static let artwork: MPMediaItemArtwork? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = primary?["CFBundleIconFiles"] as? [String]
        guard let image = names?.reversed().compactMap({ UIImage(named: $0) }).first else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable size in
            image.preparingThumbnail(of: size) ?? image
        }
    }()

    init(handle: @escaping @MainActor @Sendable (Command) -> Bool) {
        func register(_ command: MPRemoteCommand, map: @escaping @Sendable (MPRemoteCommandEvent) -> Command?) {
            command.isEnabled = true
            let target = command.addTarget { @Sendable event in
                guard let action = map(event) else { return .commandFailed }
                if Thread.isMainThread {
                    return MainActor.assumeIsolated { handle(action) ? .success : .commandFailed }
                }
                // MediaPlayer may call off-main while the main thread is publishing a playback update.
                DispatchQueue.main.async { _ = handle(action) }
                return .success
            }
            targets.append((command, target))
        }
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { _ in .play }
        register(center.pauseCommand) { _ in .pause }
        register(center.togglePlayPauseCommand) { _ in .toggle }
        register(center.changePlaybackPositionCommand) { event in
            (event as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) }
        }
    }

    func update(id: UUID, title: String, duration: TimeInterval, elapsed: TimeInterval, rate: Float) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Venus",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyExternalContentIdentifier: id.uuidString,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyPlaybackRate: rate
        ]
        info[MPMediaItemPropertyArtwork] = Self.artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    deinit {
        for (command, target) in targets { command.removeTarget(target) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
