import AppKit
import Foundation
import IOKit.hidsystem

@main
@MainActor
struct VerifyClaudeFlow {
    static var passed = 0
    static var failed = 0

    static func expect(_ cond: Bool, _ label: String) {
        if cond {
            passed += 1
        } else {
            failed += 1
            print("FAIL: \(label)")
        }
    }

    static func main() async {
        // 1. TriggerKey masks
        let rightAlt = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | NSEvent.ModifierFlags.RawValue(NX_DEVICERALTKEYMASK))
        let leftAlt = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | NSEvent.ModifierFlags.RawValue(NX_DEVICELALTKEYMASK))
        let shiftAndRightAlt = NSEvent.ModifierFlags(rawValue: rightAlt.rawValue | NSEvent.ModifierFlags.shift.rawValue)

        expect(TriggerKey.rightOption.isPressed(flags: rightAlt), "rightOption pressed")
        expect(!TriggerKey.rightOption.isPressed(flags: leftAlt), "leftOption not rightOption")
        expect(!TriggerKey.rightOption.isPressed(flags: []), "empty not pressed")

        // 2. extractNewTranscript (including NBSP/ZWSP + Persian RTL)
        let bridge = ClaudeBridge()
        expect(bridge.extractNewTranscript(before: "", after: "سلام چطوری خوبی؟") == "سلام چطوری خوبی؟", "Persian empty baseline")
        expect(bridge.extractNewTranscript(before: "سلام ", after: "سلام این تست است") == "این تست است", "Persian prefix draft")
        expect(bridge.extractNewTranscript(before: "سلام دوست من", after: "سلام عزیزترین دوست من") == "عزیزترین", "Persian middle insert")
        expect(bridge.extractNewTranscript(before: "", after: "\u{200B}\u{00A0}سلام\u{00A0}خوبی\u{200B}") == "سلام خوبی", "NBSP + ZWSP normalization")
        expect(bridge.extractNewTranscript(before: "hello world", after: "hello\u{00A0}world\u{200B} extra") == "extra", "NBSP + ZWSP diff alignment")
        expect(bridge.extractNewTranscript(before: "hello", after: "hello") == "", "Identical returns empty")

        // 3. HotkeyMonitor Hold-to-Talk
        let monitor = HotkeyMonitor(triggerKey: .rightOption, doubleTapHandsFree: true)
        monitor.checkSystemActivity = false
        var starts: [Bool] = []
        var stops = 0
        var cancels = 0
        monitor.onStartRecording = { starts.append($0) }
        monitor.onStopRecording = { stops += 1 }
        monitor.onCancelRecording = { cancels += 1 }

        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(230))
        expect(starts == [false], "Hold starts non-hands-free")
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        expect(stops == 1, "Release stops hold")

        // 4. Regression: Release Right Option while Shift is still held must NOT strand isTriggerDown!
        starts.removeAll(); stops = 0; cancels = 0
        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitor.handleFlagsChanged(keyCode: 56, flags: shiftAndRightAlt)
        monitor.handleFlagsChanged(keyCode: 61, flags: .shift)
        monitor.handleFlagsChanged(keyCode: 56, flags: [])
        try? await Task.sleep(for: .milliseconds(200))
        expect(starts.isEmpty && stops == 0, "Modifier chord did not trigger")

        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(230))
        expect(starts == [false], "Next hold works after chord release")
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        expect(stops == 1, "Next release stops cleanly")

        // 5. Regression: Stop tap in hands-free does NOT count as tap #1 of a new double-tap
        starts.removeAll(); stops = 0; cancels = 0
        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        try? await Task.sleep(for: .milliseconds(100))
        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        expect(starts == [true], "Double-tap enters hands-free")

        try? await Task.sleep(for: .milliseconds(100))
        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        try? await Task.sleep(for: .milliseconds(80))
        monitor.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitor.handleFlagsChanged(keyCode: 61, flags: [])
        expect(stops == 1 && starts.count == 1, "Stop tap does not accidentally re-enter hands-free")

        // 6. Escape cancels active hands-free (fresh monitor so Test 5's trailing tap doesn't pair)
        let monitorEsc = HotkeyMonitor(triggerKey: .rightOption, doubleTapHandsFree: true)
        monitorEsc.checkSystemActivity = false
        starts.removeAll(); stops = 0; cancels = 0
        monitorEsc.onStartRecording = { starts.append($0) }
        monitorEsc.onStopRecording = { stops += 1 }
        monitorEsc.onCancelRecording = { cancels += 1 }
        monitorEsc.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitorEsc.handleFlagsChanged(keyCode: 61, flags: [])
        try? await Task.sleep(for: .milliseconds(100))
        monitorEsc.handleFlagsChanged(keyCode: 61, flags: rightAlt)
        try? await Task.sleep(for: .milliseconds(40))
        monitorEsc.handleFlagsChanged(keyCode: 61, flags: [])
        expect(starts == [true], "Hands-free started before Esc")
        monitorEsc.handleKeyDown(keyCode: 53)
        expect(cancels == 1 && stops == 0, "Esc cancels hands-free")

        print("RESULT: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
