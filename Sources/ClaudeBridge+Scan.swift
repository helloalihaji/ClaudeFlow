import ApplicationServices
import CoreGraphics
import Foundation

extension ClaudeBridge {
    struct WindowScanResult {
        var dictationButton: AXUIElement?
        var dictationKind: DictationButtonKind?
        var dictationPriority: Int = 0
        var cancelButton: AXUIElement?
        var composers: [AXUIElement] = []
        var interestingButtons: [String] = []
        var allButtonsNearComposer: [String] = []
        var visitedCount: Int = 0
    }

    func scanWindow(_ window: AXUIElement, collectDiagnostics: Bool = false) -> WindowScanResult {
        var result = WindowScanResult()
        var queue: [AXUIElement] = [window]
        var allInteractive: [(element: AXUIElement, role: String, label: String)] = []
        var cursor = 0
        let maxNodes = 4_000

        while cursor < queue.count && result.visitedCount < maxNodes {
            let el = queue[cursor]
            cursor += 1
            result.visitedCount += 1

            let role = AXHelpers.role(el)
            let subrole = AXHelpers.subrole(el)

            let isButtonLike =
                role == kAXButtonRole as String ||
                role == kAXCheckBoxRole as String ||
                role == kAXPopUpButtonRole as String ||
                role == kAXMenuButtonRole as String ||
                role == kAXRadioButtonRole as String ||
                subrole == "AXToggle" ||
                subrole == "AXToggleButton" ||
                subrole == "AXSwitch"

            if isButtonLike {
                let rawLabel = AXHelpers.label(el)
                if collectDiagnostics {
                    allInteractive.append((el, role, rawLabel))
                }
                if !rawLabel.isEmpty {
                    let lower = rawLabel.lowercased()
                    if collectDiagnostics && (lower.contains("mic") || lower.contains("dictat") || lower.contains("voice") || lower.contains("record") || lower.contains("listen") || lower.contains("connect")) {
                        let help = AXHelpers.stringAttribute(el, kAXHelpAttribute) ?? ""
                        let helpTag = help.isEmpty ? "" : " help=\"\(help)\""
                        result.interestingButtons.append("\"\(rawLabel)\" [\(role)/\(subrole)\(helpTag)]")
                    }
                    if let (kind, priority) = classifyButton(element: el, role: role, label: rawLabel, lower: lower) {
                        switch kind {
                        case .cancel:
                            if result.cancelButton == nil {
                                result.cancelButton = el
                            }
                        default:
                            if priority > result.dictationPriority {
                                result.dictationPriority = priority
                                result.dictationButton = el
                                result.dictationKind = kind
                            }
                        }
                    }
                }
            }

            if isEditableComposer(element: el, role: role, subrole: subrole) {
                result.composers.append(el)
            }

            if role != kAXStaticTextRole as String {
                let kids = AXHelpers.children(el)
                if !kids.isEmpty {
                    queue.append(contentsOf: kids)
                }
            }
        }

        if collectDiagnostics,
           let composer = pickBestComposer(result.composers, near: result.dictationButton),
           let compRect = AXHelpers.frame(composer) {
            let expanded = compRect.insetBy(dx: -160, dy: -80)
            for item in allInteractive {
                if let r = AXHelpers.frame(item.element), r.intersects(expanded) {
                    let lbl = item.label.isEmpty ? "(no-label)" : "\"\(item.label)\""
                    result.allButtonsNearComposer.append("\(lbl) [\(item.role)] @\(Int(r.origin.x)),\(Int(r.origin.y))")
                }
            }
        }

        return result
    }

    private func classifyButton(
        element: AXUIElement,
        role: String,
        label: String,
        lower: String
    ) -> (DictationButtonKind, Int)? {
        if cancelKeywords.contains(where: { lower.contains($0) }) {
            return (.cancel(label: label), 100)
        }
        if finishingKeywords.contains(where: { lower.contains($0) }) {
            return (.finishing(label: label), 92)
        }

        let helpLower = (AXHelpers.stringAttribute(element, kAXHelpAttribute) ?? "").lowercased()
        let isDisabled = AXHelpers.boolAttribute(element, kAXEnabledAttribute) == false
        let isBusy = AXHelpers.boolAttribute(element, "AXBusy") == true

        if connectingKeywords.contains(where: { lower.contains($0) || helpLower.contains($0) }) {
            return (.connecting(label: label), 88)
        }

        if stopKeywords.contains(where: { lower.contains($0) }) {
            if isDisabled || isBusy {
                return (.connecting(label: label), 88)
            }
            return (.activeStop(label: label), 80)
        }

        let isPressedToggle = (role == kAXCheckBoxRole as String) && (AXHelpers.boolAttribute(element, kAXValueAttribute) == true)

        if lower == "dictate" || lower.contains("dictate a reply") || lower.contains("press and hold to record") || lower.contains("start dictation") {
            if isPressedToggle {
                return (isDisabled || isBusy) ? (.connecting(label: label), 86) : (.activeStop(label: label), 85)
            }
            return (.idleStart(label: label), 65)
        }
        if startKeywords.contains(where: { lower.contains($0) }) {
            return isPressedToggle ? (.activeStop(label: label), 75) : (.idleStart(label: label), 45)
        }
        if lower == "microphone" || lower.contains("turn on microphone") {
            return isPressedToggle ? (.activeStop(label: label), 70) : (.idleStart(label: label), 30)
        }
        return nil
    }

    private func isEditableComposer(element: AXUIElement, role: String, subrole: String) -> Bool {
        if role == kAXTextAreaRole as String || subrole == "AXContentEditable" {
            return true
        }
        if role == kAXTextFieldRole as String {
            if let rect = AXHelpers.frame(element), rect.width < 120 {
                return false
            }
            return true
        }
        if role == kAXGroupRole as String,
           let editable = AXHelpers.boolAttribute(element, "AXEditable"),
           editable {
            return true
        }
        return false
    }

    func pickBestComposer(_ composers: [AXUIElement], near button: AXUIElement?) -> AXUIElement? {
        guard !composers.isEmpty else { return nil }
        guard let button, let btnRect = AXHelpers.frame(button) else {
            return composers.last
        }

        let btnCenter = CGPoint(x: btnRect.midX, y: btnRect.midY)
        return composers.min { a, b in
            distanceScore(composer: a, to: btnCenter) < distanceScore(composer: b, to: btnCenter)
        }
    }

    private func distanceScore(composer: AXUIElement, to point: CGPoint) -> CGFloat {
        guard let rect = AXHelpers.frame(composer) else { return 1_000_000 }
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }
}
