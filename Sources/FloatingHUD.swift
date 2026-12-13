import AppKit
import SwiftUI

@MainActor
@Observable
final class HUDViewModel {
    var state: FlowState = .idle
    var triggerSymbol: String = "Right ⌥"
    var isVisible: Bool = false
}

private struct BreathingDotView: View {
    @State private var pulsing = false

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var body: some View {
        ZStack {
            if !reduceMotion {
                Circle()
                    .fill(Color(red: 1.0, green: 0.34, blue: 0.32).opacity(pulsing ? 0.08 : 0.34))
                    .frame(width: pulsing ? 15 : 10, height: pulsing ? 15 : 10)
                    .animation(
                        .easeInOut(duration: 0.95).repeatForever(autoreverses: true),
                        value: pulsing
                    )
            }
            Circle()
                .fill(Color(red: 1.0, green: 0.34, blue: 0.32))
                .frame(width: 7.5, height: 7.5)
        }
        .frame(width: 15, height: 15)
        .onAppear {
            if !reduceMotion {
                pulsing = true
            }
        }
    }
}

private struct FloatingHUDContentView: View {
    var model: HUDViewModel

    var body: some View {
        if model.isVisible, model.state != .idle {
            HStack(spacing: 8) {
                leadingIndicator
                labelText
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8.5)
            .background {
                Capsule(style: .continuous)
                    .fill(.regularMaterial)
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.75)
                    }
            }
            .preferredColorScheme(.dark)
            .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 5)
            .fixedSize()
            .padding(12)
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch model.state {
        case .starting, .recording:
            BreathingDotView()
        case .transcribing:
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.8)
                .frame(width: 14, height: 14)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder
    private var labelText: some View {
        switch model.state {
        case .starting:
            Text("Listening via Claude…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
        case .recording(let handsFree):
            if handsFree {
                Text("Listening · Tap \(model.triggerSymbol) to paste")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
            } else {
                Text("Listening via Claude…")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95))
            }
        case .transcribing:
            Text("Transcribing…")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
        case .error(let message):
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
                .frame(maxWidth: 320, alignment: .leading)
        case .idle:
            EmptyView()
        }
    }

    private var borderColor: Color {
        switch model.state {
        case .starting, .recording:
            Color(red: 1.0, green: 0.36, blue: 0.34).opacity(0.38)
        case .transcribing:
            Color.white.opacity(0.18)
        case .error:
            Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.45)
        case .idle:
            Color.clear
        }
    }
}

@MainActor
final class FloatingHUD {
    private let model = HUDViewModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<FloatingHUDContentView>?
    private var hideGeneration = 0

    func update(state: FlowState, triggerSymbol: String, enabled: Bool) {
        model.triggerSymbol = triggerSymbol

        guard enabled, state != .idle else {
            hide()
            return
        }

        hideGeneration += 1
        model.state = state
        model.isVisible = true

        ensurePanel()
        positionPanel()

        guard let panel else { return }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }

        // Re-center after SwiftUI commits the new intrinsic size on state transition.
        Task { @MainActor [weak self] in
            self?.positionPanel()
        }
    }

    func hide() {
        guard let panel else {
            model.isVisible = false
            return
        }
        hideGeneration += 1
        let gen = hideGeneration

        let duration: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.hideGeneration == gen else { return }
                self.model.isVisible = false
                self.panel?.orderOut(nil)
            }
        })
    }

    private func ensurePanel() {
        if panel != nil { return }

        let hosting = NSHostingView(rootView: FloatingHUDContentView(model: model))
        hosting.sizingOptions = .intrinsicContentSize

        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 54),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.contentView = hosting

        self.panel = p
        self.hostingView = hosting
    }

    private func positionPanel() {
        guard let panel, let hostingView else { return }
        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }

        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.main
            ?? NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) }
            ?? NSScreen.screens.first

        guard let visible = screen?.visibleFrame else { return }
        let x = visible.midX - (size.width / 2)
        let y = visible.minY + 34
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}
