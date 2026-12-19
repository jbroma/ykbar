import AppKit
import SwiftUI
import YKBarCore

/// Subtle click-through screen-edge glow across displays so touch prompts cut through multitasking.
final class EdgeGlowController {
    private var panels: [NSPanel] = []
    private var state = EdgeGlowState()

    func show(settings: YKBarSettings) {
        state.phase = .waiting
        state.isVisible = true

        let screens = TouchHUDController.screens(for: settings.displayScope)
        rebuildPanels(for: screens, hideFromScreenShares: settings.hideFromScreenShares)
        for panel in panels {
            panel.orderFrontRegardless()
        }
    }

    func confirmAndHide(settings: YKBarSettings) {
        guard !panels.isEmpty else { return }
        state.phase = .confirmed
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(360))
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.state.isVisible = false
            }
            try? await Task.sleep(for: .milliseconds(280))
            guard !self.state.isVisible else { return }
            self.hideImmediately()
        }
    }

    func hideImmediately() {
        state.isVisible = false
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func rebuildPanels(for screens: [NSScreen], hideFromScreenShares: Bool) {
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()

        for screen in screens {
            let panel = EdgeGlowPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.sharingType = hideFromScreenShares ? .none : .readOnly
            panel.contentView = NSHostingView(rootView: EdgeGlowView(state: state))
            panels.append(panel)
        }
    }
}

private final class EdgeGlowPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@Observable
private final class EdgeGlowState {
    enum Phase { case waiting, confirmed }
    var phase: Phase = .waiting
    var isVisible: Bool = false
}

private struct EdgeGlowView: View {
    let state: EdgeGlowState
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color: Color = state.phase == .confirmed
            ? Color(red: 0.19, green: 0.82, blue: 0.49)
            : Color(red: 0.96, green: 0.74, blue: 0.22)
        let activeOpacity: Double = reduceMotion ? 0.65 : (breathe ? 0.85 : 0.32)

        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(color.opacity(0.85), lineWidth: 3)
                .blur(radius: 1.5)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(color.opacity(0.45), lineWidth: 14)
                .blur(radius: 14)
        }
        .opacity(state.isVisible ? activeOpacity : 0)
        .animation(.easeInOut(duration: 0.25), value: state.isVisible)
        .animation(.easeInOut(duration: 0.2), value: state.phase)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .ignoresSafeArea()
    }
}
