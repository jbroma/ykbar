import Foundation

public enum TouchProtocol: String, Codable, Hashable, Sendable {
    case fido2 = "FIDO2"
    case openPGP = "OpenPGP"
}

public enum TouchOutcome: String, Codable, Hashable, Sendable {
    case touched
    case cancelled
    case dismissed
    case timedOut
}

public enum TouchPhase: Equatable, Sendable {
    case waiting
    case touched
}

public struct ActiveTouch: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var protocols: Set<TouchProtocol>
    public var deviceKey: String?
    public var requester: TouchRequester?
    public let startedAt: Date
    public var phase: TouchPhase
    public var resolvedAt: Date?

    public init(
        id: UUID = UUID(),
        protocols: Set<TouchProtocol>,
        deviceKey: String? = nil,
        requester: TouchRequester? = nil,
        startedAt: Date,
        phase: TouchPhase = .waiting,
        resolvedAt: Date? = nil
    ) {
        self.id = id
        self.protocols = protocols
        self.deviceKey = deviceKey
        self.requester = requester
        self.startedAt = startedAt
        self.phase = phase
        self.resolvedAt = resolvedAt
    }

    public var protocolLabel: String {
        protocols.map(\.rawValue).sorted().joined(separator: " + ")
    }
}

public struct TouchHistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let protocolLabel: String
    public let keyLabel: String
    public let requesterTitle: String
    public let requesterDetail: String?
    public let agent: String?
    public let startedAt: Date
    public let duration: TimeInterval
    public let outcome: TouchOutcome

    public init(
        id: UUID = UUID(),
        protocolLabel: String,
        keyLabel: String,
        requesterTitle: String,
        requesterDetail: String? = nil,
        agent: String? = nil,
        startedAt: Date,
        duration: TimeInterval,
        outcome: TouchOutcome
    ) {
        self.id = id
        self.protocolLabel = protocolLabel
        self.keyLabel = keyLabel
        self.requesterTitle = requesterTitle
        self.requesterDetail = requesterDetail
        self.agent = agent
        self.startedAt = startedAt
        self.duration = duration
        self.outcome = outcome
    }
}

public struct TouchTransition: Equatable, Sendable {
    public enum Effect: Equatable, Sendable {
        case none
        case startedWaiting(ActiveTouch)
        case updated(ActiveTouch)
        case resolved(ActiveTouch, TouchOutcome)
    }

    public let effect: Effect
    public let fidoExpirySchedule: (key: FIDOChannelKey, generation: UInt64)?
    public let pgpExpiryGeneration: UInt64?

    public init(
        effect: Effect,
        fidoExpirySchedule: (key: FIDOChannelKey, generation: UInt64)? = nil,
        pgpExpiryGeneration: UInt64? = nil
    ) {
        self.effect = effect
        self.fidoExpirySchedule = fidoExpirySchedule
        self.pgpExpiryGeneration = pgpExpiryGeneration
    }

    public static func == (lhs: TouchTransition, rhs: TouchTransition) -> Bool {
        lhs.effect == rhs.effect
            && lhs.fidoExpirySchedule?.key == rhs.fidoExpirySchedule?.key
            && lhs.fidoExpirySchedule?.generation == rhs.fidoExpirySchedule?.generation
            && lhs.pgpExpiryGeneration == rhs.pgpExpiryGeneration
    }
}

/// Pure state machine coordinating:
/// - non-seized FIDO2 CTAPHID channels (WebAuthn, browsers),
/// - seized FIDO2 HID clients (OpenSSH `ssh-sk-helper`, `libfido2`, `pam_u2f`),
/// - OpenPGP CCID time-extension logs.
public struct TouchStateMachine: Sendable {
    public static let maxFIDOChannels = 64
    public static let maxHistoryCount = 30
    public static let orphanSuppressionWindow: TimeInterval = 5.0

    private var fidoWaiting: [FIDOChannelKey: UInt64] = [:]
    private var dismissedChannels: Set<FIDOChannelKey> = []
    private var fidoGeneration: UInt64 = 0

    private var seizedWaiting: Set<String> = []
    private var seizedPendingConfirm: Set<String> = []
    private var dismissedSeizedDevices: Set<String> = []
    private var lastSeizeRelease: [String: Date] = [:]

