import AppKit
import CoreGraphics

/// Switchblade has already confirmed that this activation belongs to Coffee.
/// Sample once when that authenticated request arrives. Never poll the pointer,
/// install an event monitor, or log a pointer location.
struct WidgetClick {
    let point: CGPoint
    let keyboardActivation: Bool
    let receivedAt: TimeInterval

    static func keyboardLikely(mouseAge: Double, keyAge: Double, pressed: Bool) -> Bool {
        // Event ages are session-wide. Missing, equal and zero ages are
        // ambiguous. A missing recent mouse timestamp is not a keyboard event.
        !pressed && keyAge.isFinite && keyAge > 0 && keyAge < 0.25 &&
            mouseAge > keyAge + 0.001
    }

    static func sample() -> Self? {
        let timestamp = ProcessInfo.processInfo.systemUptime
        guard let point = CGEvent(source:nil)?.location else { return nil }
        let state = CGEventSourceStateID.combinedSessionState
        let keyboard = keyboardLikely(
            mouseAge:CGEventSource.secondsSinceLastEventType(state,eventType:.leftMouseDown),
            keyAge:CGEventSource.secondsSinceLastEventType(state,eventType:.keyDown),
            pressed:CGEventSource.buttonState(state,button:.left))
        return Self(point:point, keyboardActivation:keyboard, receivedAt:timestamp)
    }

    /// Both coordinates are in global, top-left Quartz points. The host renders
    /// the card at logical width 750pt, with the panel rounded to whole points.
    func isMug(panel: CGRect, card: CGRect) -> Bool {
        guard !keyboardActivation, panel.contains(point), card.height == 36, card.width > 50,
              (674...976).contains(panel.width), card.minX >= 0, card.maxX <= 750 else { return false }
        let scale = panel.width / 750.0
        let local = CGPoint(x:(point.x-panel.minX)/scale, y:(point.y-panel.minY)/scale)
        // Symbol centered at (18,18), title starts at x=39. The whole leading
        // square is the button, including its padding. Clip a scrolled card
        // to the visible region below the launcher's search bar.
        return local.y >= 56 && card.contains(local) && local.x < card.minX + 36
    }

    func panel(in windows: [[String:Any]], pid: pid_t) -> CGRect? {
        let candidates: [(CGRect, Bool)] = windows.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let bounds = info[kCGWindowBounds as String] as? [String:Any],
                  let frame = CGRect(dictionaryRepresentation:bounds as CFDictionary),
                  (674...976).contains(frame.width), frame.height > 56,
                  frame.contains(point) else { return nil }
            let main = (info[kCGWindowLayer as String] as? NSNumber)?.intValue == NSWindow.Level.statusBar.rawValue
            return (frame,main)
        }
        let preferred = candidates.filter { $0.1 }
        if preferred.count == 1 { return preferred[0].0 }
        return candidates.count == 1 ? candidates.first?.0 : nil
    }

    func window(for pid: pid_t) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String:Any]] else { return nil }
        return panel(in:list,pid:pid)
    }

    static func card(in root: [String:Any]) -> CGRect? {
        guard root["visible"] as? Bool == true, root["mode"] as? String == "root",
              root["query"] as? String == "", root["actions_open"] as? Bool == false,
              let rows = root["elements"] as? [[String:Any]] else { return nil }
        let cards = rows.filter { row in
            guard row["role"] as? String == "widget", row["key"] as? String == "widget:plugin",
                  row["disabled"] as? Bool != true, let title = row["label"] as? String else { return false }
            return ["Coffee On","Coffee Off","Coffee · External"].contains(title)
        }
        guard cards.count == 1, let r = cards[0]["rect"] as? [NSNumber], r.count == 4 else { return nil }
        let rect = CGRect(x:r[0].doubleValue, y:r[1].doubleValue, width:r[2].doubleValue, height:r[3].doubleValue)
        return rect.maxY > 56 ? rect : nil
    }
}

/// Use the activation's receipt time, even when macOS has no matching
/// hardware event. Repeated reads of an old event must not lock out clicks.
struct MugPressGate {
    private var lastPress: TimeInterval?
    mutating func accept(_ down: TimeInterval, interval: TimeInterval) -> Bool {
        if let lastPress, down - lastPress < interval { return false }
        lastPress = down
        return true
    }
}
