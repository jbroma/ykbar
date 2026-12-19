import AppKit
import Foundation
import YKBarCore

final class YKBarAppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private var menuBar: MenuBarController?
    private var settingsWindow: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = Set(CommandLine.arguments)
        model.verbose = args.contains("--verbose") || args.contains("-v")
        let isPreviewLaunch = args.contains("--preview")
            || args.contains("--test-fido")
            || args.contains("--test-pgp")
            || model.verbose

        if !isPreviewLaunch, let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0 != .current }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }

        let settings = SettingsWindowController(model: model)
        self.settingsWindow = settings
        self.menuBar = MenuBarController(model: model) { [weak settings] section in
            settings?.show(section: section)
        }

        model.start()

        if args.contains("--test-pgp") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.model.previewTouch(kind: .openPGP, holdSeconds: 4.0)
            }
        } else if args.contains("--preview") || args.contains("--test-fido") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.model.previewTouch(kind: .fido2, holdSeconds: 4.0)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = YKBarAppDelegate()
app.delegate = delegate
app.run()
