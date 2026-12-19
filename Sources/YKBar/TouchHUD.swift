import AppKit
import SwiftUI
import YKBarCore

/// Manages floating Liquid Glass HUD panels across the active or all displays.
final class TouchHUDController {
    private var panels: [NSPanel] = []
    private var hudState = HUDViewState()

    func show(touch: ActiveTouch, model: AppModel) {
        hudState.touch = touch
        hudState.keyName = model.displayName(forKeyDeviceKey: touch.deviceKey)
        hudState.keyModel = model.activeKey(for: touch)?.displayModel
        hudState.size = model.settings.hudSize
        hudState.isVisible = true
        hudState.onDismiss = { [weak model] in
            model?.dismissActiveTouch()
        }

        let targetScreens = Self.screens(for: model.settings.displayScope)
        rebuildPanels(for: targetScreens, settings: model.settings)
        for panel in panels {
            panel.orderFrontRegardless()
        }
    }

    func update(touch: ActiveTouch, model: AppModel) {
        hudState.touch = touch
        hudState.keyName = model.displayName(forKeyDeviceKey: touch.deviceKey)
        hudState.keyModel = model.activeKey(for: touch)?.displayModel
        hudState.size = model.settings.hudSize
        if panels.isEmpty {
            show(touch: touch, model: model)
        }
    }