    private var pgpWaiting = false
    private var pgpDismissed = false
    private var pgpGeneration: UInt64 = 0

    public private(set) var activeTouch: ActiveTouch?
    public private(set) var history: [TouchHistoryEntry] = []

    public init() {}

    public var isWaiting: Bool {
        activeTouch?.phase == .waiting
    }

    public static func isPGPTimeExtension(_ line: String) -> Bool {
        line.contains("com.apple.CryptoTokenKit:ccid") && line.hasSuffix("Time extension received")
    }

    public static func isPGPCardResponse(_ line: String) -> Bool {
        line.contains("com.apple.CryptoTokenKit:ccid") && line.hasSuffix("Card response received")
    }

    // MARK: - Seized FIDO2 clients (libfido2 / OpenSSH ssh-sk-helper)

    /// Called once a seized FIDO2 client remains attached past the short probe debounce.
    public mutating func handleSeizeWaiting(
        deviceKey: String,
        requester: TouchRequester?,
        now: Date
    ) -> TouchTransition {
        seizedPendingConfirm.remove(deviceKey)
        dismissedSeizedDevices.remove(deviceKey)
        lastSeizeRelease.removeValue(forKey: deviceKey)
        seizedWaiting.insert(deviceKey)

        if var current = activeTouch, current.phase == .waiting {
            current.protocols.insert(.fido2)
            if current.deviceKey == nil { current.deviceKey = deviceKey }
            if current.requester == nil, let requester { current.requester = requester }
            let changed = current != activeTouch
            activeTouch = current
            return TouchTransition(effect: changed ? .updated(current) : .none)
        }

        let touch = ActiveTouch(
            protocols: currentProtocols(including: .fido2),
            deviceKey: deviceKey,
            requester: requester,
            startedAt: now,
            phase: .waiting
        )
        activeTouch = touch
        return TouchTransition(effect: .startedWaiting(touch))
    }

    /// Called when a seizing FIDO2 client closes. Returns `true` if a confirmation grace check
    /// should run to distinguish a real touch from an interrupted client leaving orphan blinks.
    public mutating func handleSeizeEnded(deviceKey: String, now: Date) -> Bool {
        lastSeizeRelease[deviceKey] = now
        let wasDismissed = dismissedSeizedDevices.remove(deviceKey) != nil
        let wasWaiting = seizedWaiting.remove(deviceKey) != nil
        if wasWaiting && !wasDismissed {
            seizedPendingConfirm.insert(deviceKey)
            return true
        }
        return false
    }

    /// Called after the short post-release grace window if no orphaned keepalive cancelled it.
    public mutating func confirmSeizeTouched(
        deviceKey: String,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        guard seizedPendingConfirm.remove(deviceKey) != nil else {
            return TouchTransition(effect: .none)
        }
        return finishIfIdle(outcome: .touched, keyLabel: keyLabel, now: now)
    }

    // MARK: - Non-seized FIDO2 CTAPHID reports

