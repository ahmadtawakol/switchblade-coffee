import AppKit
import Foundation

/// Narrow bridge to the live launcher. Prefer read-only checks and dispatch
/// only fixed, verified commands in response to explicit user actions.
enum Switchblade {
    private static let binary = "/Applications/Switchblade.app/Contents/MacOS/switchblade"

    private static func capture(_ path: String, _ arguments: [String]) -> Data? {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: path)
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        child.standardOutput = pipe
        let finished = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in finished.signal() }
        do { try child.run() } catch { return nil }
        guard finished.wait(timeout: .now() + .milliseconds(800)) == .success else {
            if child.isRunning { child.terminate() }
            return nil
        }
        guard child.terminationStatus == 0 else { return nil }
        return pipe.fileHandleForReading.readDataToEndOfFile()
    }

    private static func liveInstance(visibleOnly: Bool = false) -> NSRunningApplication? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "anomaly.switchblade")
            .filter { !$0.isTerminated }
        guard apps.count == 1, let app = apps.first, app.executableURL?.path == binary,
              let cmd = capture("/bin/ps", ["-ww", "-p", String(app.processIdentifier), "-o", "args="]),
              String(decoding: cmd, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == binary,
              let response = capture(binary, ["ctl", "status"]),
              let object = try? JSONSerialization.jsonObject(with: response) as? [String:Any],
              let status = object["data"] as? [String:Any], status["running"] as? Bool == true,
              status["demo"] as? Bool == false, status["headless"] as? Bool == false,
              !visibleOnly || status["visible"] as? Bool == true
        else { return nil }
        return app
    }

    // Keep normal hidden launches quiet. Only an open panel needs to
    // reread a changed extension manifest before the next summon.
    static func refreshVisibleCatalog() {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let app = liveInstance(visibleOnly: true), !app.isTerminated else { return }
            let apps = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory:true)
            CoffeeMug.signalCatalog(in:apps)
        }
    }

    enum CardAction { case controls, toggle, ignore }

    static func cardAction(_ input: WidgetClick?) -> CardAction {
        guard let app = liveInstance(visibleOnly:true), !app.isTerminated,
              let raw = capture(binary, ["ctl","inspect"]),
              let response = try? JSONSerialization.jsonObject(with:raw) as? [String:Any],
              let root = response["data"] as? [String:Any],
              root["mode"] as? String == "root", root["visible"] as? Bool == true,
              root["query"] as? String == "", root["actions_open"] as? Bool == false else { return .ignore }
        guard let input, !input.keyboardActivation,
              let card = WidgetClick.card(in:root),
              let panel = input.window(for:app.processIdentifier),
              input.isMug(panel:panel,card:card) else { return .controls }
        return .toggle
    }

    static func openCoffeeControls() {
        // ctl run falls back to normal search for an unregistered key.
        // Confirm the exact status command is present before invoking it.
        let key = "ext:coffee/status"
        guard let raw = capture(binary, ["ctl","search","Coffee"]),
              let response = try? JSONSerialization.jsonObject(with:raw) as? [String:Any],
              let rows = response["data"] as? [[String:Any]],
              rows.contains(where: { $0["key"] as? String == key }) else { return }
        _ = capture(binary, ["ctl","run",key])
    }

    static func showError(_ message: String) {
        _ = capture(binary, ["ctl","toast",String(message.prefix(180))])
    }

    static func releaseIfActive() -> Bool {
        guard let app = liveInstance(), !app.isTerminated else { return CoffeeEngine.switchbladeKeepAwake() == "off" }
        let state = CoffeeEngine.switchbladeKeepAwake()
        guard state == "on" else { return state == "off" }
        _ = capture(binary, ["ctl","open","switchblade://command/keep_awake"])
        for _ in 0..<10 {
            if CoffeeEngine.switchbladeKeepAwake() == "off" { return true }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return false
    }
}
