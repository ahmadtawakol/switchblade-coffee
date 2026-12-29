import AppKit

/// Optional control surface. The session controller remains the only owner of sleep assertions.
final class CoffeeMenu: NSObject, NSMenuDelegate {
    private let action: (String, String) -> [String: String]
    private var item: NSStatusItem?
    private var status: [String: String] = [:]
    private var isActive: Bool { status["title"] == "Coffee On" }

    init(action: @escaping (String, String) -> [String: String]) {
        self.action = action
        super.init()
    }

    func update(enabled: Bool, status: [String: String]) {
        guard enabled else {
            if let item = item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            return
        }
        guard item == nil || status != self.status else { return }
        self.status = status
        if item == nil {
            let entry = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            entry.menu = makeMenu("Coffee")
            item = entry
        }
        guard let button = item?.button else { return }
        let label = status["title"] ?? "Coffee"
        let symbol = isActive ? "mug.fill" : "mug"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.image?.isTemplate = true
        button.toolTip = status["summary"] ?? label
        button.setAccessibilityLabel(button.toolTip)
    }

    private func makeMenu(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    private func add(_ menu: NSMenu, _ label: String, _ command: String = "",
                     _ argument: String = "", icon: String? = nil) -> NSMenuItem {
        let row = menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
        if let icon = icon {
            row.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        }
        if !command.isEmpty {
            row.representedObject = [command, argument]
            row.target = self
            row.action = #selector(selected(_:))
        }
        return row
    }

    // Populate on open. A status tick must not move the menu underneath the pointer.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard menu === item?.menu else { fillApps(menu); return }
        let heading = status["summary"] ?? status["title"] ?? "Coffee"
        add(menu, heading).isEnabled = false
        menu.addItem(.separator())
        if status["title"] == "Coffee" {
            _ = add(menu, "Refresh Status", "status", icon: "arrow.clockwise")
        } else if isActive {
            _ = add(menu, "Decaffeinate", "stop", icon: "stop.circle")
        } else {
            _ = add(menu, "Caffeinate", "start", icon: "mug.fill")
        }
        let durations = NSMenu(title: "Duration")
        for (name, arg) in [("10 Minutes", "10m"), ("30 Minutes", "30m"), ("1 Hour", "1h"),
                            ("2 Hours", "2h"), ("4 Hours", "4h"), ("8 Hours", "8h"), ("12 Hours", "12h")] {
            _ = add(durations, name, "for", arg)
        }
        add(menu, isActive ? "Set Duration" : "Caffeinate For", icon: "timer").submenu = durations
        _ = add(menu, "Caffeinate Until…", "until", icon: "clock")
        add(menu, "Caffeinate While Running", icon: "macwindow").submenu = makeMenu("Applications")
        menu.addItem(.separator())
        _ = add(menu, "Hide Menu Bar Icon", "menu-off", icon: "menubar.rectangle")
    }

    private func fillApps(_ menu: NSMenu) {
        let result = action("apps", "")
        for line in (result["rows"] ?? "").split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2, let pid = Int32(fields[0]), pid > 0 else { continue }
            let row = add(menu, String(fields[1]), "while", String(pid))
            row.toolTip = fields.dropFirst(2).filter { !$0.isEmpty }.joined(separator: " · ")
            if let icon = NSRunningApplication(processIdentifier: pid)?.icon?.copy() as? NSImage {
                icon.size = NSSize(width: 16, height: 16)
                row.image = icon
            }
        }
        if menu.items.isEmpty { add(menu, result["error"] ?? "No running apps").isEnabled = false }
    }

    @objc private func selected(_ sender: NSMenuItem) {
        guard let args = sender.representedObject as? [String], args.count == 2 else { return }
        // Dismiss the tracking menu before presenting a dialog or removing the status item.
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            var value = args[1]
            if args[0] == "until" {
                guard let time = self.chooseTime() else { return }
                value = time
            }
            let result = self.action(args[0], value)
            if let error = result["error"], !error.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Coffee couldn’t complete that action"
                alert.informativeText = error
                alert.runModal()
            }
        }
    }

    private func chooseTime() -> String? {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = .hourMinute
        picker.dateValue = Date().addingTimeInterval(3600)
        picker.sizeToFit()
        let alert = NSAlert()
        alert.messageText = "Caffeinate Until"
        alert.informativeText = "Choose a local time. A time that has passed means tomorrow."
        alert.accessoryView = picker
        alert.addButton(withTitle: "Caffeinate")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = picker
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let time = Calendar.current.dateComponents([.hour, .minute], from: picker.dateValue)
        guard let hour = time.hour, let minute = time.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }
}
