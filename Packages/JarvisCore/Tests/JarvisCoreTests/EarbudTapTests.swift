import XCTest
@testable import JarvisCore

final class EarbudTapTests: XCTestCase {
    func testEveryCommandTogglesWhileCallLiveAndNeverIsAnythingElse() {
        for cmd in [EarbudCommand.togglePlayPause, .play, .pause, .nextTrack, .previousTrack, .stop, .endCall] {
            var r = EarbudTapRouter()
            XCTAssertEqual(r.decide(cmd, callLive: true, now: 10), .toggleMute, "\(cmd)")
        }
    }
    func testNoCallMeansIgnore() {
        var r = EarbudTapRouter()
        for cmd in EarbudCommand.allCases { XCTAssertEqual(r.decide(cmd, callLive: false, now: 1), .ignore) }
    }
    func testRepeatedPressesAlwaysToggleSoUnmuteWorks() {
        var r = EarbudTapRouter(); var muted = false
        // mix of command kinds, one second apart: pause twice in a row must still flip (the old play=unmute/pause=mute bug)
        for (i, cmd) in [EarbudCommand.togglePlayPause, .pause, .pause, .play, .nextTrack, .endCall, .togglePlayPause].enumerated() {
            if r.decide(cmd, callLive: true, now: Double(i)) == .toggleMute { muted.toggle() }
            XCTAssertEqual(muted, i % 2 == 0, "press \(i + 1)")
        }
    }
    func testOnePressDeliveredTwiceTogglesOnce() {
        var r = EarbudTapRouter()
        XCTAssertEqual(r.decide(.togglePlayPause, callLive: true, now: 5.00), .toggleMute)
        XCTAssertEqual(r.decide(.pause, callLive: true, now: 5.03), .coalesced)
        XCTAssertEqual(r.decide(.togglePlayPause, callLive: true, now: 5.50), .toggleMute)
    }
    func testSystemMuteCarriesItsValue() {
        var r = EarbudTapRouter()
        XCTAssertEqual(r.decide(.systemMute, callLive: true, now: 1), .setMuted(true))
        XCTAssertEqual(r.decide(.systemUnmute, callLive: true, now: 1), .setMuted(false))
    }
    func testEchoGuardDropsOwnEchoesButAppliesOutsideRequests() {
        var g = EchoGuard()
        XCTAssertTrue(g.shouldApplyIncoming(), "nothing outstanding: a real request")
        g.noteOwnRequest(); g.noteOwnRequest()          // two quick taps
        XCTAssertFalse(g.shouldApplyIncoming()); XCTAssertFalse(g.shouldApplyIncoming())
        XCTAssertTrue(g.shouldApplyIncoming())
        g.noteOwnRequest(); g.ownRequestFailed()
        XCTAssertTrue(g.shouldApplyIncoming(), "a failed request leaves no echo to swallow")
        g.ownRequestFailed(); XCTAssertTrue(g.shouldApplyIncoming(), "never negative")
    }
}
