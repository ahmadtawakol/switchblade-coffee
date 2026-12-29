import Darwin
import Foundation

/// The updater and the sleep helper are separate choices. Basic mode never
/// requires a native login item. Without the updater there is no update traffic.
struct SetupPlan: Sendable {
    let core: CoffeeInstaller
    let updater: UpdateStore
    let home: URL
    var version: String { core.version }
    var helperInstalled: Bool { core.helperInstalled }
    var basicInstalled: Bool { core.basicInstalled }
    var updatesEnabled: Bool { updater.enabled }
    // A manual CLI removal or a half-installed state is never a request to
    // reinstall the plugin, or to change which components are enabled.
    var canUpdate: Bool {
        guard updatesEnabled, core.installed, helperInstalled != basicInstalled else { return false }
        return ["plugin.wasm", "switchblade.toml"].allSatisfy {
            FileManager.default.fileExists(atPath:core.target.appendingPathComponent($0).path)
        }
    }

    init() throws {
        try self.init(home: FileManager.default.homeDirectoryForCurrentUser,
                      app: Bundle.main.bundleURL)
    }

    init(home: URL, app: URL, agent: (any CoffeeAgent)? = nil, updates: (any CoffeeAgent)? = nil) throws {
        self.home = home
        let contents = app.appendingPathComponent("Contents")
        let info = try PropertyListSerialization.propertyList(from:Data(contentsOf:contents.appendingPathComponent("Info.plist")), format:nil)
        guard let dict = info as? [String:Any],
              dict["CFBundleIdentifier"] as? String == "com.ahmadtawakol.switchblade-coffee.installer",
              let version = dict["CFBundleShortVersionString"] as? String else { throw ReleaseFeed.Failure.version }
        core = try CoffeeInstaller(home:home, contents:contents, version:version,
            switchblade:URL(fileURLWithPath:"/Applications/Switchblade.app/Contents/MacOS/switchblade"), agent:agent)
        updater = try UpdateStore(home:home, service:updates)
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        let dir = home.appendingPathComponent("Library/Caches/local.switchblade.coffee")
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let fd = open(dir.appendingPathComponent("setup.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw InstallError("Couldn’t open the Coffee setup lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw InstallError("Another Coffee installation is in progress. Please retry shortly.") }
        return try body()
    }

    // The command line can add options to a fresh GitHub installation only.
    // Recheck under the same lock as the install so a second request cannot
    // silently replace the first user's choices, even if it passed preflight.
    private func requireFreshBasic() throws {
        let fm = FileManager.default
        let basic = core.contents.appendingPathComponent("Resources/basic")
        let existing = [core.helper, core.plist, updater.app, updater.plist,
                        core.target.appendingPathComponent(CoffeeInstaller.marker)] +
            ["local.key", "port", "schedule.json", "menu-enabled"].map { core.folder.appendingPathComponent($0) }
        guard basicInstalled, !existing.contains(where: { fm.fileExists(atPath:$0.path) }),
              try !core.service.loaded(), try !updater.service.loaded() else {
            throw InstallError("Setup requires a fresh Coffee Basic installation. Open Coffee Installer to manage an existing setup.")
        }
        for name in ["switchblade.toml", "plugin.wasm"] {
            guard fm.contentsEqual(atPath:core.target.appendingPathComponent(name).path,
                                   andPath:basic.appendingPathComponent(name).path) else {
                throw InstallError("This installer and Coffee Basic don’t match. No options were changed.")
            }
        }
    }

    func apply(helper: Bool, updates: Bool, firstSetupOnly: Bool = false) throws {
        try withLock {
            if firstSetupOnly {
                try requireFreshBasic()
                if !helper && !updates { return }
            }
            _ = try core.verifyIdle()
            if updates {
                try updater.replacing(with:core.contents.deletingLastPathComponent(), scheduled:false) {
                    try core.install(withHelper:helper)
                }
            } else {
                // Never leave a previously enabled updater active on a successful opt-out.
                if !firstSetupOnly { try updater.disable() }
                try core.install(withHelper:helper)
            }
            if firstSetupOnly {
                guard helperInstalled == helper, basicInstalled == !helper, updatesEnabled == updates,
                      try core.service.loaded() == helper, try updater.service.loaded() == updates else {
                    throw InstallError("Couldn’t confirm Coffee’s login items. Check Coffee Installer and Login Items & Extensions.")
                }
            }
        }
    }

    func removeAll() throws {
        try withLock {
            try updater.disable()
            try core.remove()
        }
    }

    // Called only on a verified candidate from ReleaseFeed, under the install
    // lock. Recheck the user's choices after the download and preserve them.
    func applyVerified(_ app: URL) throws {
        guard canUpdate else { return }
        let full = helperInstalled && !basicInstalled
        if full, try !core.verifyIdle() { return }
        let upgrade = try SetupPlan(home:home, app:app, agent:core.service, updates:updater.service)
        let installedVersion = try String(contentsOf:core.target.appendingPathComponent("switchblade.toml"),encoding:.utf8)
            .components(separatedBy:"\n").first { $0.hasPrefix("version = \"") }
        guard let field = installedVersion?.split(separator:"\"").dropFirst().first,
              let current = field.split(separator:"+").first,
              try ReleaseFeed.Version(upgrade.version) > ReleaseFeed.Version(String(current))
        else { return }
        try updater.replacing(with:app, scheduled:true) {
            try upgrade.core.install(withHelper:full)
        }
    }
}

struct UpdateStore: Sendable {
    static let label = "local.switchblade.coffee.updates"
    let directory: URL
    let plist: URL
    let app: URL
    let service: any CoffeeAgent
    private var fm: FileManager { .default }
    private var marker: URL { directory.appendingPathComponent(".coffee-updater") }
    private var executable: URL { app.appendingPathComponent("Contents/MacOS/CoffeeInstaller") }
    private var arguments: [String] { [executable.path, "--check-for-updates"] }
    var lastCheck: URL { directory.appendingPathComponent("last-check") }
    var enabled: Bool { fm.fileExists(atPath:plist.path) && fm.isExecutableFile(atPath:executable.path) }

