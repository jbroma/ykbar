import AppKit
import Foundation
import ServiceManagement
import YKBarCore

@Observable
final class AppModel {
    var settings: YKBarSettings {
        didSet {
            guard settings != oldValue else { return }
            settingsStore.save(settings)
            applySettingsChanges(from: oldValue)
        }
    }

    private(set) var connectedKeys: [ConnectedYubiKey] = []
    private(set) var activeTouch: ActiveTouch?
    private(set) var history: [TouchHistoryEntry] = []
    private(set) var launchAtLogin: Bool = false

    var onStatusChange: (() -> Void)?
    var verbose = false

    private let settingsStore = SettingsStore()
    private let fidoMonitor = FIDOMonitor()
    private let smartCardProbe = SmartCardProbe()
    private let openPGPMonitor = OpenPGPMonitor()
    private let soundAlert = SoundAlert()
    private let hudController = TouchHUDController()
    private let edgeGlowController = EdgeGlowController()

    private var machine = TouchStateMachine()
    private var hidSnapshots: [String: FIDOMonitor.DeviceSnapshot] = [:]
    private var ccidSlots: [SmartCardProbe.ProbedSlot] = []
    private var fidoExpiryTasks: [FIDOChannelKey: Task<Void, Never>] = [:]
    private var seizeDebounceTasks: [String: Task<Void, Never>] = [:]
    private var seizeConfirmTasks: [String: Task<Void, Never>] = [:]
    private var pgpExpiryTask: Task<Void, Never>?
    private var resolvedClearTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?

    init() {
        settings = settingsStore.load()
        refreshLaunchAtLogin()
        wireMonitors()
    }

    func start() {
        fidoMonitor.verbose = verbose
        fidoMonitor.start()
        smartCardProbe.start()
        if settings.monitorOpenPGP {
            openPGPMonitor.start()
        }
    }

    func stop() {
        previewTask?.cancel()
        resolvedClearTask?.cancel()
        pgpExpiryTask?.cancel()
        fidoExpiryTasks.values.forEach { $0.cancel() }
        fidoExpiryTasks.removeAll()
        seizeDebounceTasks.values.forEach { $0.cancel() }
        seizeDebounceTasks.removeAll()
        seizeConfirmTasks.values.forEach { $0.cancel() }
        seizeConfirmTasks.removeAll()
        soundAlert.stop()
        hudController.hideImmediately()
        edgeGlowController.hideImmediately()
        fidoMonitor.stop()
        smartCardProbe.stop()
        openPGPMonitor.stop()
    }

    func displayName(forKeyDeviceKey deviceKey: String?) -> String {
        if let deviceKey, let key = connectedKeys.first(where: { $0.deviceKey == deviceKey }) {
            return key.displayName(nicknames: settings.keyNicknames)
        }
        if connectedKeys.count == 1, let only = connectedKeys.first {
            return only.displayName(nicknames: settings.keyNicknames)
        }
        return "YubiKey"
    }

    func activeKey(for touch: ActiveTouch) -> ConnectedYubiKey? {
        if let deviceKey = touch.deviceKey {
            return connectedKeys.first(where: { $0.deviceKey == deviceKey })
        }
        return connectedKeys.count == 1 ? connectedKeys.first : nil
    }

    func setNickname(_ nickname: String, for keyID: String) {
        var next = settings
        next.setNickname(nickname, for: keyID)
        settings = next
    }

    func dismissActiveTouch() {
        previewTask?.cancel()
        previewTask = nil
        let label = displayName(forKeyDeviceKey: activeTouch?.deviceKey)
        let transition = machine.dismissActive(keyLabel: label, now: Date())
        apply(transition)
    }

    func clearHistory() {
        machine.clearHistory()
        history = machine.history
    }

