@preconcurrency import CryptoTokenKit
import Foundation
import YKBarCore

/// Observes macOS smartcard slots and performs a single non-destructive Management APDU read
/// (`GET_DEVICE_INFO`) per newly attached YubiKey when idle, never during active touch requests.
final class SmartCardProbe {
    struct ProbedSlot: Sendable {
        let slotName: String
        let info: YubiKeyDeviceInfo
    }

    var onSlotsUpdated: (([ProbedSlot]) -> Void)?
    var isTouchActive: (() -> Bool)?

    private var slotObservation: NSKeyValueObservation?
    private var cache: [String: YubiKeyDeviceInfo] = [:]
    private var inFlight: Set<String> = []

    func start() {
        guard let manager = TKSmartCardSlotManager.default else {
            NSLog("YKBar: TKSmartCardSlotManager unavailable (missing com.apple.security.smartcard entitlement?)")
            return
        }

        slotObservation = manager.observe(\.slotNames, options: [.initial, .new]) { [weak self] mgr, _ in
            let names = mgr.slotNames
            Task { @MainActor [weak self] in
                self?.handleSlotNamesChanged(names)
            }
        }
    }

    func stop() {
        slotObservation?.invalidate()
        slotObservation = nil
        cache.removeAll()
        inFlight.removeAll()
    }

    func refreshIfIdle() {
        guard let manager = TKSmartCardSlotManager.default else { return }
        handleSlotNamesChanged(manager.slotNames)
    }

    private func handleSlotNamesChanged(_ names: [String]) {
        let yubikeySlots = names.filter { $0.localizedCaseInsensitiveContains("YubiKey") }
        let activeSet = Set(yubikeySlots)
        let hadRemovals = cache.keys.contains { !activeSet.contains($0) }
        cache = cache.filter { activeSet.contains($0.key) }

        if hadRemovals {
            emitSnapshot()
        }

        for name in yubikeySlots where cache[name] == nil && !inFlight.contains(name) {
            inFlight.insert(name)
            Task { [weak self] in
                // Small settle delay avoids racing a freshly plugged-in card or immediate auth operation.
                try? await Task.sleep(for: .milliseconds(350))
                guard let self else { return }
                if self.isTouchActive?() == true {
                    self.inFlight.remove(name)
                    return
                }
                let info = await Self.probeSlot(named: name)
                self.inFlight.remove(name)
                if let info {
                    self.cache[name] = info
                    self.emitSnapshot()
                }
            }
        }
    }

    private func emitSnapshot() {
        let results = cache.keys.sorted().compactMap { name in
            cache[name].map { ProbedSlot(slotName: name, info: $0) }
        }
        onSlotsUpdated?(results)
    }

    private nonisolated static func probeSlot(named slotName: String) async -> YubiKeyDeviceInfo? {
        guard let manager = TKSmartCardSlotManager.default else { return nil }

        return await withCheckedContinuation { continuation in
            let box = OnceContinuation(continuation)
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                box.resume(returning: nil)
            }

            manager.getSlot(withName: slotName) { slot in
                guard let card = slot?.makeSmartCard() else {
                    box.resume(returning: nil)
                    return
                }
                card.beginSession { ok, _ in
                    guard ok else {
                        box.resume(returning: nil)
                        return
                    }
                    let select = Data(YubiKeyManagementParser.selectManagementAPDU)
                    card.transmit(select) { response, _ in
                        guard let response, response.count >= 2,
                              response[response.count - 2] == 0x90,
                              response[response.count - 1] == 0x00
                        else {
                            card.endSession()
                            box.resume(returning: nil)
                            return
                        }
                        readPages(card: card, page: 0, accumulated: []) { pages in
                            card.endSession()
                            box.resume(returning: YubiKeyManagementParser.parse(pages: pages))
                        }
                    }
                }
            }
        }
    }

    private nonisolated static func readPages(
        card: TKSmartCard,
        page: UInt8,
        accumulated: [[UInt8]],
        completion: @escaping @Sendable ([[UInt8]]) -> Void
    ) {
        let apdu = Data(YubiKeyManagementParser.getDeviceInfoAPDU(page: page))
        card.transmit(apdu) { response, _ in
            guard let response, response.count >= 2,
                  response[response.count - 2] == 0x90,
                  response[response.count - 1] == 0x00
            else {
                completion(accumulated)
                return
            }
            let bytes = Array(response)
            let nextAccumulated = accumulated + [bytes]
            let parsed = YubiKeyManagementParser.parse(pages: [bytes])
            if parsed?.hasMoreData == true, page < 3 {
                readPages(card: card, page: page + 1, accumulated: nextAccumulated, completion: completion)
            } else {
                completion(nextAccumulated)
            }
        }
    }
}

private nonisolated final class OnceContinuation<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }
}
