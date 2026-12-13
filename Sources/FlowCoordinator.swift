import AppKit
import Foundation
import os

@MainActor
final class FlowCoordinator {
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "dev.claudeflow.app",
        category: "coordinator"
    )

    let settings: FlowSettings
    let claudeBridge: ClaudeBridge
    let pasteEngine: PasteEngine
    let hud: FloatingHUD
    let hotkeyMonitor: HotkeyMonitor

    private(set) var state: FlowState = .idle {
        didSet {
            hud.update(state: state, triggerSymbol: settings.triggerKey.shortSymbol, enabled: settings.showHUD)
            onStateChange?(state)
        }
    }
    private(set) var recentTranscripts: [TranscriptEntry] = []

    var onStateChange: ((FlowState) -> Void)?

    private var activeTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var targetApp: NSRunningApplication?
    private var baselineText: String = ""
    private var sessionSnapshot: ClaudeSnapshot?
    private var stopRequestedDuringStart = false

    init(
        settings: FlowSettings = FlowSettings(),
        claudeBridge: ClaudeBridge = ClaudeBridge(),
        pasteEngine: PasteEngine = PasteEngine(),
        hud: FloatingHUD = FloatingHUD()
    ) {
        self.settings = settings
        self.claudeBridge = claudeBridge
        self.pasteEngine = pasteEngine
        self.hud = hud
        self.hotkeyMonitor = HotkeyMonitor(
            triggerKey: settings.triggerKey,
            doubleTapHandsFree: settings.doubleTapHandsFree
        )
        wireHotkeyCallbacks()
    }

    private func wireHotkeyCallbacks() {
        hotkeyMonitor.onStartRecording = { [weak self] handsFree in
            self?.startDictation(handsFree: handsFree, fromExternalMenu: false)
        }
        hotkeyMonitor.onStopRecording = { [weak self] in
            self?.stopDictationAndPaste()
        }
        hotkeyMonitor.onCancelRecording = { [weak self] in
            self?.cancelDictation()
        }
        hotkeyMonitor.canCancelExternally = { [weak self] in
            self?.state.isBusy == true
        }
    }

    @discardableResult
    func startMonitoring() -> Bool {
        hotkeyMonitor.triggerKey = settings.triggerKey
        hotkeyMonitor.doubleTapHandsFree = settings.doubleTapHandsFree
        return hotkeyMonitor.start()
    }

    func updateHotkeySettings() {
        hotkeyMonitor.triggerKey = settings.triggerKey
        hotkeyMonitor.doubleTapHandsFree = settings.doubleTapHandsFree
        hotkeyMonitor.resetAllState()
    }

    func handleSystemSleep() {
        hotkeyMonitor.resetAllState()
        if state.isBusy {
            cancelDictation()
        }
    }

    func clearHistory() {
        recentTranscripts.removeAll()
    }

    func shutdown() {
        activeTask?.cancel()
        activeTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        hotkeyMonitor.stop()
        hud.hide()
    }

    func startDictation(handsFree: Bool, fromExternalMenu: Bool = false) {
        guard !state.isBusy else { return }

        dismissTask?.cancel()
        dismissTask = nil
        stopRequestedDuringStart = false

        let frontApp = NSWorkspace.shared.frontmostApplication
        let isSelfFront = frontApp?.bundleIdentifier == Bundle.main.bundleIdentifier
        // Allow pasting into ClaudeFlow's own key window (e.g. Onboarding live test box),
        // while ignoring status-bar menu clicks where no window of ours is key.
        if !isSelfFront || NSApp.keyWindow != nil {
            targetApp = frontApp
        }

        if fromExternalMenu && handsFree {
            hotkeyMonitor.setHandsFreeActive(true)
        }

        state = .starting
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.runStartSequence(handsFree: handsFree)
        }
    }

    func stopDictationAndPaste() {
        if case .starting = state {
            stopRequestedDuringStart = true
            return
        }
        guard state.isActiveRecording else { return }

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.runStopAndPasteSequence()
        }
    }

    func cancelDictation() {
        guard state.isBusy else { return }
        stopRequestedDuringStart = false
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            await self?.runCancelSequence()
        }
    }

    private func runStartSequence(handsFree: Bool) async {
        FlowLog.write("runStartSequence(handsFree=\(handsFree), targetApp=\(targetApp?.localizedName ?? "nil"))")
        do {
            let snapshot = try await claudeBridge.locateTargetsWithWarmFallback(
                returnToApp: targetApp,
                allowFocusFallback: settings.autoFocusFallback
            )
            guard let button = snapshot.dictationButton, let kind = snapshot.dictationKind else {
                throw ClaudeBridgeError.dictationButtonNotFound
            }

            sessionSnapshot = snapshot
            baselineText = claudeBridge.readComposerText(from: snapshot)
            FlowLog.write("Found button=\(kind), baselineLen=\(baselineText.count)")

            if kind.isRecordingOrConnecting {
                state = .recording(handsFree: handsFree)
                if stopRequestedDuringStart {
                    stopRequestedDuringStart = false
                    await runStopAndPasteSequence()
                }
                return
            }

            let triggered = await claudeBridge.triggerButton(
                button,
                claudeApp: snapshot.app,
                returnToApp: targetApp,
                allowFocusFallback: settings.autoFocusFallback
            ) { [weak self] in
                guard let self, let refreshed = try? self.claudeBridge.locateTargets() else { return false }
                if refreshed.dictationKind?.isRecordingOrConnecting == true { return true }
                if refreshed.cancelButton != nil { return true }
                return false
            }

            guard !Task.isCancelled else { return }

            if !triggered {
                let recheck = try? claudeBridge.locateTargets()
                guard recheck?.dictationKind?.isRecordingOrConnecting == true || recheck?.cancelButton != nil else {
                    throw ClaudeBridgeError.failedToTriggerDictation
                }
            }

            state = .recording(handsFree: handsFree)

            if stopRequestedDuringStart {
                stopRequestedDuringStart = false
                await runStopAndPasteSequence()
            }
        } catch {
            logger.error("Start dictation failed: \(error.localizedDescription, privacy: .public)")
            FlowLog.write("Start dictation FAILED: \(error.localizedDescription)")
            hotkeyMonitor.resetExternalStop()
            showTransientState(.error(error.localizedDescription), duration: .seconds(2.8))
        }
    }

    private func runStopAndPasteSequence() async {
        FlowLog.write("runStopAndPasteSequence()")
        state = .transcribing

        // Wait briefly if Claude is still connecting so the Stop click is not ignored.
        for _ in 0..<25 {
            if Task.isCancelled { return }
            if let snap = try? claudeBridge.locateTargets(),
               case .connecting = snap.dictationKind {
                try? await Task.sleep(for: .milliseconds(70))
                continue
            }
            break
        }

        if let current = try? claudeBridge.locateTargets(),
           let button = current.dictationButton,
           current.dictationKind?.isRecordingOrConnecting == true {
            _ = await claudeBridge.triggerButton(
                button,
                claudeApp: current.app,
                returnToApp: targetApp,
                allowFocusFallback: settings.autoFocusFallback
            ) { [weak self] in
                guard let self, let after = try? self.claudeBridge.locateTargets() else { return true }
                return after.dictationKind?.isRecordingOrConnecting != true
            }
        }

        let transcript = await waitForTranscript()
        FlowLog.write("waitForTranscript returned len=\(transcript.count)")

        guard !Task.isCancelled else { return }

        guard !transcript.isEmpty else {
            FlowLog.write("Transcript empty, aborting paste")
            hotkeyMonitor.resetExternalStop()
            showTransientState(.error("No speech transcribed"), duration: .seconds(2.0))
            return
        }

        let latestSnapshot = (try? claudeBridge.locateTargets()) ?? sessionSnapshot
        let isTargetClaude = latestSnapshot != nil &&
            targetApp?.processIdentifier == latestSnapshot?.app.processIdentifier

        // If user dictated while already inside Claude Desktop, text is already in Claude's composer.
        if isTargetClaude {
            recordHistory(text: transcript, targetAppName: "Claude")
            hotkeyMonitor.resetExternalStop()
            state = .idle
            return
        }

        let needsClipboardRestore = settings.restoreClipboard || !baselineText.isEmpty
        let savedClipboard = needsClipboardRestore ? pasteEngine.snapshotClipboard() : nil

        if settings.clearClaudeInput, let latestSnapshot {
            await claudeBridge.clearComposer(
                snapshot: latestSnapshot,
                restoreText: baselineText,
                returnToApp: targetApp,
                allowFocusFallback: settings.autoFocusFallback,
                pasteEngine: pasteEngine
            )
        }

        let destination = targetApp
        let outcome = await pasteEngine.paste(
            text: transcript,
            into: destination,
            restoreClipboard: settings.restoreClipboard,
            existingSnapshot: savedClipboard
        )

        recordHistory(text: transcript, targetAppName: destination?.localizedName ?? "App")
        hotkeyMonitor.resetExternalStop()

        switch outcome {
        case .pasted:
            state = .idle
        case .copiedOnly(let reason):
            showTransientState(.error(reason), duration: .seconds(2.4))
        }
    }

    private func runCancelSequence() async {
        let savedClipboard = (settings.restoreClipboard || !baselineText.isEmpty)
            ? pasteEngine.snapshotClipboard()
            : nil

        if let current = try? claudeBridge.locateTargets() {
            if let cancelBtn = current.cancelButton {
                _ = await claudeBridge.triggerButton(
                    cancelBtn,
                    claudeApp: current.app,
                    returnToApp: targetApp,
                    allowFocusFallback: settings.autoFocusFallback,
                    allowShortcutFallback: false,
                    refetchButton: { [weak self] in
                        (try? self?.claudeBridge.locateTargets())?.cancelButton
                    }
                ) { [weak self] in
                    guard let self, let after = try? self.claudeBridge.locateTargets() else { return true }
                    return after.dictationKind?.isRecordingOrConnecting != true && after.cancelButton == nil
                }
            } else if let btn = current.dictationButton, current.dictationKind?.isRecordingOrConnecting == true {
                _ = await claudeBridge.triggerButton(
                    btn,
                    claudeApp: current.app,
                    returnToApp: targetApp,
                    allowFocusFallback: settings.autoFocusFallback,
                    allowShortcutFallback: false
                ) { [weak self] in
                    guard let self, let after = try? self.claudeBridge.locateTargets() else { return true }
                    return after.dictationKind?.isRecordingOrConnecting != true
                }
            }

            if settings.clearClaudeInput {
                try? await Task.sleep(for: .milliseconds(250))
                if let refreshed = try? claudeBridge.locateTargets() {
                    let afterText = claudeBridge.readComposerText(from: refreshed)
                    if afterText != baselineText {
                        await claudeBridge.clearComposer(
                            snapshot: refreshed,
                            restoreText: baselineText,
                            returnToApp: targetApp,
                            allowFocusFallback: settings.autoFocusFallback,
                            pasteEngine: pasteEngine
                        )
                    }
                }
            }
        }

        if let savedClipboard {
            pasteEngine.restoreClipboard(savedClipboard)
        }
        hotkeyMonitor.resetExternalStop()
        state = .idle
    }

    private func waitForTranscript() async -> String {
        var lastDiff = ""
        var stableTicks = 0
        var emptyTicks = 0
        var sawFinishing = false

        for tick in 0..<150 {
            if Task.isCancelled { return "" }
            try? await Task.sleep(for: .milliseconds(80))

            guard claudeBridge.runningClaudeApp() != nil else { return "" }
            guard let current = try? claudeBridge.locateTargets() else { continue }

            let readResult = current.composer.map { AXHelpers.readTextWithSource(from: $0) }
                ?? (text: "", source: "no-composer")
            let diff = claudeBridge.extractNewTranscript(before: baselineText, after: readResult.text)

            let isStillBusy: Bool
            switch current.dictationKind {
            case .finishing:
                sawFinishing = true
                isStillBusy = true
            case .connecting, .activeStop:
                isStillBusy = true
            case .idleStart, .cancel:
                isStillBusy = false
            case nil:
                isStillBusy = true
            }

            if !diff.isEmpty {
                emptyTicks = 0
                if diff == lastDiff {
                    stableTicks += 1
                } else {
                    lastDiff = diff
                    stableTicks = 0
                }
                if !isStillBusy && stableTicks >= 4 {
                    FlowLog.write("waitForTranscript source=\(readResult.source), len=\(diff.count)")
                    return diff
                }
            } else if !isStillBusy && (sawFinishing || tick >= 22) {
                emptyTicks += 1
                if emptyTicks >= 12 {
                    return ""
                }
            }
        }
        return lastDiff
    }

    private func recordHistory(text: String, targetAppName: String) {
        let entry = TranscriptEntry(text: text, timestamp: Date(), targetAppName: targetAppName)
        recentTranscripts.insert(entry, at: 0)
        if recentTranscripts.count > 10 {
            recentTranscripts.removeLast(recentTranscripts.count - 10)
        }
    }

    private func showTransientState(_ transient: FlowState, duration: Duration) {
        state = transient
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled else { return }
            if self.state == transient {
                self.state = .idle
            }
        }
    }
}