    init(home: URL, service: (any CoffeeAgent)? = nil) throws {
        directory = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffeeUpdates")
        app = directory.appendingPathComponent("Coffee Installer.app", isDirectory:true)
        plist = home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
        self.service = service ?? LoginAgent(plist:plist, jobLabel:Self.label)
        try protect()
    }

    private func protect() throws {
        let conflict = InstallError("Coffee can’t safely replace the existing update files. Check the installation before continuing.")
        for url in [directory, app, marker, plist, lastCheck] {
            var st = stat()
            if lstat(url.path,&st) == 0 {
                guard st.st_uid == getuid(), st.st_mode & S_IFMT == ((url == directory || url == app) ? S_IFDIR : S_IFREG)
                else { throw conflict }
            } else if errno != ENOENT { throw conflict }
        }
        if fm.fileExists(atPath:directory.path) {
            guard (try? Data(contentsOf:marker)) == Data(Self.label.utf8) else { throw conflict }
        }
        if fm.fileExists(atPath:plist.path) {
            let value = try PropertyListSerialization.propertyList(from:Data(contentsOf:plist),format:nil)
            guard let settings = value as? [String:Any], settings["Label"] as? String == Self.label,
                  settings["ProgramArguments"] as? [String] == arguments else { throw conflict }
        }
    }

    // Swap verified app bundles atomically. The updater running from the old
    // bundle can exit normally without unloading its own launchd job.
    private func exchange(_ staged: URL, existing: Bool) throws {
        let result = existing ? renamex_np(staged.path,app.path,UInt32(RENAME_SWAP)) : rename(staged.path,app.path)
        guard result == 0 else { throw InstallError("Couldn’t replace the Coffee updater.") }
    }