    public mutating func handleFIDO(
        _ event: FIDOReportEvent,
        deviceKey: String,
        hasClient: Bool = true,
        requester: TouchRequester?,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        let key = FIDOChannelKey(deviceKey: deviceKey, channel: event.channel)

        switch event.kind {
        case .touchNeeded:
            // An orphaned keepalive arriving right after a seized client exited means the caller
            // was interrupted (e.g. Ctrl-C) rather than touched. Cancel cleanly and suppress this
            // orphan channel so the key's remaining blinks do not re-trigger the HUD.
            if !hasClient {
                if seizedPendingConfirm.remove(deviceKey) != nil {
                    dismissedChannels.insert(key)
                    return finishIfIdle(outcome: .cancelled, keyLabel: keyLabel, now: now)
                }
                if let releasedAt = lastSeizeRelease[deviceKey],
                   now.timeIntervalSince(releasedAt) <= Self.orphanSuppressionWindow
                {
                    dismissedChannels.insert(key)
                    return TouchTransition(effect: .none)
                }
            }

            guard fidoWaiting[key] != nil || fidoWaiting.count < Self.maxFIDOChannels else {
                return TouchTransition(effect: .none)
            }
            fidoGeneration &+= 1
            let gen = fidoGeneration
            let wasAlreadyWaiting = fidoWaiting[key] != nil
            fidoWaiting[key] = gen

            if dismissedChannels.contains(key) {
                return TouchTransition(effect: .none, fidoExpirySchedule: (key, gen))
            }

            if var current = activeTouch, current.phase == .waiting {
                current.protocols.insert(.fido2)
                if current.deviceKey == nil { current.deviceKey = deviceKey }
                if current.requester == nil, let requester { current.requester = requester }
                let changed = current != activeTouch
                activeTouch = current
                return TouchTransition(
                    effect: changed ? .updated(current) : .none,
                    fidoExpirySchedule: (key, gen)
                )
            }

            if !wasAlreadyWaiting || activeTouch == nil || activeTouch?.phase == .touched {
                let touch = ActiveTouch(
                    protocols: currentProtocols(including: .fido2),
                    deviceKey: deviceKey,
                    requester: requester,
                    startedAt: now,
                    phase: .waiting
                )
                activeTouch = touch
                return TouchTransition(effect: .startedWaiting(touch), fidoExpirySchedule: (key, gen))
            }
            return TouchTransition(effect: .none, fidoExpirySchedule: (key, gen))

        case .processing:
            let removed = fidoWaiting.removeValue(forKey: key) != nil
            dismissedChannels.remove(key)
            guard removed else { return TouchTransition(effect: .none) }
            return finishIfIdle(outcome: .cancelled, keyLabel: keyLabel, now: now)

        case .completed:
            let removed = fidoWaiting.removeValue(forKey: key) != nil
            dismissedChannels.remove(key)
            guard removed else { return TouchTransition(effect: .none) }
            return finishIfIdle(outcome: .touched, keyLabel: keyLabel, now: now)

        case .error:
            let removed = fidoWaiting.removeValue(forKey: key) != nil
            dismissedChannels.remove(key)
            guard removed else { return TouchTransition(effect: .none) }
            return finishIfIdle(outcome: .cancelled, keyLabel: keyLabel, now: now)
        }
    }

    public mutating func expireFIDO(
        _ key: FIDOChannelKey,
        generation: UInt64,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        guard fidoWaiting[key] == generation else { return TouchTransition(effect: .none) }
        fidoWaiting.removeValue(forKey: key)
        dismissedChannels.remove(key)
        return finishIfIdle(outcome: .timedOut, keyLabel: keyLabel, now: now)
    }

    public mutating func removeFIDODevice(
        _ deviceKey: String,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        let hadFIDO = fidoWaiting.keys.contains { $0.deviceKey == deviceKey }
        let hadSeize = seizedWaiting.remove(deviceKey) != nil || seizedPendingConfirm.remove(deviceKey) != nil
        fidoWaiting = fidoWaiting.filter { $0.key.deviceKey != deviceKey }
        dismissedChannels = dismissedChannels.filter { $0.deviceKey != deviceKey }
        dismissedSeizedDevices.remove(deviceKey)
        lastSeizeRelease.removeValue(forKey: deviceKey)
        guard hadFIDO || hadSeize else { return TouchTransition(effect: .none) }
        return finishIfIdle(outcome: .cancelled, keyLabel: keyLabel, now: now)
    }

    // MARK: - OpenPGP CCID logs

    public mutating func handleOpenPGPLine(
        _ line: String,
        requester: TouchRequester?,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        if Self.isPGPTimeExtension(line) {
            pgpGeneration &+= 1
            let gen = pgpGeneration
            pgpWaiting = true

            if pgpDismissed {
                return TouchTransition(effect: .none, pgpExpiryGeneration: gen)
            }

            if var current = activeTouch, current.phase == .waiting {
                current.protocols.insert(.openPGP)
                if current.requester == nil, let requester { current.requester = requester }
                let changed = current != activeTouch
                activeTouch = current
                return TouchTransition(
                    effect: changed ? .updated(current) : .none,
                    pgpExpiryGeneration: gen
                )
            }

            let touch = ActiveTouch(
                protocols: currentProtocols(including: .openPGP),
                deviceKey: nil,
                requester: requester,
                startedAt: now,
                phase: .waiting
            )
            activeTouch = touch
            return TouchTransition(effect: .startedWaiting(touch), pgpExpiryGeneration: gen)
        }

        if Self.isPGPCardResponse(line), pgpWaiting {
            pgpWaiting = false
            pgpDismissed = false
            return finishIfIdle(outcome: .touched, keyLabel: keyLabel, now: now)
        }

        return TouchTransition(effect: .none)
    }

