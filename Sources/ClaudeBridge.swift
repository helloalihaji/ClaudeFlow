import AppKit
import ApplicationServices
import Foundation

enum DictationButtonKind: Equatable, Sendable {
    case idleStart(label: String)
    case connecting(label: String)
    case activeStop(label: String)
    case finishing(label: String)
    case cancel(label: String)

    var isRecordingOrConnecting: Bool {
        switch self {
        case .connecting, .activeStop: true
        default: false
        }
    }
}

struct ClaudeSnapshot {
    let app: NSRunningApplication
    let window: AXUIElement
    let dictationButton: AXUIElement?
    let dictationKind: DictationButtonKind?
    let cancelButton: AXUIElement?
    let composer: AXUIElement?
}

enum ClaudeBridgeError: LocalizedError {
    case accessibilityDenied
    case claudeNotRunning
    case claudeNoWindow
    case dictationButtonNotFound
    case failedToTriggerDictation

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            "Accessibility permission required"
        case .claudeNotRunning:
            "Claude Desktop is not running"
        case .claudeNoWindow:
            "Open a Claude Desktop window first"
        case .dictationButtonNotFound:
            "Mic button not found in Claude (open a chat input)"
        case .failedToTriggerDictation:
            "Could not toggle Claude dictation"
        }
    }
}

@MainActor
final class ClaudeBridge {
    private static let claudeBundleID = "com.anthropic.claudefordesktop"

    /// Cached AXUIElement for Claude's window so dictation continues working silently across macOS Spaces & full-screen apps
    /// where kAXWindowsAttribute returns [] for off-Space windows.
    private var cachedWindow: AXUIElement?
    private var cachedPID: pid_t = 0
    private var lastCacheWarmTime: TimeInterval = 0

    let startKeywords = [
        "dictate",
        "voice input",
        "press and hold to record",
        "start dictation",
        "start voice",
        "spracheingabe",
        "entrada de voz",
        "saisie vocale",
        "input vocale",
        "音声入力",
        "음성 입력",
    ]

    let stopKeywords = [
        "stop dictation",
        "finish dictation",
        "finish dictating",
        "stop recording",
        "stop listening",
    ]

    let connectingKeywords = [
        "connecting",
        "starting dictation",
    ]

    let finishingKeywords = [
        "finishing dictation",
        "transcribing",
    ]

    let cancelKeywords = [
        "cancel dictation",
    ]

