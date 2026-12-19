import MediaPlayer
import UIKit
import JarvisCore

/// Media-key mode: lock screen / Control Center / earbud and headset buttons for the call.
///
/// Every transport command (togglePlayPause = stem press and headset hook, play, pause, nextTrack, previousTrack, stop) is a
/// mute TOGGLE while a call is on, decided in `CallModel.earbud` (the single mute state). Not play=unmute / pause=mute: iOS
/// chooses play or pause from the state we published, and one lost update would make a press never unmute.
/// The Now Playing state is kept steady (always "playing", rate 1): a "paused" app loses the Now Playing slot after a while and
/// then earbud presses stop arriving. The muted state is shown in the card text instead.
///
/// NOT verified on a real device. See `CallKitBridge` for call mode (earbud hang-up) and TROUBLESHOOTING.md for fallbacks.
final class NowPlayingController: @unchecked Sendable {
    /// Called on the main thread. The call model decides whether there is a call to mute.
    var onCommand: (@MainActor (EarbudCommand) -> Void)?
    private let lock = NSLock()
    private var _active = false
    private var active: Bool { get { lock.lock(); defer { lock.unlock() }; return _active } set { lock.lock(); _active = newValue; lock.unlock() } }
    private var registered = false
    private var tokens: [(MPRemoteCommand, Any)] = []

    private func registerOnce() {
        guard !registered else { return }
        registered = true
        let c = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ command: EarbudCommand) {
            let t = cmd.addTarget { [weak self] _ in
                // the handler may run on any thread: answer at once, act on the main actor
                guard let self = self, self.active else { return .noActionableNowPlayingItem }
                Task { @MainActor in self.onCommand?(command) }
                return .success
            }
            tokens.append((cmd, t))
        }
        add(c.togglePlayPauseCommand, .togglePlayPause)
        add(c.playCommand, .play)
        add(c.pauseCommand, .pause)
        add(c.nextTrackCommand, .nextTrack)
        add(c.previousTrackCommand, .previousTrack)
        add(c.stopCommand, .stop)
        for cmd in all(c) { cmd.isEnabled = false }
        for cmd in [c.skipForwardCommand, c.skipBackwardCommand, c.seekForwardCommand, c.seekBackwardCommand,
                    c.changePlaybackPositionCommand] as [MPRemoteCommand] { cmd.isEnabled = false }
    }

    private func all(_ c: MPRemoteCommandCenter) -> [MPRemoteCommand] {
        [c.togglePlayPauseCommand, c.playCommand, c.pauseCommand, c.nextTrackCommand, c.previousTrackCommand, c.stopCommand]
    }

    func setActive(_ on: Bool, muted: Bool) {
        let c = MPRemoteCommandCenter.shared()
        if on {
            registerOnce()
            active = true
            for cmd in all(c) { cmd.isEnabled = true }
            UIApplication.shared.beginReceivingRemoteControlEvents()
            update(muted: muted)
        } else if active {
            active = false
            for cmd in all(c) { cmd.isEnabled = false }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            UIApplication.shared.endReceivingRemoteControlEvents()
        }
    }

    /// Lock screen / Control Center card: "Jarvis call", and whether the microphone is live or muted.
    /// Also re-called on scene changes and route changes so the Now Playing slot is re-asserted.
    func update(muted: Bool) {
        guard active else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Jarvis call",
            MPMediaItemPropertyArtist: muted ? "Microphone muted" : "Microphone on",
            MPMediaItemPropertyAlbumTitle: "JarvisTalk",
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,       // steady on purpose: see the class comment
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }
}
