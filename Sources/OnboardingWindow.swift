import AppKit
import SwiftUI

private enum ClaudeStepStatus: Equatable {
    case notRunning
    case needsAccessibility
    case openChat
    case ready

    var badgeText: String {
        switch self {
        case .notRunning: "Not running"
        case .needsAccessibility: "Running"
        case .openChat: "Open a chat in Claude Desktop"
        case .ready: "Claude ready (mic detected)"
        }
    }

    var isReady: Bool { self == .ready }
}

@MainActor
@Observable
private final class OnboardingViewModel {
    var accessibilityGranted = false
    var claudeStatus: ClaudeStepStatus = .notRunning
    var triggerSymbol = "Right ⌥"
    var testText = ""
    var dontShowOnLaunch = true
}

private struct StatusBadge: View {
    enum Tone { case good, warn, neutral }
    let text: String
    let tone: Tone

    private var foreground: Color {
        switch tone {
        case .good: Color(nsColor: .systemGreen)
        case .warn: Color(nsColor: .systemOrange)
        case .neutral: .secondary
        }
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(foreground.opacity(0.12), in: Capsule())
    }
}

private struct StepNumber: View {
    let number: Int
    let done: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(done ? Color(nsColor: .systemGreen) : .secondary)
            .frame(width: 20, height: 20)
            .background(
                (done ? Color(nsColor: .systemGreen).opacity(0.14) : Color.primary.opacity(0.07)),
                in: Circle()
            )
    }
}

private struct OnboardingContentView: View {
    @Bindable var model: OnboardingViewModel
    let onOpenAccessibility: () -> Void
    let onOpenClaude: () -> Void
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            VStack(alignment: .leading, spacing: 4) {
                Text("ClaudeFlow")
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.2)
                Text("Voice dictation anywhere, powered by Claude Desktop.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 6)
            .padding(.bottom, 16)

            Divider()

            // Checklist Steps
            VStack(alignment: .leading, spacing: 18) {
                stepOne
                stepTwo
                stepThree
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)

            Divider()

            // Footer
            HStack {
                Toggle("Don't show on launch", isOn: $model.dontShowOnLaunch)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 460)
    }

    private var stepOne: some View {
        HStack(alignment: .top, spacing: 12) {
            StepNumber(number: 1, done: model.accessibilityGranted)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Grant Accessibility access")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    StatusBadge(
                        text: model.accessibilityGranted ? "Granted" : "Required",
                        tone: model.accessibilityGranted ? .good : .warn
                    )
                }
                Text("Needed to click Claude's mic button and paste into your active app.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.accessibilityGranted {
                    Button("Open Settings", action: onOpenAccessibility)
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
        }
    }

    private var stepTwo: some View {
        HStack(alignment: .top, spacing: 12) {
            StepNumber(number: 2, done: model.claudeStatus.isReady)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Keep Claude Desktop open")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    StatusBadge(
                        text: model.claudeStatus.badgeText,
                        tone: model.claudeStatus.isReady ? .good : (model.claudeStatus == .needsAccessibility ? .neutral : .warn)
                    )
                }
                Text("ClaudeFlow triggers Claude's built-in dictation silently in the background.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.claudeStatus.isReady {
                    Button("Open Claude", action: onOpenClaude)
                        .controlSize(.small)
                        .padding(.top, 2)
                }
            }
        }
    }

    private var stepThree: some View {
        let tested = !model.testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .top, spacing: 12) {
            StepNumber(number: 3, done: tested)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Try it right here")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    if tested {
                        StatusBadge(text: "Working", tone: .good)
                    }
                }
                Text("Click the box below, hold \(model.triggerSymbol), speak, and release.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Click here, hold \(model.triggerSymbol), and speak…", text: $model.testText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .padding(.top, 1)
                Text("Esc cancels · Change trigger key anytime in the menu bar.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary.opacity(0.85))
            }
        }
    }
}

private final class OnboardingWindow: NSWindow {
    /// Ensures standard Edit shortcuts (especially Cmd+V from PasteEngine) work in an accessory app with no mainMenu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector? = switch key {
            case "v": #selector(NSText.paste(_:))
            case "c": #selector(NSText.copy(_:))
            case "x": #selector(NSText.cut(_:))
            case "a": #selector(NSText.selectAll(_:))
            case "z": Selector(("undo:"))
            default: nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class OnboardingController: NSObject, NSWindowDelegate {
    private static let completedKey = "cf.onboardingCompleted"

    static var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: completedKey) }
        set { UserDefaults.standard.set(newValue, forKey: completedKey) }
    }

    private let model = OnboardingViewModel()
    private var windowController: NSWindowController?
    private weak var coordinator: FlowCoordinator?
    private var pollTask: Task<Void, Never>?

    func show(coordinator: FlowCoordinator) {
        self.coordinator = coordinator
        model.dontShowOnLaunch = true
        refreshStatus()

        if let window = windowController?.window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            startPolling()
            return
        }

        let contentView = OnboardingContentView(
            model: model,
            onOpenAccessibility: { [weak self] in self?.openAccessibilitySettings() },
            onOpenClaude: { [weak self] in self?.openClaudeDesktop() },
            onDone: { [weak self] in self?.completeAndClose() }
        )

        let hosting = NSHostingController(rootView: contentView)
        hosting.sizingOptions = [.preferredContentSize]
        let window = OnboardingWindow(contentViewController: hosting)
        window.title = "ClaudeFlow"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable]
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self

        let fitting = hosting.view.fittingSize
        window.setContentSize(NSSize(width: 460, height: fitting.height))
        window.center()

        let controller = NSWindowController(window: window)
        self.windowController = controller

        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        startPolling()
    }

    func close() {
        stopPolling()
        windowController?.close()
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
    }

    private func completeAndClose() {
        Self.hasCompletedOnboarding = model.dontShowOnLaunch
        close()
    }

    private func startPolling() {
        stopPolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled, let self else { break }
                self.refreshStatus()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func refreshStatus() {
        guard let coordinator else { return }
        model.triggerSymbol = coordinator.settings.triggerKey.shortSymbol

        let trusted = AXHelpers.isTrusted()
        model.accessibilityGranted = trusted

        if coordinator.state.isBusy { return }

        guard coordinator.claudeBridge.runningClaudeApp() != nil else {
            model.claudeStatus = .notRunning
            return
        }
        guard trusted else {
            model.claudeStatus = .needsAccessibility
            return
        }

        if let snapshot = try? coordinator.claudeBridge.locateTargets(),
           snapshot.dictationButton != nil {
            model.claudeStatus = .ready
        } else {
            model.claudeStatus = .openChat
        }
    }

    private func openAccessibilitySettings() {
        _ = AXHelpers.isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func openClaudeDesktop() {
        if let running = coordinator?.claudeBridge.runningClaudeApp() {
            running.activate()
            return
        }
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
            ?? URL(fileURLWithPath: "/Applications/Claude.app")
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
}