    func playSoundPreview(_ name: String) {
        soundAlert.playOnce(named: name)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("YKBar: SMAppService update failed: %@", error.localizedDescription)
        }
        refreshLaunchAtLogin()
    }

    func refreshLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Triggers a simulated touch flow so the user can preview HUD placement, glow, sound, and checkmark.
    func previewTouch(kind: TouchProtocol, holdSeconds: Double = 3.2) {
        previewTask?.cancel()
        resolvedClearTask?.cancel()

        let key = connectedKeys.first
        let requester: TouchRequester = switch kind {
        case .fido2:
            TouchRequester(
                title: "deploy@build-01",
                detail: "simulated preview · ssh",
                agent: "Claude Code",
                sourceKind: .ssh
            )
        case .openPGP:
            TouchRequester(
                title: "feat: add Liquid Glass touch HUD",
                detail: "simulated preview · gpg",
                agent: nil,
                sourceKind: .gpg
            )
        }

        let preview = ActiveTouch(
            protocols: [kind],
            deviceKey: key?.deviceKey,
            requester: requester,
            startedAt: Date(),
            phase: .waiting
        )
        activeTouch = preview
        onStatusChange?()
        showAlerts(for: preview)

        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(holdSeconds))
            guard !Task.isCancelled, let self else { return }
            self.soundAlert.stop()
            var confirmed = preview
            confirmed.phase = .touched
            confirmed.resolvedAt = Date()
            self.activeTouch = confirmed
            self.onStatusChange?()
            self.hudController.update(touch: confirmed, model: self)
            self.edgeGlowController.confirmAndHide(settings: self.settings)

            try? await Task.sleep(for: .milliseconds(1150))
            guard !Task.isCancelled else { return }
            if self.activeTouch?.id == confirmed.id {
                self.activeTouch = nil
                self.hudController.hide()
                self.onStatusChange?()
            }
        }
    }

    private func wireMonitors() {
        smartCardProbe.isTouchActive = { [weak self] in
            self?.machine.isWaiting ?? false
        }

        fidoMonitor.onDeviceAdded = { [weak self] snapshot in
            guard let self else { return }
            self.hidSnapshots[snapshot.deviceKey] = snapshot
            self.rebuildConnectedKeys()
            self.smartCardProbe.refreshIfIdle()
        }

        fidoMonitor.onDeviceRemoved = { [weak self] deviceKey in
            guard let self else { return }
            self.seizeDebounceTasks.removeValue(forKey: deviceKey)?.cancel()
            self.seizeConfirmTasks.removeValue(forKey: deviceKey)?.cancel()
            let label = self.displayName(forKeyDeviceKey: deviceKey)
            self.hidSnapshots.removeValue(forKey: deviceKey)
            self.rebuildConnectedKeys()
            let transition = self.machine.removeFIDODevice(deviceKey, keyLabel: label, now: Date())
            self.apply(transition)
        }

        fidoMonitor.onSeizeStarted = { [weak self] deviceKey, initialPIDs in
            guard let self else { return }
            self.seizeConfirmTasks.removeValue(forKey: deviceKey)?.cancel()
            self.seizeDebounceTasks.removeValue(forKey: deviceKey)?.cancel()
            let initialRequester = ProcessInspector.resolveRequester(candidatePIDs: initialPIDs)

            // Short debounce ignores fast non-touch probes (<400ms) while catching SSH/libfido2 touch waits.
            self.seizeDebounceTasks[deviceKey] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.seizeDebounceTasks.removeValue(forKey: deviceKey)
                let livePIDs = self.fidoMonitor.clientPIDs(forDeviceKey: deviceKey)
                let requester = initialRequester ?? ProcessInspector.resolveRequester(candidatePIDs: livePIDs)
                let transition = self.machine.handleSeizeWaiting(
                    deviceKey: deviceKey,
                    requester: requester,
                    now: Date()
                )
                self.apply(transition)
            }
        }

        fidoMonitor.onSeizeEnded = { [weak self] deviceKey in
            guard let self else { return }
            self.seizeDebounceTasks.removeValue(forKey: deviceKey)?.cancel()
            guard self.machine.handleSeizeEnded(deviceKey: deviceKey, now: Date()) else { return }

            // Brief grace window checks if an orphaned CTAPHID_KEEPALIVE arrives (interrupted client),
            // otherwise confirms a genuine touch.
            self.seizeConfirmTasks.removeValue(forKey: deviceKey)?.cancel()
            self.seizeConfirmTasks[deviceKey] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let self else { return }
                self.seizeConfirmTasks.removeValue(forKey: deviceKey)
                let label = self.displayName(forKeyDeviceKey: deviceKey)
                let transition = self.machine.confirmSeizeTouched(
                    deviceKey: deviceKey,
                    keyLabel: label,
                    now: Date()
                )
                self.apply(transition)
            }
        }

        fidoMonitor.onReport = { [weak self] deviceKey, event, pids in
            guard let self else { return }
            let label = self.displayName(forKeyDeviceKey: deviceKey)
            let requester: TouchRequester? = if event.kind == .touchNeeded, self.machine.activeTouch?.requester == nil {
                ProcessInspector.resolveRequester(candidatePIDs: pids)
            } else {
                nil
            }
            let transition = self.machine.handleFIDO(
                event,
                deviceKey: deviceKey,
                hasClient: !pids.isEmpty,
                requester: requester,
                keyLabel: label,
                now: Date()
            )
            if case .resolved(_, .cancelled) = transition.effect {
                self.seizeConfirmTasks.removeValue(forKey: deviceKey)?.cancel()
            }
            self.apply(transition)
        }

        smartCardProbe.onSlotsUpdated = { [weak self] slots in
            guard let self else { return }
            self.ccidSlots = slots
            self.rebuildConnectedKeys()
        }

        openPGPMonitor.onLine = { [weak self] line in
            guard let self else { return }
            let label = self.displayName(forKeyDeviceKey: nil)
            let requester: TouchRequester? = if TouchStateMachine.isPGPTimeExtension(line),
                                                 self.machine.activeTouch?.requester == nil
            {
                ProcessInspector.resolveRequester(candidatePIDs: ProcessInspector.gpgAgentClientPIDs())
            } else {
                nil
            }
            let transition = self.machine.handleOpenPGPLine(
                line,
                requester: requester,
                keyLabel: label,
                now: Date()
            )
            self.apply(transition)
        }
    }

    private func applySettingsChanges(from previous: YKBarSettings) {
        if settings.monitorOpenPGP != previous.monitorOpenPGP {
            if settings.monitorOpenPGP {
                openPGPMonitor.start()
            } else {
                openPGPMonitor.stop()
            }
        }
        if let active = activeTouch {
            hudController.show(touch: active, model: self)
            if active.phase == .waiting {
                if settings.screenEdgeGlow {
                    edgeGlowController.show(settings: settings)
                } else {
                    edgeGlowController.hideImmediately()
                }
            }
        }
    }

    private func apply(_ transition: TouchTransition) {
        if let schedule = transition.fidoExpirySchedule {
            fidoExpiryTasks[schedule.key]?.cancel()
            fidoExpiryTasks[schedule.key] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self else { return }
                let label = self.displayName(forKeyDeviceKey: schedule.key.deviceKey)
                let expired = self.machine.expireFIDO(
                    schedule.key,
                    generation: schedule.generation,
                    keyLabel: label,
                    now: Date()
                )
                self.apply(expired)
            }
        }

        if let pgpGen = transition.pgpExpiryGeneration {
            pgpExpiryTask?.cancel()
            pgpExpiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                let label = self.displayName(forKeyDeviceKey: nil)
                let expired = self.machine.expireOpenPGP(
                    generation: pgpGen,
                    keyLabel: label,
                    now: Date()
                )
                self.apply(expired)
            }
        }

        history = machine.history

        switch transition.effect {
        case .none:
            break

        case .startedWaiting(let touch):
            if verbose {
                let who = touch.requester.map { "\($0.agent.map { "\($0): " } ?? "")\($0.title)\($0.detail.map { " (\($0))" } ?? "")" } ?? "unknown"
                let key = displayName(forKeyDeviceKey: touch.deviceKey)
                fputs("[ykbar] WAIT \(touch.protocolLabel) key=\(key) requester=\(who)\n", stderr)
            }
            previewTask?.cancel()
            resolvedClearTask?.cancel()
            activeTouch = touch
            onStatusChange?()
            showAlerts(for: touch)

        case .updated(let touch):
            if verbose {
                fputs("[ykbar] UPDATE \(touch.protocolLabel)\n", stderr)
            }
            activeTouch = touch
            onStatusChange?()
            hudController.update(touch: touch, model: self)

        case .resolved(let touch, let outcome):
            if verbose {
                fputs("[ykbar] RESOLVED \(touch.protocolLabel) outcome=\(outcome.rawValue)\n", stderr)
            }
            soundAlert.stop()
            if outcome == .touched {
                activeTouch = touch
                onStatusChange?()
                hudController.update(touch: touch, model: self)
                edgeGlowController.confirmAndHide(settings: settings)

                resolvedClearTask?.cancel()
                let resolvedID = touch.id
                resolvedClearTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(1150))
                    guard !Task.isCancelled, let self else { return }
                    self.machine.clearResolvedIfMatching(resolvedID)
                    if self.activeTouch?.id == resolvedID {
                        self.activeTouch = nil
                        self.hudController.hide()
                        self.onStatusChange?()
                    }
                }
            } else {
                activeTouch = nil
                hudController.hide()
                edgeGlowController.hideImmediately()
                onStatusChange?()
            }
        }
    }

    private func showAlerts(for touch: ActiveTouch) {
        hudController.show(touch: touch, model: self)
        if settings.screenEdgeGlow {
            edgeGlowController.show(settings: settings)
        }
        soundAlert.startWaitingAlert(
            soundName: settings.soundName,
            repeatSeconds: settings.repeatSoundSeconds
        )
    }

    private func rebuildConnectedKeys() {
        var hidKeys = hidSnapshots.values.map { snap -> ConnectedYubiKey in
            let serial = snap.usbSerial.flatMap(UInt32.init)
            let fw = snap.bcdDevice.flatMap(YubiKeyManagementParser.firmwareFromBCD)
            let caps = snap.productID.map(YubiKeyManagementParser.capabilitiesFromProductID) ?? [.fido2]
            let fallbackID = snap.locationID.map { "usb-\($0)" } ?? snap.deviceKey
            return ConnectedYubiKey(
                id: serial.map(String.init) ?? fallbackID,
                deviceKey: snap.deviceKey,
                locationID: snap.locationID,
                productName: snap.productName,
                productID: snap.productID,
                serial: serial,
                firmwareVersion: fw,
                enabledCapabilities: caps
            )
        }

        var matchedIndices: Set<Int> = []
        var extraCCIDKeys: [ConnectedYubiKey] = []

        for slot in ccidSlots {
            var matchIndex: Int?
            if let slotSerial = slot.info.serial {
                matchIndex = hidKeys.indices.first { idx in
                    !matchedIndices.contains(idx) && hidKeys[idx].serial == slotSerial
                }
            }
            if matchIndex == nil {
                matchIndex = hidKeys.indices.first { idx in
                    guard !matchedIndices.contains(idx) else { return false }
                    let candidate = hidKeys[idx]
                    guard candidate.enabledCapabilities.hasCCID else { return false }
                    if let fw = candidate.firmwareVersion, let slotFW = slot.info.firmwareVersion {
                        return fw == slotFW
                    }
                    return true
                }
            }

            if let idx = matchIndex {
                matchedIndices.insert(idx)
                hidKeys[idx] = hidKeys[idx].merging(management: slot.info, slotName: slot.slotName)
            } else {
                let id = slot.info.serial.map(String.init) ?? "ccid-\(slot.slotName)"
                extraCCIDKeys.append(
                    ConnectedYubiKey(
                        id: id,
                        slotName: slot.slotName,
                        productName: slot.slotName,
                        serial: slot.info.serial,
                        firmwareVersion: slot.info.firmwareVersion,
                        formFactor: slot.info.formFactor,
                        isFIPS: slot.info.isFIPS,
                        isSecurityKey: slot.info.isSecurityKey,
                        enabledCapabilities: slot.info.usbEnabled,
                        hasNFC: slot.info.hasNFC
                    )
                )
            }
        }

        let nicknames = settings.keyNicknames
        connectedKeys = (hidKeys + extraCCIDKeys).sorted {
            let lhs = $0.displayName(nicknames: nicknames)
            let rhs = $1.displayName(nicknames: nicknames)
            if lhs != rhs { return lhs.localizedStandardCompare(rhs) == .orderedAscending }
            return $0.id < $1.id
        }
        if verbose {
            let summary = connectedKeys.map { k in
                "\(k.displayName(nicknames: nicknames)) [model=\(k.displayModel) serial=\(k.serialString ?? "-") fw=\(k.firmwareVersion ?? "-") caps=\(k.enabledCapabilities.displayLabels.joined(separator: ","))]"
            }.joined(separator: "; ")
            fputs("[ykbar] KEYS (\(connectedKeys.count)): \(summary)\n", stderr)
        }
        onStatusChange?()
    }
}