    public mutating func expireOpenPGP(
        generation: UInt64,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        guard pgpWaiting, pgpGeneration == generation else { return TouchTransition(effect: .none) }
        pgpWaiting = false
        pgpDismissed = false
        return finishIfIdle(outcome: .timedOut, keyLabel: keyLabel, now: now)
    }

    // MARK: - Dismissal & cleanup

    public mutating func dismissActive(keyLabel: String, now: Date) -> TouchTransition {
        guard var current = activeTouch, current.phase == .waiting else {
            return TouchTransition(effect: .none)
        }
        for key in fidoWaiting.keys {
            dismissedChannels.insert(key)
        }
        for dev in seizedWaiting {
            dismissedSeizedDevices.insert(dev)
        }
        seizedPendingConfirm.removeAll()
        if pgpWaiting {
            pgpDismissed = true
        }
        current.resolvedAt = now
        recordHistory(for: current, keyLabel: keyLabel, outcome: .dismissed, now: now)
        activeTouch = nil
        return TouchTransition(effect: .resolved(current, .dismissed))
    }

    public mutating func clearResolvedIfMatching(_ id: UUID) {
        if activeTouch?.id == id, activeTouch?.phase == .touched {
            activeTouch = nil
        }
    }

    public mutating func clearHistory() {
        history.removeAll()
    }

    private func currentProtocols(including proto: TouchProtocol) -> Set<TouchProtocol> {
        var set: Set<TouchProtocol> = [proto]
        if !fidoWaiting.isEmpty || !seizedWaiting.isEmpty { set.insert(.fido2) }
        if pgpWaiting { set.insert(.openPGP) }
        return set
    }

    private mutating func finishIfIdle(
        outcome: TouchOutcome,
        keyLabel: String,
        now: Date
    ) -> TouchTransition {
        let activeFIDO = fidoWaiting.keys.contains { !dismissedChannels.contains($0) }
            || seizedWaiting.contains { !dismissedSeizedDevices.contains($0) }
            || !seizedPendingConfirm.isEmpty
        let activePGP = pgpWaiting && !pgpDismissed
        if activeFIDO || activePGP {
            if var current = activeTouch, current.phase == .waiting {
                var remaining: Set<TouchProtocol> = []
                if activeFIDO { remaining.insert(.fido2) }
                if activePGP { remaining.insert(.openPGP) }
                current.protocols = remaining
                activeTouch = current
                return TouchTransition(effect: .updated(current))
            }
            return TouchTransition(effect: .none)
        }

        guard var current = activeTouch, current.phase == .waiting else {
            return TouchTransition(effect: .none)
        }

        current.resolvedAt = now
        recordHistory(for: current, keyLabel: keyLabel, outcome: outcome, now: now)

        if outcome == .touched {
            current.phase = .touched
            activeTouch = current
        } else {
            activeTouch = nil
        }
        return TouchTransition(effect: .resolved(current, outcome))
    }

    private mutating func recordHistory(
        for touch: ActiveTouch,
        keyLabel: String,
        outcome: TouchOutcome,
        now: Date
    ) {
        let entry = TouchHistoryEntry(
            id: touch.id,
            protocolLabel: touch.protocolLabel,
            keyLabel: keyLabel,
            requesterTitle: touch.requester?.title ?? "\(touch.protocolLabel) request",
            requesterDetail: touch.requester?.detail,
            agent: touch.requester?.agent,
            startedAt: touch.startedAt,
            duration: max(0, now.timeIntervalSince(touch.startedAt)),
            outcome: outcome
        )
        history.insert(entry, at: 0)
        if history.count > Self.maxHistoryCount {
            history.removeLast(history.count - Self.maxHistoryCount)
        }
    }
}