    func runningClaudeApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.claudeBundleID).first
            ?? NSWorkspace.shared.runningApplications.first {
                ($0.localizedName ?? "").lowercased() == "claude"
            }
    }

    func warmWindowCache(force: Bool = false) {
        guard AXHelpers.isTrusted(), let claudeApp = runningClaudeApp() else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if !force,
           cachedWindow != nil,
           cachedPID == claudeApp.processIdentifier,
           (now - lastCacheWarmTime) < 15.0 {
            return
        }

        if cachedPID != claudeApp.processIdentifier {
            cachedWindow = nil
            cachedPID = claudeApp.processIdentifier
        }
        AXHelpers.enableElectronAccessibility(pid: claudeApp.processIdentifier)
        let appElement = AXUIElementCreateApplication(claudeApp.processIdentifier)
        let visibleWindows = AXHelpers.windows(appElement)
        guard !visibleWindows.isEmpty else { return }

        lastCacheWarmTime = now
        for window in visibleWindows {
            let scan = scanWindow(window)
            if scan.dictationButton != nil {
                if cachedWindow == nil || !CFEqual(cachedWindow!, window) {
                    cachedWindow = window
                    cachedPID = claudeApp.processIdentifier
                    FlowLog.write("warmWindowCache: cached Claude window (pid=\(claudeApp.processIdentifier))")
                }
                return
            }
        }

        if cachedWindow == nil, let first = visibleWindows.first {
            cachedWindow = first
            cachedPID = claudeApp.processIdentifier
            FlowLog.write("warmWindowCache: cached fallback Claude window (pid=\(claudeApp.processIdentifier))")
        }
    }

    func locateTargetsWithWarmFallback(
        returnToApp: NSRunningApplication?,
        allowFocusFallback: Bool
    ) async throws -> ClaudeSnapshot {
        do {
            return try locateTargets()
        } catch ClaudeBridgeError.claudeNoWindow where allowFocusFallback {
            guard let claudeApp = runningClaudeApp() else {
                throw ClaudeBridgeError.claudeNotRunning
            }
            FlowLog.write("locateTargets: no on-Space or cached window; briefly activating Claude once to cache cross-Space AX window")
            claudeApp.activate()
            defer {
                restoreFrontmost(returnToApp, excluding: claudeApp)
            }
            _ = await waitUntilFrontmost(pid: claudeApp.processIdentifier, attempts: 12)
            try? await Task.sleep(for: .milliseconds(120))
            warmWindowCache(force: true)
            let snapshot = try locateTargets()
            return snapshot
        }
    }

    func locateTargets() throws -> ClaudeSnapshot {
        guard AXHelpers.isTrusted() else {
            throw ClaudeBridgeError.accessibilityDenied
        }
        guard let claudeApp = runningClaudeApp() else {
            cachedWindow = nil
            cachedPID = 0
            throw ClaudeBridgeError.claudeNotRunning
        }

        if cachedPID != claudeApp.processIdentifier {
            cachedWindow = nil
            cachedPID = claudeApp.processIdentifier
        }

        AXHelpers.enableElectronAccessibility(pid: claudeApp.processIdentifier)
        let appElement = AXUIElementCreateApplication(claudeApp.processIdentifier)
        var windows = AXHelpers.windows(appElement)
        let onSpaceCount = windows.count

        if let cached = cachedWindow, !windows.contains(where: { CFEqual($0, cached) }) {
            windows.append(cached)
        }

        guard !windows.isEmpty else {
            throw ClaudeBridgeError.claudeNoWindow
        }

        var bestSnapshot: ClaudeSnapshot?
        for (idx, window) in windows.enumerated() {
            let scan = scanWindow(window)
            if scan.dictationButton != nil {
                cachedWindow = window
                cachedPID = claudeApp.processIdentifier
                if idx >= onSpaceCount {
                    FlowLog.write("locateTargets: matched dictation button via cross-Space cachedWindow!")
                }
                return ClaudeSnapshot(
                    app: claudeApp,
                    window: window,
                    dictationButton: scan.dictationButton,
                    dictationKind: scan.dictationKind,
                    cancelButton: scan.cancelButton,
                    composer: pickBestComposer(scan.composers, near: scan.dictationButton)
                )
            }
            if bestSnapshot == nil, let firstComposer = scan.composers.first {
                bestSnapshot = ClaudeSnapshot(
                    app: claudeApp,
                    window: window,
                    dictationButton: nil,
                    dictationKind: nil,
                    cancelButton: scan.cancelButton,
                    composer: firstComposer
                )
            }
        }

        if let bestSnapshot {
            return bestSnapshot
        }
        if onSpaceCount == 0 {
            cachedWindow = nil
            throw ClaudeBridgeError.claudeNoWindow
        }
        throw ClaudeBridgeError.dictationButtonNotFound
    }

    func readComposerText(from snapshot: ClaudeSnapshot) -> String {
        guard let composer = snapshot.composer else { return "" }
        return AXHelpers.readText(from: composer)
    }

    func triggerButton(
        _ button: AXUIElement,
        claudeApp: NSRunningApplication,
        returnToApp: NSRunningApplication?,
        allowFocusFallback: Bool,
        allowShortcutFallback: Bool = true,
        refetchButton: (() -> AXUIElement?)? = nil,
        expectedChange: @escaping () -> Bool
    ) async -> Bool {
        // 1. Try silent background AXPress first (zero window flicker!)
        let err = AXHelpers.press(button)
        FlowLog.write("triggerButton: bg AXPress err=\(err.rawValue)")
        if err == .success {
            if await waitForChange(expectedChange, attempts: 12) {
                FlowLog.write("triggerButton: bg AXPress succeeded!")
                return true
            }
        }

        guard allowFocusFallback else {
            FlowLog.write("triggerButton: bg AXPress did not change state & fallback disabled")
            return false
        }

        // 2. Fallback: briefly focus Claude, re-check state first to avoid double-toggle, then press/click/Cmd+D
        let savedMouse = CGEvent(source: nil)?.location
        claudeApp.activate()
        defer {
            restoreFrontmost(returnToApp, excluding: claudeApp)
        }
        _ = await waitUntilFrontmost(pid: claudeApp.processIdentifier, attempts: 8)

        if expectedChange() {
            FlowLog.write("triggerButton: state changed after activate; skipping duplicate press")
            return true
        }

        let resolveButton = { refetchButton?() ?? (try? self.locateTargets())?.dictationButton ?? button }
        let freshButton = resolveButton()
        let retryErr = AXHelpers.press(freshButton)
        FlowLog.write("triggerButton: focused AXPress err=\(retryErr.rawValue)")
        var changed = await waitForChange(expectedChange, attempts: 7)

        if !changed,
           let rect = AXHelpers.frame(resolveButton()), rect.width > 0, rect.height > 0 {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            FlowLog.write("triggerButton: trying syntheticClick at \(Int(center.x)),\(Int(center.y))")
            AXHelpers.syntheticClick(at: center)
            if let savedMouse {
                try? await Task.sleep(for: .milliseconds(35))
                CGWarpMouseCursorPosition(savedMouse)
            }
            changed = await waitForChange(expectedChange, attempts: 8)
        }

        if !changed && allowShortcutFallback
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == claudeApp.processIdentifier {
            FlowLog.write("triggerButton: trying Claude Cmd+D shortcut fallback")
            sendCommandD()
            changed = await waitForChange(expectedChange, attempts: 9)
        }

        FlowLog.write("triggerButton: final changed=\(changed)")
        return changed
    }

    private func waitUntilFrontmost(pid: pid_t, attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func restoreFrontmost(_ app: NSRunningApplication?, excluding claudeApp: NSRunningApplication) {
        if let app, app.processIdentifier != claudeApp.processIdentifier {
            app.activate()
        }
    }

    private func waitForChange(_ check: @escaping () -> Bool, attempts: Int) async -> Bool {
        for _ in 0..<attempts {
            try? await Task.sleep(for: .milliseconds(40))
            if check() { return true }
        }
        return false
    }

    private func sendCommandD() {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 2, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 2, keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    func clearComposer(
        snapshot: ClaudeSnapshot,
        restoreText: String,
        returnToApp: NSRunningApplication?,
        allowFocusFallback: Bool,
        pasteEngine: PasteEngine
    ) async {
        guard let composer = snapshot.composer else { return }

        // 1. Try silent AXValue replacement first
        let setErr = AXHelpers.setValue(composer, text: restoreText)
        try? await Task.sleep(for: .milliseconds(45))
        let current = AXHelpers.readText(from: composer)
        if setErr == .success && current == restoreText {
            FlowLog.write("clearComposer: cleared silently via AXValue")
            return
        }

        guard allowFocusFallback else {
            FlowLog.write("clearComposer: silent AXValue clear did not take effect & focus fallback disabled")
            return
        }

        // 2. ProseMirror / TipTap fallback: focus Claude and verify before sending keys
        snapshot.app.activate()
        defer {
            restoreFrontmost(returnToApp, excluding: snapshot.app)
        }
        let isClaudeFront = await waitUntilFrontmost(pid: snapshot.app.processIdentifier, attempts: 8)
        guard isClaudeFront else {
            FlowLog.write("clearComposer: ABORTED (Claude did not become frontmost; refusing to send Cmd+A/Delete)")
            return
        }

        let freshComposer = (try? locateTargets())?.composer ?? composer
        _ = AXHelpers.focus(freshComposer)
        if AXHelpers.boolAttribute(freshComposer, kAXFocusedAttribute) != true,
           let rect = AXHelpers.frame(freshComposer), rect.width > 4, rect.height > 4 {
            let savedMouse = CGEvent(source: nil)?.location
            AXHelpers.syntheticClick(at: CGPoint(x: rect.midX, y: rect.midY))
            if let savedMouse {
                try? await Task.sleep(for: .milliseconds(35))
                CGWarpMouseCursorPosition(savedMouse)
            }
        }

        try? await Task.sleep(for: .milliseconds(45))

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.app.processIdentifier else {
            FlowLog.write("clearComposer: ABORTED (lost Claude focus before Cmd+A)")
            return
        }

        pasteEngine.sendCommandA()
        try? await Task.sleep(for: .milliseconds(30))
        pasteEngine.sendDelete()

        if !restoreText.isEmpty {
            try? await Task.sleep(for: .milliseconds(35))
            pasteEngine.writeTransientString(restoreText)
            pasteEngine.sendCommandV()
        }

        try? await Task.sleep(for: .milliseconds(55))
        FlowLog.write("clearComposer: cleared via verified focus + keyboard")
    }

    /// Computes ONLY the newly transcribed portion, preserving any existing draft text.
    func extractNewTranscript(before: String, after: String) -> String {
        let cleanBefore = AXHelpers.normalizeWhitespace(before)
        let cleanAfter = AXHelpers.normalizeWhitespace(after)
        guard !cleanAfter.isEmpty, cleanAfter != cleanBefore else { return "" }
        if cleanBefore.isEmpty { return cleanAfter }

        if cleanAfter.hasPrefix(cleanBefore) {
            return AXHelpers.normalizeWhitespace(String(cleanAfter.dropFirst(cleanBefore.count)))
        }
        if cleanAfter.hasSuffix(cleanBefore) {
            return AXHelpers.normalizeWhitespace(String(cleanAfter.dropLast(cleanBefore.count)))
        }

        // General prefix/suffix diff
        let bChars = Array(cleanBefore)
        let aChars = Array(cleanAfter)
        var prefix = 0
        while prefix < bChars.count && prefix < aChars.count && bChars[prefix] == aChars[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (bChars.count - prefix) && suffix < (aChars.count - prefix)
            && bChars[bChars.count - 1 - suffix] == aChars[aChars.count - 1 - suffix] {
            suffix += 1
        }
        let endIdx = aChars.count - suffix
        guard endIdx > prefix else { return "" }
        return AXHelpers.normalizeWhitespace(String(aChars[prefix..<endIdx]))
    }

    func inspectDiagnosticReport() -> String {
        guard AXHelpers.isTrusted() else {
            return "Accessibility permission is NOT granted yet.\nGrant access in System Settings → Privacy & Security → Accessibility."
        }
        guard let claudeApp = runningClaudeApp() else {
            return "Claude Desktop is not running."
        }
        AXHelpers.enableElectronAccessibility(pid: claudeApp.processIdentifier)
        let appEl = AXUIElementCreateApplication(claudeApp.processIdentifier)
        var wins = AXHelpers.windows(appEl)
        let onSpaceCount = wins.count
        let hasCached = (cachedWindow != nil && cachedPID == claudeApp.processIdentifier)
        if let cached = cachedWindow, cachedPID == claudeApp.processIdentifier,
           !wins.contains(where: { CFEqual($0, cached) }) {
            wins.append(cached)
        }
        var lines: [String] = [
            "Claude PID: \(claudeApp.processIdentifier)",
            "On-space windows: \(onSpaceCount) | Cross-space cache: \(hasCached ? "ready" : "empty")",
            "Secure Event Input: \(AXHelpers.isSecureEventInputEnabled() ? "ACTIVE (blocks hotkeys/paste)" : "inactive")",
        ]
        for (i, w) in wins.enumerated() {
            let title = AXHelpers.stringAttribute(w, kAXTitleAttribute) ?? "(untitled)"
            let scan = scanWindow(w, collectDiagnostics: true)
            lines.append("Window \(i + 1): \"\(title)\" (nodes visited: \(scan.visitedCount))")
            if let btn = scan.dictationButton, let kind = scan.dictationKind {
                let frameStr = AXHelpers.frame(btn).map { "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))x\(Int($0.height))" } ?? "no-frame"
                lines.append("  ✓ Dictation Button: \(kind) [\(frameStr)]")
            } else {
                lines.append("  ✗ Dictation Button: NOT FOUND")
            }
            lines.append("  Composers found: \(scan.composers.count)")
            if let best = pickBestComposer(scan.composers, near: scan.dictationButton) {
                let preview = AXHelpers.readText(from: best).prefix(120)
                lines.append("  ✓ Best Composer text: \"\(preview)\"")
                lines.append(AXHelpers.debugReadMethods(from: best))
            }
            if !scan.interestingButtons.isEmpty {
                lines.append("  Mic/Voice buttons: \(scan.interestingButtons.prefix(8).joined(separator: ", "))")
            }
            if !scan.allButtonsNearComposer.isEmpty {
                lines.append("  Near composer: \(scan.allButtonsNearComposer.prefix(12).joined(separator: " | "))")
            }
        }
        return lines.joined(separator: "\n")
    }
}
