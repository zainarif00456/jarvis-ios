import AVFoundation
import CallKit
import Foundation
import JarvisCore
import os

/// Call mode: an earbud that sends an HFP "end call" / hang-up instead of media keys.
///
/// While a Jarvis call is live it is also registered with CallKit as an ongoing outgoing call, so a headset hang-up arrives
/// here as a `CXEndCallAction`. That action is NEVER fulfilled: it is failed and turned into a mute toggle (`onCommand(.endCall)`
/// goes through `EarbudTapRouter`, which maps it to toggleMute). The only way the call really ends is the on-screen End button:
/// `CallModel.endCall()` -> `onActiveChanged(false)` -> `callEnded()`, which tells CallKit the call is over without going
/// through an end action. System mute (`CXSetMutedCallAction`, e.g. the call UI or an earbud mute control) is a mute request.
///
/// Our own mute changes are pushed to CallKit so its UI stays in step; the echo callback for each is dropped by `EchoGuard`
/// (a late echo applied after a quick second tap is what made "unmute" fail).
///
/// NOT verified on a real device or compiled (no Mac here). Needs: no entitlement (outgoing CallKit call), the existing
/// `audio` background mode. Audio session ownership with CallKit is the thing to watch: see STATUS.md.
@MainActor
final class CallKitBridge: NSObject, CXProviderDelegate {
    /// An earbud / CallKit control asked for something. Routed to `CallModel.earbud`.
    var onCommand: ((EarbudCommand) -> Void)?
    /// A system mute request with its explicit value (CXSetMutedCallAction from outside).
    var onSystemMute: ((Bool) -> Void)?

    private let log = Logger(subsystem: "com.jarvis.talk", category: "callkit")
    private let provider: CXProvider
    private let controller = CXCallController()
    private var callUUID: UUID?
    private var echo = EchoGuard()

    override init() {
        let cfg = CXProviderConfiguration()
        cfg.supportsVideo = false
        cfg.maximumCallGroups = 1
        cfg.maximumCallsPerCallGroup = 1
        cfg.supportedHandleTypes = [.generic]
        cfg.includesCallsInRecents = false
        provider = CXProvider(configuration: cfg)
        super.init()
        provider.setDelegate(self, queue: nil)     // nil = main queue
    }

    // MARK: our side -> CallKit

    /// A Jarvis call became live.
    func callStarted() {
        guard callUUID == nil else { return }
        let id = UUID()
        callUUID = id
        echo.reset()
        let start = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: "Jarvis"))
        start.isVideo = false
        controller.request(CXTransaction(action: start)) { [weak self] error in
            if let error = error { self?.log.error("start call: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// The call is over (End button, server, failure). Reported straight to CallKit, never as an end action.
    func callEnded() {
        guard let id = callUUID else { return }
        callUUID = nil
        echo.reset()
        provider.reportCall(with: id, endedAt: Date(), reason: .remoteEnded)
    }

    /// Our mute state changed (any trigger): show it in CallKit too.
    func pushMuted(_ muted: Bool) {
        guard let id = callUUID else { return }
        echo.noteOwnRequest()
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted))) { [weak self] error in
            guard let error = error else { return }
            self?.log.error("set muted: \(error.localizedDescription, privacy: .public)")
            Task { @MainActor in self?.echo.ownRequestFailed() }
        }
    }

    // MARK: CXProviderDelegate

    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in self.callUUID = nil; self.echo.reset() }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        provider.reportOutgoingCall(with: action.callUUID, connectedAt: Date())
        action.fulfill()
    }

    /// The headset hang-up. Never ends the call: fail the action and count it as a tap (mute toggle).
    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        action.fail()
        Task { @MainActor in
            guard self.callUUID == action.callUUID else { return }
            self.onCommand?(.endCall)
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let muted = action.isMuted
        action.fulfill()
        Task { @MainActor in
            guard self.echo.shouldApplyIncoming() else { return }     // our own echo
            self.onSystemMute?(muted)
        }
    }

    /// Another call (a phone call) asks to hold ours: accept; the existing interruption logic owns what happens to the audio.
    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) { action.fulfill() }

    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) { action.fulfill() }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {}
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {}
}
