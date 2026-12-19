import AppKit
import Foundation
import YKBarCore

/// Native macOS `NSMenu` attached directly to `NSStatusItem` (rebuilt lazily on open).
final class MenuBarController: NSObject, NSMenuDelegate {
    private let model: AppModel
    private let openSettings: (SettingsSection) -> Void
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var pulseTask: Task<Void, Never>?
    private var pulsePhase = false

    private let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    init(model: AppModel, openSettings: @escaping (SettingsSection) -> Void) {
        self.model = model
        self.openSettings = openSettings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        model.onStatusChange = { [weak self] in
            self?.updateStatusIcon()
        }
        updateStatusIcon()
    }

    func updateStatusIcon() {
        guard let button = statusItem.button else { return }

        if let touch = model.activeTouch {
            if touch.phase == .touched {
                stopPulse()
                button.image = StatusBarIcon.image(for: .touched)
                button.alphaValue = 1.0
                button.toolTip = "YubiKey touched"
                return
            }
            startPulse()
            button.image = StatusBarIcon.image(for: .waiting(bright: pulsePhase))
            button.alphaValue = 1.0
            button.toolTip = "Touch your YubiKey"
            return
        }

        stopPulse()
        if model.connectedKeys.isEmpty {
            button.image = StatusBarIcon.image(for: .disconnected)
            button.alphaValue = 0.5
            button.toolTip = "YKBar: No YubiKey connected"
        } else {
            button.image = StatusBarIcon.image(for: .connected)
            button.alphaValue = 1.0
            let names = model.connectedKeys
                .map { $0.displayName(nicknames: model.settings.keyNicknames) }
                .joined(separator: ", ")
            button.toolTip = "YKBar: \(names)"
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let touch = model.activeTouch {
            let isTouched = touch.phase == .touched
            let keyName = model.displayName(forKeyDeviceKey: touch.deviceKey)
            let statusItem = NSMenuItem(
                title: isTouched ? "Touched \(keyName)" : "Waiting for \(keyName)…",
                action: nil,
                keyEquivalent: ""
            )
            statusItem.isEnabled = false
            statusItem.image = NSImage(
                systemSymbolName: isTouched ? "checkmark.circle.fill" : "hand.tap.fill",
                accessibilityDescription: nil
            )
            if let req = touch.requester {
                statusItem.subtitle = [req.agent, req.title].compactMap { $0 }.joined(separator: " · ")
            }
            menu.addItem(statusItem)

            if !isTouched {
                let dismiss = NSMenuItem(
                    title: "Dismiss Alert",
                    action: #selector(dismissAlert),
                    keyEquivalent: ""
                )
                dismiss.target = self
                menu.addItem(dismiss)
            }
            menu.addItem(.separator())
        }

        // Connected Keys
        menu.addItem(.sectionHeader(title: "Connected Keys"))
        if model.connectedKeys.isEmpty {
            let empty = NSMenuItem(title: "No YubiKey Connected", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for key in model.connectedKeys {
                menu.addItem(makeKeyItem(key))
            }
        }

        menu.addItem(.separator())

        // Recent Touches
        menu.addItem(.sectionHeader(title: "Recent Touches"))
        if model.history.isEmpty {
            let empty = NSMenuItem(title: "No Recent Touches", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            let now = Date()
            for entry in model.history.prefix(5) {
                menu.addItem(makeHistoryItem(entry, now: now))
            }
            let clear = NSMenuItem(title: "Clear History", action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            menu.addItem(clear)
        }

        menu.addItem(.separator())

        // Test Alert submenu
        let testRoot = NSMenuItem(title: "Test Alert", action: nil, keyEquivalent: "")
        let testMenu = NSMenu()
        let testFIDO = NSMenuItem(title: "FIDO2 Touch", action: #selector(previewFIDO), keyEquivalent: "")
        testFIDO.target = self
        let testPGP = NSMenuItem(title: "OpenPGP Touch", action: #selector(previewPGP), keyEquivalent: "")
        testPGP.target = self
        testMenu.addItem(testFIDO)
        testMenu.addItem(testPGP)
        testRoot.submenu = testMenu
        menu.addItem(testRoot)

        // Settings & Quit
        let settings = NSMenuItem(title: "Settings…", action: #selector(openGeneralSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit YKBar", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    private func makeKeyItem(_ key: ConnectedYubiKey) -> NSMenuItem {
        let name = key.displayName(nicknames: model.settings.keyNicknames)
        let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: key.formFactor.symbolName, accessibilityDescription: nil)

        var parts: [String] = []
        if name != key.displayModel { parts.append(key.displayModel) }
        if let serial = key.serialString { parts.append("#\(serial)") }
        if let fw = key.firmwareVersion { parts.append("v\(fw)") }
        if !parts.isEmpty {
            item.subtitle = parts.joined(separator: " · ")
        }

        let sub = NSMenu()
        let modelRow = NSMenuItem(title: key.displayModel, action: nil, keyEquivalent: "")
        modelRow.isEnabled = false
        sub.addItem(modelRow)

        if let serial = key.serialString {
            let copySerial = NSMenuItem(
                title: "Copy Serial (\(serial))",
                action: #selector(copySerial(_:)),
                keyEquivalent: ""
            )
            copySerial.target = self
            copySerial.representedObject = serial
            sub.addItem(copySerial)
        }

        if let fw = key.firmwareVersion {
            let fwRow = NSMenuItem(title: "Firmware \(fw)", action: nil, keyEquivalent: "")
            fwRow.isEnabled = false
            sub.addItem(fwRow)
        }

        let caps = key.enabledCapabilities.displayLabels + (key.hasNFC ? ["NFC"] : [])
        if !caps.isEmpty {
            let capsRow = NSMenuItem(title: caps.joined(separator: ", "), action: nil, keyEquivalent: "")
            capsRow.isEnabled = false
            sub.addItem(capsRow)
        }

        sub.addItem(.separator())

        let rename = NSMenuItem(title: "Rename in Settings…", action: #selector(openKeysSettings), keyEquivalent: "")
        rename.target = self
        sub.addItem(rename)

        item.submenu = sub
        return item
    }

    private func makeHistoryItem(_ entry: TouchHistoryEntry, now: Date) -> NSMenuItem {
        let title = if let agent = entry.agent {
            "\(agent): \(entry.requesterTitle)"
        } else {
            entry.requesterTitle
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false

        let symbol: String = switch entry.outcome {
        case .touched: "checkmark.circle"
        case .cancelled: "xmark.circle"
        case .dismissed: "minus.circle"
        case .timedOut: "clock"
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)

        let age = relativeFormatter.localizedString(for: entry.startedAt, relativeTo: now)
        let dur = String(format: "%.1fs", entry.duration)
        item.subtitle = "\(entry.keyLabel) · \(entry.protocolLabel) · \(dur) · \(age)"
        return item
    }

    // MARK: - Actions

    @objc private func dismissAlert() { model.dismissActiveTouch() }
    @objc private func clearHistory() { model.clearHistory() }
    @objc private func previewFIDO() { model.previewTouch(kind: .fido2) }
    @objc private func previewPGP() { model.previewTouch(kind: .openPGP) }
    @objc private func openGeneralSettings() { openSettings(.general) }
    @objc private func openKeysSettings() { openSettings(.keys) }
    @objc private func quitApp() { NSApp.terminate(nil) }

    @objc private func copySerial(_ sender: NSMenuItem) {
        guard let serial = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(serial, forType: .string)
    }

    // MARK: - Status icon pulse

    private func startPulse() {
        guard pulseTask == nil else { return }
        pulseTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self else { return }
                self.pulsePhase.toggle()
                if self.model.activeTouch?.phase == .waiting {
                    self.statusItem.button?.image = StatusBarIcon.image(for: .waiting(bright: self.pulsePhase))
                    self.statusItem.button?.alphaValue = 1.0
                }
            }
        }
    }

    private func stopPulse() {
        pulseTask?.cancel()
        pulseTask = nil
        pulsePhase = false
    }
}
