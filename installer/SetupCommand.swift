import Foundation

/// Both choices must be explicit. Existing installations are managed in the app.
struct SetupCommand {
    static let usage = "CoffeeInstaller --setup --helper on|off --updates on|off"
    let helper: Bool
    let updates: Bool

    init(arguments: [String]) throws {
        let values = ["on": true, "off": false]
        guard arguments.count == 5, arguments[0] == "--setup",
              arguments[1] == "--helper", let helper = values[arguments[2]],
              arguments[3] == "--updates", let updates = values[arguments[4]] else {
            throw InstallError(Self.usage)
        }
        self.helper = helper
        self.updates = updates
    }

    func apply(to plan: SetupPlan) throws {
        try plan.apply(helper: helper, updates: updates, firstSetupOnly: true)
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments == ["--help"] {
            print(usage)
            print("For a fresh, matching Coffee Basic installation in the default Switchblade profile.")
            return 0
        }
        do {
            let command = try SetupCommand(arguments: arguments)
            guard (ProcessInfo.processInfo.environment["SWITCHBLADE_HOME"] ?? "").isEmpty else {
                throw InstallError("Command-line setup requires the default Switchblade profile.")
            }
            let app = Bundle.main.bundleURL
            try ReleaseFeed.verifySignatures(of: app)
            try ReleaseFeed.assess(app)
            let plan = try SetupPlan()
            try command.apply(to: plan)
            InstallerCleanup.runAfterSuccess(enabled:true)
            print("Coffee \(plan.version) verified. Coffee Helper \(command.helper ? "on" : "off"). Automatic Updates \(command.updates ? "on" : "off").")
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }
}

// The downloaded app runs outside the helper's launch job. Recheck the live
// pairing and choices under the install lock immediately before replacement.
enum SettingsUpdate {
    static func apply(_ plan: SetupPlan, from previous: String, automatic: Bool = false) throws {
        try plan.withLock {
            let core = plan.core
            let fm = FileManager.default
            guard plan.helperInstalled, !plan.basicInstalled,
                  try ReleaseFeed.Version(plan.version) > ReleaseFeed.Version(previous),
                  try core.verifyIdle(),
                  let pair = try core.existingPair(), try pair.health().version == previous else {
                throw InstallError("Coffee changed since the update check. Check for updates again.")
            }
            let config = try String(contentsOf:core.target.appendingPathComponent("switchblade.toml"), encoding:.utf8)
            guard config.contains("version = \"\(previous)+off\"") || config.contains("version = \"\(previous)+on\"") else {
                throw ReleaseFeed.Failure.version
            }
            let store = plan.updater
            guard !store.basicEnabled, !fm.fileExists(atPath:store.plist.path),
                  !fm.fileExists(atPath:store.worker.path) else {
                throw InstallError("Repair the existing updater in Coffee Installer.")
            }
            if automatic && !store.helperEnabled { throw InstallError("Automatic updates are off.") }
            let legacy = store.legacyEnabled ? try store.legacy.loaded() : false
            try plan.installComponents(helper:true, updates:store.helperEnabled || legacy)
            if automatic { try UpdateRunner.success(store,at:Date()) }
            guard try pair.health().version == plan.version else { throw ReleaseFeed.Failure.version }
        }
    }

    static func run(_ args: [String]) -> Int32 {
        guard args.count == 2, (try? ReleaseFeed.Version(args[1])) != nil else { return 1 }
        let app = Bundle.main.bundleURL
        do {
            let plan = try SetupPlan()
            let team = try ReleaseFeed.signingTeam(plan.core.helper, helper:true, team:nil)
            try ReleaseFeed.verifySignatures(of:app, matching:team)
            try ReleaseFeed.assess(app)
            try apply(plan, from:args[1], automatic:args[0] == "--apply-automatic-update")
            // Remove just our own verified, temporary download. Leave the
            // original app intact when running from a normal install location.
            let fm = FileManager.default
            let folder = app.deletingLastPathComponent()
            if folder.deletingLastPathComponent().resolvingSymlinksInPath().path == fm.temporaryDirectory.resolvingSymlinksInPath().path,
               folder.lastPathComponent.hasPrefix("CoffeeUpdate-"),
               UUID(uuidString:String(folder.lastPathComponent.dropFirst("CoffeeUpdate-".count))) != nil,
               app.lastPathComponent == "Coffee Installer.app" {
                try? fm.removeItem(at:app)
                _ = rmdir(folder.path)
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }
}