    func replacing(with source: URL, scheduled: Bool, apply: () throws -> Void) throws {
        try protect()
        let loaded = try service.loaded()
        let hadPlist = fm.fileExists(atPath:plist.path)
        if loaded && !hadPlist { throw InstallError("An unrelated login item is using the Coffee updater label.") }
        if scheduled && (!enabled || !loaded) { return }
        if !fm.fileExists(atPath:directory.path) {
            try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try Data(Self.label.utf8).write(to:marker,options:.withoutOverwriting)
        }
        let staged = directory.appendingPathComponent(".staged-" + UUID().uuidString, isDirectory:true)
        let existed = fm.fileExists(atPath:app.path)
        var retainBackup = false
        defer { if !retainBackup { try? fm.removeItem(at:staged) } }
        try fm.copyItem(at:source,to:staged)
        guard fm.isExecutableFile(atPath:staged.appendingPathComponent("Contents/MacOS/CoffeeInstaller").path) else {
            throw InstallError("The updater is incomplete.")
        }
        try exchange(staged,existing:existed)
        do {
            if !hadPlist {
                try fm.createDirectory(at:plist.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                // Wake hourly to retry deferred checks, with a 24h network gate.
                let definition: [String:Any] = ["Label":Self.label, "ProgramArguments":arguments,
                    "StartInterval":3600, "ProcessType":"Background", "LimitLoadToSessionType":"Aqua",
                    "Umask":0o077, "RunAtLoad":true]
                let data = try PropertyListSerialization.data(fromPropertyList:definition,format:.xml,options:0)
                try data.write(to:plist, options:.withoutOverwriting)
                try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:plist.path)
            }
            if !loaded { try service.start() }
            try apply()
        } catch {
            let original = error
            if !loaded, try service.loaded() { try service.stop() }
            if !hadPlist && fm.fileExists(atPath:plist.path) { try fm.removeItem(at:plist) }
            if existed {
                retainBackup = true
                try exchange(staged,existing:true)
                retainBackup = false
            } else { try fm.removeItem(at:app) }
            throw original
        }
    }

    func disable() throws {
        try protect()
        if try service.loaded() {
            guard fm.fileExists(atPath:plist.path) else { throw InstallError("Unrecognized updater service.") }
            try service.stop()
        }
        for url in [plist,app,lastCheck] where fm.fileExists(atPath:url.path) { try fm.removeItem(at:url) }
        if fm.fileExists(atPath:directory.path) {
            let contents = try fm.contentsOfDirectory(atPath: directory.path)
            if contents.allSatisfy({ $0 == marker.lastPathComponent }) { try fm.removeItem(at:directory) }
        }
    }
}

enum UpdateRunner {
    static func check(_ plan: SetupPlan, now: Date = Date(),
                      fetch: (URL,URL) throws -> URL? = ReleaseFeed.fetch) throws {
        let store = plan.updater
        guard plan.canUpdate else { return }
        if plan.helperInstalled, try !plan.core.verifyIdle() { return }
        if let old = try? String(contentsOf:store.lastCheck,encoding:.utf8), let seconds = Double(old) {
            let elapsed = now.timeIntervalSince1970 - seconds
            if elapsed >= 0 && elapsed < 86400 { return }
        }
        let staging = store.directory.appendingPathComponent(".download-" + UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:staging) }
        // Store only the attempt time, never a URL, login token or user data.
        try Data(String(now.timeIntervalSince1970).utf8).write(to:store.lastCheck,options:.atomic)
        if let candidate = try fetch(store.app,staging) {
            try plan.applyVerified(candidate)
        }
    }

    static func run() -> Int32 {
        do {
            let plan = try SetupPlan()
            guard Bundle.main.bundleURL.standardizedFileURL.path == plan.updater.app.standardizedFileURL.path else { return 1 }
            try plan.withLock { try check(plan) }
            return 0
        } catch {
            if let failure = error as? ReleaseFeed.Failure {
                FileHandle.standardError.write(Data((failure.localizedDescription + "\n").utf8))
            }
            return 1
        }
    }
}
