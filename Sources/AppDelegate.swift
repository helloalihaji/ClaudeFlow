import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coordinator = FlowCoordinator()
    private let onboarding = OnboardingController()
    private var statusItem: NSStatusItem?
    private var permissionRetryTimer: Timer?
    private var activityToken: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ProcessInfo.processInfo.disableAutomaticTermination("Global dictation trigger listener")
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Low-latency modifier key listener for ClaudeFlow"
        )

        let trusted = AXHelpers.isTrusted(prompt: false)
        FlowLog.write("ClaudeFlow launched (AXTrusted=\(trusted))")
        setupStatusItem()

        coordinator.onStateChange = { [weak self] state in
            self?.updateStatusIcon(for: state)
        }

        ensureMonitoringOrWaitForTrust()
        observeWorkspaceNotifications()

        if trusted {
            coordinator.claudeBridge.warmWindowCache(force: true)
        }

        if !OnboardingController.hasCompletedOnboarding || !trusted {
            onboarding.show(coordinator: coordinator)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        onboarding.close()
        coordinator.shutdown()
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    private func observeWorkspaceNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handleSpaceChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleAppActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSystemSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleSystemSleep),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
    }

    @objc private func handleSpaceChange() {
        coordinator.claudeBridge.warmWindowCache(force: false)
    }

    @objc private func handleAppActivated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        let isClaude = app?.bundleIdentifier == "com.anthropic.claudefordesktop"
        if AXHelpers.isTrusted() {
            if !coordinator.hotkeyMonitor.isRunning {
                _ = coordinator.startMonitoring()
                updateStatusIcon(for: coordinator.state)
            }
            coordinator.claudeBridge.warmWindowCache(force: isClaude)
        } else if coordinator.hotkeyMonitor.isRunning {
            coordinator.hotkeyMonitor.stop()
            ensureMonitoringOrWaitForTrust()
        }
    }

    @objc private func handleSystemSleep() {
        coordinator.handleSystemSleep()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        updateStatusIcon(for: .idle)

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    /// Starts global key monitoring only after Accessibility trust is granted,
    /// avoiding macOS's separate Input Monitoring permission prompt.
    private func ensureMonitoringOrWaitForTrust() {
        if AXHelpers.isTrusted() {
            permissionRetryTimer?.invalidate()
            permissionRetryTimer = nil
            _ = coordinator.startMonitoring()
            updateStatusIcon(for: coordinator.state)
            return
        }

        updateStatusIcon(for: .idle)
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if AXHelpers.isTrusted() {
                    FlowLog.write("Accessibility permission granted!")
                    self.permissionRetryTimer?.invalidate()
                    self.permissionRetryTimer = nil
                    _ = self.coordinator.startMonitoring()
                    self.coordinator.claudeBridge.warmWindowCache(force: true)
                    self.updateStatusIcon(for: .idle)
                }
            }
        }
    }

    private func updateStatusIcon(for state: FlowState) {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        switch state {
        case .idle:
            let ready = coordinator.hotkeyMonitor.isRunning && AXHelpers.isTrusted()
            symbolName = ready ? "waveform" : "waveform.slash"
        case .starting, .transcribing:
            symbolName = "ellipsis.circle"
        case .recording:
            symbolName = "mic.fill"
        case .error:
            symbolName = "exclamationmark.triangle"
        }

        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ClaudeFlow")?
            .withSymbolConfiguration(config)
        image?.isTemplate = !state.isActiveRecording
        button.image = image
        button.contentTintColor = state.isActiveRecording ? .systemRed : nil
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let settings = coordinator.settings
        let axTrusted = AXHelpers.isTrusted()
        let secureInput = AXHelpers.isSecureEventInputEnabled()
        let claudeRunning = coordinator.claudeBridge.runningClaudeApp() != nil

        if axTrusted && !coordinator.hotkeyMonitor.isRunning {
            ensureMonitoringOrWaitForTrust()
        }

        // Status Header
        let (statusText, dotColor): (String, NSColor)
        if !axTrusted {
            (statusText, dotColor) = ("Needs Accessibility Permission", .systemOrange)
        } else if secureInput {
            (statusText, dotColor) = ("Paused · Secure Input active", .systemOrange)
        } else if !claudeRunning {
            (statusText, dotColor) = ("Waiting for Claude Desktop…", .secondaryLabelColor)
        } else {
            (statusText, dotColor) = ("Ready · Hold \(settings.triggerKey.shortSymbol) to dictate", .systemGreen)
        }

        let header = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.image = statusBadgeImage(color: dotColor)
        menu.addItem(header)

        if !axTrusted {
            let axItem = NSMenuItem(title: "Open Accessibility Settings…", action: #selector(openAccessibilitySettings), keyEquivalent: "")
            axItem.target = self
            menu.addItem(axItem)
        }

        menu.addItem(.separator())

        // Trigger Key Submenu
        let triggerItem = NSMenuItem(title: "Trigger Key: \(settings.triggerKey.title)", action: nil, keyEquivalent: "")
        let triggerMenu = NSMenu()
        for key in TriggerKey.allCases {
            let item = NSMenuItem(title: key.title, action: #selector(selectTriggerKey(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = (key == settings.triggerKey) ? .on : .off
            triggerMenu.addItem(item)
        }
        triggerItem.submenu = triggerMenu
        menu.addItem(triggerItem)

        menu.addItem(.separator())

        // Everyday Preferences
        menu.addItem(makeToggle("Double-Tap for Hands-Free", isOn: settings.doubleTapHandsFree, action: #selector(toggleDoubleTap)))
        menu.addItem(makeToggle("Clear Claude Input After Paste", isOn: settings.clearClaudeInput, action: #selector(toggleClearClaude)))
        menu.addItem(makeToggle("Restore Previous Clipboard", isOn: settings.restoreClipboard, action: #selector(toggleRestoreClipboard)))
        menu.addItem(makeToggle("Show Floating Indicator", isOn: settings.showHUD, action: #selector(toggleShowHUD)))

        menu.addItem(.separator())

        // Recent Transcripts Submenu
        let historyItem = NSMenuItem(title: "Recent Transcripts", action: nil, keyEquivalent: "")
        let historyMenu = NSMenu()
        if coordinator.recentTranscripts.isEmpty {
            let empty = NSMenuItem(title: "No transcripts yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            historyMenu.addItem(empty)
        } else {
            let hint = NSMenuItem(title: "Click an item to copy", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            historyMenu.addItem(hint)
            historyMenu.addItem(.separator())

            for entry in coordinator.recentTranscripts {
                let item = NSMenuItem(
                    title: "\(entry.shortPreview)  (\(entry.targetAppName))",
                    action: #selector(copyHistoryEntry(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = entry.text
                historyMenu.addItem(item)
            }
            historyMenu.addItem(.separator())
            let clearItem = NSMenuItem(title: "Clear History", action: #selector(clearHistory), keyEquivalent: "")
            clearItem.target = self
            historyMenu.addItem(clearItem)
        }
        historyItem.submenu = historyMenu
        menu.addItem(historyItem)

        // Setup Guide & Advanced Submenu
        let guideItem = NSMenuItem(title: "Setup Guide…", action: #selector(showSetupGuide), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)

        let advancedItem = NSMenuItem(title: "Advanced", action: nil, keyEquivalent: "")
        let advancedMenu = NSMenu()

        let toggleTitle = coordinator.state.isActiveRecording ? "Stop Dictation & Paste" : "Start Dictation Now"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleManualDictation), keyEquivalent: "")
        toggleItem.target = self
        advancedMenu.addItem(toggleItem)

        advancedMenu.addItem(makeToggle("Auto-Focus Fallback", isOn: settings.autoFocusFallback, action: #selector(toggleAutoFocus)))
        advancedMenu.addItem(.separator())

        let inspectItem = NSMenuItem(title: "Inspect Claude UI…", action: #selector(inspectClaudeUI), keyEquivalent: "")
        inspectItem.target = self
        advancedMenu.addItem(inspectItem)

        let logItem = NSMenuItem(title: "Open Debug Log", action: #selector(openDebugLog), keyEquivalent: "")
        logItem.target = self
        advancedMenu.addItem(logItem)

        advancedItem.submenu = advancedMenu
        menu.addItem(advancedItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ClaudeFlow", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func makeToggle(_ title: String, isOn: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = isOn ? .on : .off
        return item
    }

    private func statusBadgeImage(color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
            .applying(.init(hierarchicalColor: color))
        return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    // MARK: - Actions

    @objc private func selectTriggerKey(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let key = TriggerKey(rawValue: raw) else { return }
        coordinator.settings.triggerKey = key
        coordinator.updateHotkeySettings()
    }

    @objc private func toggleDoubleTap() {
        coordinator.settings.doubleTapHandsFree.toggle()
        coordinator.updateHotkeySettings()
    }

    @objc private func toggleClearClaude() {
        coordinator.settings.clearClaudeInput.toggle()
    }

    @objc private func toggleRestoreClipboard() {
        coordinator.settings.restoreClipboard.toggle()
    }

    @objc private func toggleShowHUD() {
        coordinator.settings.showHUD.toggle()
        if !coordinator.settings.showHUD {
            coordinator.hud.hide()
        }
    }

    @objc private func toggleAutoFocus() {
        coordinator.settings.autoFocusFallback.toggle()
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        coordinator.pasteEngine.copyToClipboard(text)
    }

    @objc private func clearHistory() {
        coordinator.clearHistory()
    }

    @objc private func showSetupGuide() {
        onboarding.show(coordinator: coordinator)
    }

    @objc private func toggleManualDictation() {
        if coordinator.state.isActiveRecording {
            coordinator.stopDictationAndPaste()
        } else {
            coordinator.startDictation(handsFree: true, fromExternalMenu: true)
        }
    }

    @objc private func openDebugLog() {
        if !FileManager.default.fileExists(atPath: FlowLog.logURL.path) {
            FlowLog.write("Log file opened")
        }
        NSWorkspace.shared.open(FlowLog.logURL)
    }

    @objc private func inspectClaudeUI() {
        let report = coordinator.claudeBridge.inspectDiagnosticReport()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "ClaudeFlow UI Diagnostics"
        alert.informativeText = report
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy Report")
        if alert.runModal() == .alertSecondButtonReturn {
            coordinator.pasteEngine.copyToClipboard(report)
        }
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
