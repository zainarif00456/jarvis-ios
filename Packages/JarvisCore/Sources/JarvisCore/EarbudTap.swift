import Foundation

/// Everything an earbud / headset / lock-screen / system control can say to a live call, reduced to one decision.
///
/// Rule: while a call is on, EVERY one of these is a mute toggle and none of them can end the call. Only the on-screen End
/// button ends it. (Same rule as the desktop app: any non-volume key toggles mute; an HFP hang-up from the earbud is turned
/// into a toggle instead of a hang-up.)
public enum EarbudCommand: String, Sendable, CaseIterable {
    case togglePlayPause, play, pause, nextTrack, previousTrack, stop     // media-key mode (MPRemoteCommandCenter)
    case endCall                                                          // call mode: CallKit CXEndCallAction from the earbud
    case systemMute, systemUnmute                                         // CXSetMutedCallAction / AVAudioApplication
}

public enum EarbudDecision: Equatable, Sendable {
    case toggleMute
    case setMuted(Bool)
    /// No call to act on: let the system have the press.
    case ignore
    /// The second half of one press (already toggled): handled, do nothing more.
    case coalesced
}

/// Turns commands into decisions and swallows a double delivery of one physical press.
public struct EarbudTapRouter: Sendable {
    /// iOS can deliver one stem press as two commands (e.g. togglePlayPause then pause). One press = one toggle.
    public var coalesceWindow: TimeInterval
    private var lastToggleAt: TimeInterval?

    public init(coalesceWindow: TimeInterval = 0.12) { self.coalesceWindow = coalesceWindow }

    /// `callLive`: there is a call that can be muted. `now`: monotonic seconds.
    public mutating func decide(_ cmd: EarbudCommand, callLive: Bool, now: TimeInterval) -> EarbudDecision {
        guard callLive else { return .ignore }
        switch cmd {
        case .systemMute: return .setMuted(true)        // explicit system requests carry their own value
        case .systemUnmute: return .setMuted(false)
        default:
            // play / pause are deliberately NOT mute / unmute: iOS picks play or pause from the state we last published, and
            // a lost update would leave "pause" arriving while already muted, so the press would never unmute. Toggle always.
            if let last = lastToggleAt, now >= last, now - last < coalesceWindow { return .coalesced }
            lastToggleAt = now
            return .toggleMute
        }
    }
}

/// Tells our own echoes apart from real requests. When the app mutes (button, earbud) it tells the system (CallKit,
/// AVAudioApplication); the system answers with a callback for that same change. Applying that late echo would undo a quick
/// second tap (the "mute works once, the next press does not unmute" failure). Every own request is counted and its echo dropped.
public struct EchoGuard: Sendable {
    private var outstanding = 0
    public init() {}
    public mutating func noteOwnRequest() { outstanding += 1 }
    /// The own request failed, so no echo will come.
    public mutating func ownRequestFailed() { outstanding = max(0, outstanding - 1) }
    /// A system callback arrived. true = a real outside request, apply it; false = our own echo, drop it.
    public mutating func shouldApplyIncoming() -> Bool {
        if outstanding > 0 { outstanding -= 1; return false }
        return true
    }
    public mutating func reset() { outstanding = 0 }
}
