import Foundation
import Testing
@testable import YKBarCore

@Suite("TouchStateMachine")
struct TouchStateMachineTests {
    @Test func transitionsFromWaitingToTouchedAndRecordsHistory() {
        var machine = TouchStateMachine()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let requester = TouchRequester(title: "deploy@build-01", detail: "ssh", agent: "Claude Code", sourceKind: .ssh)

        let t1 = machine.handleFIDO(
            FIDOReportEvent(channel: 0x42, kind: .touchNeeded),
            deviceKey: "dev-1",
            requester: requester,
            keyLabel: "work-nano",
            now: start
        )
        guard case .startedWaiting(let touch) = t1.effect else {
            Issue.record("Expected startedWaiting, got \(t1.effect)")
            return
        }
        #expect(touch.protocols == [.fido2])
        #expect(touch.requester == requester)
        #expect(t1.fidoExpirySchedule?.key == FIDOChannelKey(deviceKey: "dev-1", channel: 0x42))

        // Repeat keepalive does not restart the touch session.
        let t2 = machine.handleFIDO(
            FIDOReportEvent(channel: 0x42, kind: .touchNeeded),
            deviceKey: "dev-1",
            requester: nil,
            keyLabel: "work-nano",
            now: start.addingTimeInterval(0.2)
        )
        #expect(t2.effect == .none)

        // Completion reply transitions to .touched and writes history.
        let t3 = machine.handleFIDO(
            FIDOReportEvent(channel: 0x42, kind: .completed),
            deviceKey: "dev-1",
            requester: nil,
            keyLabel: "work-nano",
            now: start.addingTimeInterval(3.5)
        )
        guard case .resolved(let resolved, let outcome) = t3.effect else {
            Issue.record("Expected resolved, got \(t3.effect)")
            return
        }
        #expect(outcome == .touched)
        #expect(resolved.phase == .touched)
        #expect(machine.history.count == 1)
        #expect(machine.history[0].outcome == .touched)
        #expect(machine.history[0].duration == 3.5)
        #expect(machine.history[0].keyLabel == "work-nano")
    }

    @Test func dismissSuppressesRepeatedKeepalivesOnSameChannel() {
        var machine = TouchStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        _ = machine.handleFIDO(
            FIDOReportEvent(channel: 7, kind: .touchNeeded),
            deviceKey: "dev-1",
            requester: nil,
            keyLabel: "YubiKey",
            now: t0
        )
        let dismissed = machine.dismissActive(keyLabel: "YubiKey", now: t0.addingTimeInterval(1))
        guard case .resolved(_, .dismissed) = dismissed.effect else {
            Issue.record("Expected dismissed")
            return
        }
        #expect(machine.activeTouch == nil)

        // Subsequent keepalive on same channel stays suppressed.
        let again = machine.handleFIDO(
            FIDOReportEvent(channel: 7, kind: .touchNeeded),
            deviceKey: "dev-1",
            requester: nil,
            keyLabel: "YubiKey",
            now: t0.addingTimeInterval(1.1)
        )
        #expect(again.effect == .none)
        #expect(machine.activeTouch == nil)

        // New channel starts a fresh alert.
        let next = machine.handleFIDO(
            FIDOReportEvent(channel: 8, kind: .touchNeeded),
            deviceKey: "dev-1",
            requester: nil,
            keyLabel: "YubiKey",
            now: t0.addingTimeInterval(2.0)
        )
        guard case .startedWaiting = next.effect else {
            Issue.record("Expected startedWaiting on new channel")
            return
        }
    }

    @Test func tracksOpenPGPTimeExtensionAndCardResponse() {
        var machine = TouchStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let ext = "usbsmartcardreaderd[1:2] [com.apple.CryptoTokenKit:ccid] Time extension received"
        let ok = "usbsmartcardreaderd[1:2] [com.apple.CryptoTokenKit:ccid] Card response received"

        let t1 = machine.handleOpenPGPLine(ext, requester: nil, keyLabel: "YubiKey", now: t0)
        guard case .startedWaiting(let touch) = t1.effect else {
            Issue.record("Expected startedWaiting for OpenPGP")
            return
        }
        #expect(touch.protocols == [.openPGP])
        #expect(t1.pgpExpiryGeneration != nil)

        let t2 = machine.handleOpenPGPLine(ok, requester: nil, keyLabel: "YubiKey", now: t0.addingTimeInterval(2))
        guard case .resolved(_, .touched) = t2.effect else {
            Issue.record("Expected touched for OpenPGP card response")
            return
        }
        #expect(machine.history.first?.protocolLabel == "OpenPGP")
    }

    @Test func seizedClientTouchConfirmsCleanly() {
        var machine = TouchStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let req = TouchRequester(title: "deploy@build-01", detail: "ssh", agent: "Claude Code", sourceKind: .ssh)

        let started = machine.handleSeizeWaiting(deviceKey: "hid-1", requester: req, now: t0)
        guard case .startedWaiting(let touch) = started.effect else {
            Issue.record("Expected startedWaiting for seized client")
            return
        }
        #expect(touch.requester == req)

        #expect(machine.handleSeizeEnded(deviceKey: "hid-1", now: t0.addingTimeInterval(2.0)) == true)
        let confirmed = machine.confirmSeizeTouched(deviceKey: "hid-1", keyLabel: "work-nano", now: t0.addingTimeInterval(2.18))
        guard case .resolved(_, .touched) = confirmed.effect else {
            Issue.record("Expected touched confirmation after seize release")
            return
        }
        #expect(machine.history.first?.outcome == .touched)
        #expect(machine.history.first?.requesterTitle == "deploy@build-01")
    }

    @Test func orphanKeepaliveAfterInterruptedSeizeCancelsAndSuppresses() {
        var machine = TouchStateMachine()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        _ = machine.handleSeizeWaiting(deviceKey: "hid-1", requester: nil, now: t0)
        #expect(machine.handleSeizeEnded(deviceKey: "hid-1", now: t0.addingTimeInterval(1.5)) == true)

        // Orphan keepalive with no active HID client arrives right after Ctrl-C killed ssh-sk-helper.
        let orphan = machine.handleFIDO(
            FIDOReportEvent(channel: 0xDEAD, kind: .touchNeeded),
            deviceKey: "hid-1",
            hasClient: false,
            requester: nil,
            keyLabel: "work-nano",
            now: t0.addingTimeInterval(1.6)
        )
        guard case .resolved(_, .cancelled) = orphan.effect else {
            Issue.record("Expected cancelled on orphan keepalive, got \(orphan.effect)")
            return
        }
        #expect(machine.activeTouch == nil)

        // Subsequent keepalives on the same orphaned channel stay suppressed.
        let repeatOrphan = machine.handleFIDO(
            FIDOReportEvent(channel: 0xDEAD, kind: .touchNeeded),
            deviceKey: "hid-1",
            hasClient: false,
            requester: nil,
            keyLabel: "work-nano",
            now: t0.addingTimeInterval(1.7)
        )
        #expect(repeatOrphan.effect == .none)
        #expect(machine.activeTouch == nil)
    }
}
