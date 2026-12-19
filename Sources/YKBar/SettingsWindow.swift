import AppKit
import SwiftUI
import YKBarCore

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case alerts
    case keys

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .alerts: "Alerts"
        case .keys: "Keys"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .alerts: "bell.badge.fill"
        case .keys: "key.fill"
        }
    }
}

@Observable
final class SettingsWindowController: NSObject, NSWindowDelegate {
    var selectedSection: SettingsSection = .general
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
    }

    func show(section: SettingsSection = .general) {
        selectedSection = section
        model.refreshLaunchAtLogin()

        if window == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 660, height: 470),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = "YKBar Settings"
            win.toolbar = NSToolbar()
            win.toolbarStyle = .unified
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.contentView = NSHostingView(rootView: SettingsRootView(model: model, controller: self))
            if !win.setFrameUsingName("YKBarSettings") {
                win.center()
            }
            win.setFrameAutosaveName("YKBarSettings")
            window = win
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak window] in
            window?.makeFirstResponder(window?.contentView.flatMap { firstTable(in: $0) })
        }
    }

    func windowWillClose(_ notification: Notification) {
        window?.setFrameAutosaveName("")
        window = nil
    }
}

private func firstTable(in view: NSView) -> NSTableView? {
    view as? NSTableView ?? view.subviews.lazy.compactMap(firstTable).first
}

private struct SettingsRootView: View {
    @Bindable var model: AppModel
    @Bindable var controller: SettingsWindowController

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $controller.selectedSection) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(168)
        } detail: {
            Group {
                switch controller.selectedSection {
                case .general: generalPane
                case .alerts: alertsPane
                case .keys: keysPane
                }
            }
            .navigationTitle(controller.selectedSection.title)
        }
        .frame(minWidth: 640, minHeight: 440)
    }

    private var generalPane: some View {
        Form {
            Section("Startup") {
                Toggle(
                    "Launch YKBar at login",
                    isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
            }

            Section("Detectors") {
                LabeledContent("FIDO2 / U2F") {
                    Text("Always on (IOHIDManager CTAPHID)")
                        .foregroundStyle(.secondary)
                }

                Toggle("Monitor OpenPGP / CCID touches", isOn: $model.settings.monitorOpenPGP)
            }

            Section("Privacy") {
                Toggle("Hide HUD and edge glow from screen shares", isOn: $model.settings.hideFromScreenShares)
            }
        }
        .formStyle(.grouped)
    }

    private var alertsPane: some View {
        Form {
            Section("HUD Overlay") {
                Picker("Position", selection: $model.settings.hudPosition) {
                    ForEach(HUDPosition.allCases) { pos in
                        Text(pos.title).tag(pos)
                    }
                }

                Picker("Size", selection: $model.settings.hudSize) {
                    ForEach(HUDSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }
                .pickerStyle(.segmented)

                Picker("Displays", selection: $model.settings.displayScope) {
                    ForEach(DisplayScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }

                Toggle("Screen-edge glow while waiting", isOn: $model.settings.screenEdgeGlow)
            }

            Section("Sound") {
                HStack {
                    Picker("Alert sound", selection: $model.settings.soundName) {
                        ForEach(YKBarSettings.availableSounds, id: \.self) { name in
                            Text(name.isEmpty ? "None" : name).tag(name)
                        }
                    }
                    .onChange(of: model.settings.soundName) { _, newValue in
                        model.playSoundPreview(newValue)
                    }

                    Button {
                        model.playSoundPreview(model.settings.soundName)
                    } label: {
                        Image(systemName: "speaker.wave.2")
                    }
                    .disabled(model.settings.soundName.isEmpty)
                    .help("Play selected sound")
                }

                Picker("Repeat reminder while waiting", selection: $model.settings.repeatSoundSeconds) {
                    Text("Off").tag(0)
                    Text("Every 3 seconds").tag(3)
                    Text("Every 5 seconds").tag(5)
                    Text("Every 8 seconds").tag(8)
                    Text("Every 10 seconds").tag(10)
                }
                .disabled(model.settings.soundName.isEmpty)
            }

            Section("Preview") {
                HStack(spacing: 10) {
                    Button("Preview FIDO2 Touch") {
                        model.previewTouch(kind: .fido2)
                    }
                    Button("Preview OpenPGP Touch") {
                        model.previewTouch(kind: .openPGP)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var keysPane: some View {
        Form {
            Section("Connected Keys") {
                if model.connectedKeys.isEmpty {
                    Text("No YubiKeys currently connected.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.connectedKeys) { key in
                        KeyNicknameRow(
                            key: key,
                            nickname: Binding(
                                get: { key.resolvedNickname(in: model.settings.keyNicknames) ?? "" },
                                set: { model.setNickname($0, for: key.nicknameKey) }
                            )
                        )
                    }
                }
            }

            let connectedKeys = model.connectedKeys
            let matchedKeys = Set(connectedKeys.flatMap { key -> [String] in
                var ids = [key.nicknameKey]
                if let serial = key.serialString, serial.count >= 4 {
                    ids.append(String(serial.suffix(4)))
                }
                return ids
            })
            let savedOffline = model.settings.keyNicknames.keys
                .filter { !matchedKeys.contains($0) }
                .sorted()

            if !savedOffline.isEmpty {
                Section("Saved Offline Keys") {
                    ForEach(savedOffline, id: \.self) { serial in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.settings.keyNicknames[serial] ?? serial)
                                    .fontWeight(.medium)
                                Text("Serial #\(serial)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Button(role: .destructive) {
                                model.setNickname("", for: serial)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct KeyNicknameRow: View {
    let key: ConnectedYubiKey
    @Binding var nickname: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(key.displayModel, systemImage: key.formFactor.symbolName)
                    .fontWeight(.medium)
                Spacer()
                if let serial = key.serialString {
                    Text("#\(serial)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let fw = key.firmwareVersion {
                    Text("v\(fw)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            TextField("Custom nickname (e.g. work-nano)", text: $nickname)
                .textFieldStyle(.roundedBorder)
        }
        .padding(.vertical, 3)
    }
}
