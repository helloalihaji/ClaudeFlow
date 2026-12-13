import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

@MainActor
enum FlowLog {
    private static let maxLogBytes: UInt64 = 1_000_000

    static let logURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ClaudeFlow.log")
    }()

    static func write(_ message: String) {
        rotateIfNeeded()
        let line = "[\(Date.now.ISO8601Format())] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }

    private static func rotateIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attrs[.size] as? UInt64,
              size >= maxLogBytes else {
            return
        }
        let backupURL = logURL.deletingPathExtension().appendingPathExtension("log.1")
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.moveItem(at: logURL, to: backupURL)
    }
}

enum AXHelpers {
    static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            // String literal avoids strict Swift 6 concurrency error on C global kAXTrustedCheckOptionPrompt.
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    static func isSecureEventInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    static func stringAttribute(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        guard status == .success, let value else { return nil }
        return value as? String
    }

    static func boolAttribute(_ element: AXUIElement, _ attr: String) -> Bool? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        guard status == .success, let value else { return nil }
        if let num = value as? NSNumber {
            return num.boolValue
        }
        return value as? Bool
    }

    static func intAttribute(_ element: AXUIElement, _ attr: String) -> Int? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        guard status == .success, let value else { return nil }
        if let num = value as? NSNumber {
            return num.intValue
        }
        return value as? Int
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        guard status == .success, let array = value as? [AXUIElement] else { return [] }
        return array
    }

    static func windows(_ appElement: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []

        func appendIfNew(_ el: AXUIElement) {
            if !result.contains(where: { CFEqual($0, el) }) {
                result.append(el)
            }
        }

        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
           let array = value as? [AXUIElement] {
            array.forEach(appendIfNew)
        }

        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var winRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attr as CFString, &winRef) == .success,
               let winRef,
               CFGetTypeID(winRef) == AXUIElementGetTypeID() {
                appendIfNew(winRef as! AXUIElement)
            }
        }

        if result.isEmpty {
            for child in children(appElement) where role(child) == kAXWindowRole as String {
                appendIfNew(child)
            }
        }

        return result
    }

    static func role(_ element: AXUIElement) -> String {
        stringAttribute(element, kAXRoleAttribute) ?? ""
    }

    static func subrole(_ element: AXUIElement) -> String {
        stringAttribute(element, kAXSubroleAttribute) ?? ""
    }

    static func label(_ element: AXUIElement) -> String {
        for attr in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            if let text = stringAttribute(element, attr)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
        }
        return ""
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef, let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    static func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    @discardableResult
    static func setValue(_ element: AXUIElement, text: String) -> AXError {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, text as CFTypeRef)
    }

    @discardableResult
    static func focus(_ element: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    static func enableElectronAccessibility(pid: pid_t) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Reads text from standard AXTextArea/AXTextField as well as Chromium/ProseMirror contenteditable trees.
    /// Empirically verified on Electron/Chromium macOS:
    /// - `AXStringForRange` and `AXChildren` preserve logical DOM order for mixed RTL (Persian) + LTR (English/digits).
    /// - `AXValue` and `AXTextMarkerRange` return visually-reordered BiDi runs.
    static func readText(from element: AXUIElement) -> String {
        readTextWithSource(from: element).text
    }

    static func readTextWithSource(from element: AXUIElement) -> (text: String, source: String) {
        if let charCount = intAttribute(element, kAXNumberOfCharactersAttribute), charCount == 0 {
            return ("", "empty")
        }

        let placeholder = stringAttribute(element, kAXPlaceholderValueAttribute)
            .map(normalizeWhitespace) ?? ""

        if let rangeText = readTextViaStringForRange(from: element), !rangeText.isEmpty {
            let clean = normalizeWhitespace(rangeText)
            if clean != placeholder {
                return (clean, "AXStringForRange")
            }
        }

        var paragraphs: [String] = []
        collectParagraphs(from: element, depth: 0, maxDepth: 8, into: &paragraphs)
        let joined = normalizeWhitespace(paragraphs.joined(separator: "\n"))
        if !joined.isEmpty && joined != placeholder {
            return (joined, "AXChildren")
        }

        if let val = stringAttribute(element, kAXValueAttribute), !val.isEmpty {
            let clean = normalizeWhitespace(val)
            return clean == placeholder ? ("", "placeholder") : (clean, "AXValue-fallback")
        }

        return ("", "empty")
    }

    static func readTextViaTextMarkerRange(from element: AXUIElement) -> String? {
        var markerRange: CFTypeRef?
        let rangeErr = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXTextMarkerRangeForUIElement" as CFString,
            element,
            &markerRange
        )
        guard rangeErr == .success, let markerRange else { return nil }

        var result: CFTypeRef?
        let strErr = AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            markerRange,
            &result
        )
        guard strErr == .success, let str = result as? String else { return nil }
        return str
    }

    static func readTextViaStringForRange(from element: AXUIElement) -> String? {
        guard let charCount = intAttribute(element, kAXNumberOfCharactersAttribute), charCount > 0 else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: charCount)
        guard let rangeVal = AXValueCreate(.cfRange, &cfRange) else { return nil }

        var result: CFTypeRef?
        let err = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeVal,
            &result
        )
        guard err == .success, let str = result as? String else { return nil }
        return str
    }

    static func debugReadMethods(from element: AXUIElement) -> String {
        let count = intAttribute(element, kAXNumberOfCharactersAttribute).map(String.init) ?? "nil"
        let range = readTextViaStringForRange(from: element).map { "\"\($0)\"" } ?? "nil"
        var paragraphs: [String] = []
        collectParagraphs(from: element, depth: 0, maxDepth: 8, into: &paragraphs)
        let kids = "\"\(paragraphs.joined(separator: "\\n"))\""
        let axVal = stringAttribute(element, kAXValueAttribute).map { "\"\($0)\"" } ?? "nil"
        return """
          Composer AXNumberOfCharacters: \(count)
          [1] AXStringForRange: \(range)
          [2] AXChildren:       \(kids)
          [3] AXValue:          \(axVal)
        """
    }

    private static func collectParagraphs(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        into paragraphs: inout [String]
    ) {
        guard depth <= maxDepth else { return }
        let kids = children(element)
        guard !kids.isEmpty else {
            if role(element) == kAXStaticTextRole as String {
                let text = stringAttribute(element, kAXValueAttribute) ?? stringAttribute(element, kAXTitleAttribute) ?? ""
                if !text.isEmpty { paragraphs.append(text) }
            }
            return
        }

        var inlineBuffer = ""
        for child in kids {
            let r = role(child)
            if r == kAXStaticTextRole as String {
                let text = stringAttribute(child, kAXValueAttribute) ?? stringAttribute(child, kAXTitleAttribute) ?? ""
                inlineBuffer += text
            } else {
                if !inlineBuffer.isEmpty {
                    paragraphs.append(inlineBuffer)
                    inlineBuffer = ""
                }
                collectParagraphs(from: child, depth: depth + 1, maxDepth: maxDepth, into: &paragraphs)
            }
        }
        if !inlineBuffer.isEmpty {
            paragraphs.append(inlineBuffer)
        }
    }

    static func normalizeWhitespace(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func syntheticClick(at point: CGPoint) {
        guard let source = CGEventSource(stateID: .privateState),
              let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            return
        }
        move.post(tap: .cghidEventTap)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