    func hide() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            hudState.isVisible = false
        }
        let closing = panels
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(260))
            guard let self, !self.hudState.isVisible else { return }
            for panel in closing {
                panel.orderOut(nil)
            }
            if self.panels.map(ObjectIdentifier.init) == closing.map(ObjectIdentifier.init) {
                self.panels.removeAll()
            }
        }
    }

    func hideImmediately() {
        hudState.isVisible = false
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func rebuildPanels(for screens: [NSScreen], settings: YKBarSettings) {
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()

        let panelSize = Self.panelSize(for: settings.hudSize)
        for screen in screens {
            let rect = Self.frame(on: screen, position: settings.hudPosition, size: panelSize)
            let panel = HUDPanel(
                contentRect: rect,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isMovable = false
            panel.sharingType = settings.hideFromScreenShares ? .none : .readOnly
            panel.contentView = NSHostingView(rootView: TouchHUDView(state: hudState))
            panels.append(panel)
        }
    }

    static func screens(for scope: DisplayScope) -> [NSScreen] {
        switch scope {
        case .allDisplays:
            return NSScreen.screens
        case .activeDisplay:
            let mouse = NSEvent.mouseLocation
            if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
                return [underMouse]
            }
            return [NSScreen.main].compactMap { $0 }
        }
    }

    private static func panelSize(for size: HUDSize) -> CGSize {
        switch size {
        case .compact: CGSize(width: 320, height: 84)
        case .regular: CGSize(width: 396, height: 120)
        }
    }

    private static func frame(on screen: NSScreen, position: HUDPosition, size: CGSize) -> NSRect {
        let frame = screen.frame
        let menuBarHeight = max(screen.safeAreaInsets.top, frame.maxY - screen.visibleFrame.maxY)
        let topClearance = max(menuBarHeight, 28)

        let origin: CGPoint
        switch position {
        case .underNotch:
            origin = CGPoint(
                x: frame.midX - size.width / 2,
                y: frame.maxY - topClearance - size.height - 6
            )
        case .topRight:
            origin = CGPoint(
                x: frame.maxX - size.width - 18,
                y: frame.maxY - topClearance - size.height - 10
            )
        case .center:
            origin = CGPoint(
                x: frame.midX - size.width / 2,
                y: frame.midY + frame.height * 0.14 - size.height / 2
            )
        }
        return NSRect(origin: origin, size: size)
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@Observable
private final class HUDViewState {
    var touch: ActiveTouch?
    var keyName: String = "YubiKey"
    var keyModel: String?
    var size: HUDSize = .regular
    var isVisible: Bool = false
    var onDismiss: (() -> Void)?
}

private struct TouchHUDView: View {
    let state: HUDViewState
    @State private var dragOffset: CGFloat = 0
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let touch = state.touch {
                card(for: touch)
                    .offset(x: max(0, dragOffset))
                    .opacity(state.isVisible ? max(0.15, 1 - Double(max(0, dragOffset)) / 140) : 0)
                    .scaleEffect(state.isVisible ? 1 : 0.92)
                    .offset(y: state.isVisible ? 0 : -14)
                    .animation(.spring(response: 0.34, dampingFraction: 0.78), value: state.isVisible)
                    .animation(.spring(response: 0.30, dampingFraction: 0.80), value: touch.phase)
                    .gesture(
                        DragGesture(minimumDistance: 8)
                            .onChanged { value in
                                if value.translation.width > 0 {
                                    dragOffset = value.translation.width
                                }
                            }
                            .onEnded { value in
                                if value.translation.width > 56 {
                                    state.onDismiss?()
                                }
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                                    dragOffset = 0
                                }
                            }
                    )
                    .onTapGesture {
                        if touch.phase == .waiting {
                            state.onDismiss?()
                        }
                    }
                    .onHover { isHovered = $0 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(10)
    }

    @ViewBuilder
    private func card(for touch: ActiveTouch) -> some View {
        let isTouched = touch.phase == .touched
        let accent: Color = isTouched ? .green : .orange
        let cornerRadius: CGFloat = state.size == .compact ? 22 : 24

        HStack(spacing: 12) {
            TouchSensorGlyph(isTouched: isTouched, accent: accent, compact: state.size == .compact, reduceMotion: reduceMotion)

            VStack(alignment: .leading, spacing: state.size == .compact ? 2 : 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(isTouched ? "Touched" : "Touch \(state.keyName)")
                        .font(state.size == .compact ? .subheadline.weight(.semibold) : .headline)
                        .foregroundStyle(isTouched ? accent : .primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if isTouched {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                    } else {
                        ElapsedCounter(since: touch.startedAt)
                    }
                }

                requesterLine(for: touch)

                if state.size == .regular {
                    HStack(spacing: 6) {
                        Text(touch.protocolLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)

                        if let detail = touch.requester?.detail {
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if isHovered, !isTouched {
                            Text("Click to dismiss")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .transition(.opacity)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, state.size == .compact ? 14 : 16)
        .padding(.vertical, state.size == .compact ? 10 : 12)
        .frame(maxWidth: .infinity)
        .glassEffect(
            .regular.tint(accent.opacity(isTouched ? 0.14 : 0.06)),
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }

    @ViewBuilder
    private func requesterLine(for touch: ActiveTouch) -> some View {
        let title = touch.requester?.title ?? "\(touch.protocolLabel) request"
        HStack(spacing: 5) {
            if let agent = touch.requester?.agent {
                Text(agent)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }
            Text(title)
                .font(state.size == .compact ? .caption : .subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct TouchSensorGlyph: View {
    let isTouched: Bool
    let accent: Color
    let compact: Bool
    let reduceMotion: Bool

    @State private var spinning = false
    @State private var pulsing = false

    var body: some View {
        let diameter: CGFloat = compact ? 34 : 42

        ZStack {
            if !isTouched && !reduceMotion {
                Circle()
                    .stroke(accent.opacity(pulsing ? 0.0 : 0.45), lineWidth: 2)
                    .scaleEffect(pulsing ? 1.38 : 0.92)
                    .animation(.easeOut(duration: 1.25).repeatForever(autoreverses: false), value: pulsing)
            }

            Circle()
                .fill(accent.opacity(isTouched ? 0.24 : 0.14))

            if isTouched {
                Circle()
                    .strokeBorder(accent, lineWidth: 2.2)
            } else {
                Circle()
                    .strokeBorder(accent.opacity(0.25), lineWidth: 2.2)
                Circle()
                    .trim(from: 0, to: 0.32)
                    .stroke(accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(
                        reduceMotion ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false),
                        value: spinning
                    )
            }

            Image(systemName: isTouched ? "checkmark" : "hand.tap.fill")
                .font(.system(size: compact ? 14 : 17, weight: .semibold))
                .foregroundStyle(accent)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: diameter, height: diameter)
        .onAppear {
            spinning = true
            pulsing = true
        }
    }
}

private struct ElapsedCounter: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(since)))
            Text("\(elapsed)s")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

