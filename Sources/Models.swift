import AppKit
import CoreGraphics
import Foundation
import IOKit.hidsystem

enum TriggerKey: String, CaseIterable, Sendable {
    case rightOption
    case leftOption
    case rightCommand
    case rightControl
    case fnGlobe

    var title: String {
        switch self {
        case .rightOption: "Right Option (⌥)"
        case .leftOption: "Left Option (⌥)"
        case .rightCommand: "Right Command (⌘)"
        case .rightControl: "Right Control (⌃)"
        case .fnGlobe: "Fn / Globe (🌐)"
        }
    }

    var shortSymbol: String {
        switch self {
        case .rightOption: "Right ⌥"
        case .leftOption: "Left ⌥"
        case .rightCommand: "Right ⌘"
        case .rightControl: "Right ⌃"
        case .fnGlobe: "Fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: 61
        case .leftOption: 58
        case .rightCommand: 54
        case .rightControl: 62
        case .fnGlobe: 63
        }
    }

    var nsModifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption, .leftOption: .option
        case .rightCommand: .command
        case .rightControl: .control
        case .fnGlobe: .function
        }
    }

    var deviceMask: NSEvent.ModifierFlags.RawValue {
        switch self {
        case .rightOption: NSEvent.ModifierFlags.RawValue(NX_DEVICERALTKEYMASK)
        case .leftOption: NSEvent.ModifierFlags.RawValue(NX_DEVICELALTKEYMASK)
        case .rightCommand: NSEvent.ModifierFlags.RawValue(NX_DEVICERCMDKEYMASK)
        case .rightControl: NSEvent.ModifierFlags.RawValue(NX_DEVICERCTLKEYMASK)
        case .fnGlobe: NSEvent.ModifierFlags.function.rawValue
        }
    }

    var oppositeSideMask: NSEvent.ModifierFlags.RawValue {
        switch self {
        case .rightOption: NSEvent.ModifierFlags.RawValue(NX_DEVICELALTKEYMASK)
        case .leftOption: NSEvent.ModifierFlags.RawValue(NX_DEVICERALTKEYMASK)
        case .rightCommand: NSEvent.ModifierFlags.RawValue(NX_DEVICELCMDKEYMASK)
        case .rightControl: NSEvent.ModifierFlags.RawValue(NX_DEVICELCTLKEYMASK)
        case .fnGlobe: 0
        }
    }

    var disallowedModifiers: NSEvent.ModifierFlags {
        let all: NSEvent.ModifierFlags = [.shift, .option, .command, .control]
        return all.subtracting(nsModifierFlag)
    }

    func isPressed(flags: NSEvent.ModifierFlags) -> Bool {
        let raw = flags.rawValue
        if self == .fnGlobe {
            return flags.contains(.function)
        }
        return (raw & deviceMask) != 0 || (flags.contains(nsModifierFlag) && (raw & oppositeSideMask) == 0)
    }
}

enum FlowState: Equatable, Sendable {
    case idle
    case starting
    case recording(handsFree: Bool)
    case transcribing
    case error(String)

    var isActiveRecording: Bool {
        if case .recording = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .starting, .recording, .transcribing: true
        case .idle, .error: false
        }
    }
}

struct TranscriptEntry: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let timestamp: Date
    let targetAppName: String

    var shortPreview: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if trimmed.count <= 48 { return trimmed }
        return String(trimmed.prefix(45)) + "…"
    }
}

@MainActor
final class FlowSettings {
    private let defaults = UserDefaults.standard

    private enum Key {
        static let triggerKey = "cf.triggerKey"
        static let doubleTapHandsFree = "cf.doubleTapHandsFree"
        static let clearClaudeInput = "cf.clearClaudeInput"
        static let restoreClipboard = "cf.restoreClipboard"
        static let showHUD = "cf.showHUD"
        static let autoFocusFallback = "cf.autoFocusFallback"
    }

    var triggerKey: TriggerKey {
        get {
            guard let raw = defaults.string(forKey: Key.triggerKey),
                  let parsed = TriggerKey(rawValue: raw) else {
                return .rightOption
            }
            return parsed
        }
        set { defaults.set(newValue.rawValue, forKey: Key.triggerKey) }
    }

    var doubleTapHandsFree: Bool {
        get { defaults.object(forKey: Key.doubleTapHandsFree) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.doubleTapHandsFree) }
    }

    var clearClaudeInput: Bool {
        get { defaults.object(forKey: Key.clearClaudeInput) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.clearClaudeInput) }
    }

    var restoreClipboard: Bool {
        get { defaults.object(forKey: Key.restoreClipboard) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.restoreClipboard) }
    }

    var showHUD: Bool {
        get { defaults.object(forKey: Key.showHUD) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.showHUD) }
    }

    var autoFocusFallback: Bool {
        get { defaults.object(forKey: Key.autoFocusFallback) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoFocusFallback) }
    }
}
