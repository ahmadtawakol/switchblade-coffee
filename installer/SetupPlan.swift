import Darwin
import Foundation
import OSLog

// A RunAtLoad job can start while the installer still owns this lock. The
// scheduler must wait before reading any files that the installer replaces.
enum SetupLock {
    static func perform<T>(home: URL, wait: TimeInterval, _ body: () throws -> T) throws -> T? {
        let dir = home.appendingPathComponent("Library/Caches/local.switchblade.coffee")
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let fd = open(dir.appendingPathComponent("setup.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw InstallError("Couldn’t open the Coffee setup lock.") }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + wait
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw InstallError("Couldn’t lock Coffee setup (\(code)).")
            }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            Thread.sleep(forTimeInterval:min(remaining,0.1))
        }
        return try body()
    }
}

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
    init() throws {
        try self.init(home: FileManager.default.homeDirectoryForCurrentUser,
                      app: Bundle.main.bundleURL)
    }

    init(home: URL, app: URL, agent: (any CoffeeAgent)? = nil, updates: (any CoffeeAgent)? = nil, legacy: (any CoffeeAgent)? = nil) throws {
        self.home = home
        let contents = app.appendingPathComponent("Contents")
        let info = try PropertyListSerialization.propertyList(from:Data(contentsOf:contents.appendingPathComponent("Info.plist")), format:nil)
        guard let dict = info as? [String:Any],
              dict["CFBundleIdentifier"] as? String == "com.ahmadtawakol.switchblade-coffee.installer",
              let version = dict["CFBundleShortVersionString"] as? String else { throw ReleaseFeed.Failure.version }
        core = try CoffeeInstaller(home:home, contents:contents, version:version,
            switchblade:URL(fileURLWithPath:"/Applications/Switchblade.app/Contents/MacOS/switchblade"), agent:agent)
        updater = try UpdateStore(home:home, service:updates, legacy:legacy)
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        guard let result = try SetupLock.perform(home:home, wait:0, body) else {
            throw InstallError("Another Coffee installation is in progress. Please retry shortly.")
        }
        return result
    }

    // The command line can add options to a fresh GitHub installation only.
    // Recheck under the same lock as the install so a second request cannot
    // silently replace the first user's choices, even if it passed preflight.
    private func requireFreshBasic() throws {
        let fm = FileManager.default
        let basic = core.contents.appendingPathComponent("Resources/basic")
        let existing = [core.helper, core.plist, updater.app, updater.legacyPlist, updater.worker, updater.plist,
                        core.target.appendingPathComponent(CoffeeInstaller.marker)] +
            ["local.key", "port", "schedule.json", "menu-enabled"].map { core.folder.appendingPathComponent($0) }
        guard basicInstalled, !existing.contains(where: { fm.fileExists(atPath:$0.path) }),
              !updatesEnabled, try !core.service.loaded(), try !updater.service.loaded(), try !updater.legacy.loaded() else {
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
            try installComponents(helper:helper, updates:updates)
            if firstSetupOnly {
                guard helperInstalled == helper, basicInstalled == !helper, updatesEnabled == updates,
                      try core.service.loaded() == helper, try updater.service.loaded() == (updates && !helper) else {
                    throw InstallError("Couldn’t confirm Coffee’s login items. Check Coffee Installer and Login Items & Extensions.")
                }
            }
        }
    }

    func removeAll() throws {
        try withLock {
            try updater.configure(source:core.contents.deletingLastPathComponent(),helper:false,updates:false) {
                try core.remove()
            }
        }
    }

    // Caller holds the setup lock. Start or retire scheduled jobs in the
    // same transaction as the helper and paired plugin.
    func installComponents(helper: Bool, updates: Bool) throws {
        try updater.configure(source:core.contents.deletingLastPathComponent(), helper:helper, updates:updates) {
            try core.install(withHelper:helper)
        }
    }
}

enum UpdateRunner {
    static func due(_ store: UpdateStore, now: Date) -> Bool {
        if let raw = try? String(contentsOf:store.lastCheck,encoding:.utf8),
           let stamp = Double(raw), stamp.isFinite {
            let elapsed = now.timeIntervalSince1970 - stamp
            if elapsed >= 0 && elapsed < 86_400 { return false }
        }
        return true
    }

    static func success(_ store: UpdateStore, at date: Date) throws {
        try Data(String(date.timeIntervalSince1970).utf8).write(to:store.lastCheck,options:.atomic)
    }

    static func plugin(home: URL) -> URL {
        home.appendingPathComponent(".config/switchblade/extensions/coffee", isDirectory:true)
    }

    static func version(of target: URL) throws -> ReleaseFeed.Version {
        let manifest = try String(contentsOf:target.appendingPathComponent("switchblade.toml"),encoding:.utf8)
        guard let line = manifest.split(separator:"\n").first(where:{ $0.hasPrefix("version = \"") }),
              let field = line.split(separator:"\"").dropFirst().first,
              let text = field.split(separator:"+").first else { throw ReleaseFeed.Failure.version }
        return try ReleaseFeed.Version(String(text))
    }

    // Installers through 1.7.1 copied a replacement app into the job folder
    // themselves. Let that last invocation migrate Basic without booting out
    // its own process. The replacement job cleans up after this lock releases.
    static func run() -> Int32 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return scheduled(home:home) {
            let plan = try SetupPlan(home:home, app:Bundle.main.bundleURL)
            let store = plan.updater
            guard Bundle.main.bundleURL.standardizedFileURL.path == store.app.standardizedFileURL.path,
                  store.legacyEnabled, try store.legacy.loaded() else { return }
            guard !store.helperEnabled, !store.basicEnabled, plan.basicInstalled, !plan.helperInstalled,
                  try version(of:plan.core.target).text == plan.version else { return }
            try store.configure(source:store.app, helper:false, updates:true, retiringLegacy:false) {}
        }
    }

    // Called from Coffee Helper only, after it has begun serving health
    // requests. Older auto-updaters hold the lock until the new helper is ready.
    static func prepareHelper(home: URL, store: UpdateStore, executable: URL,
                              version expected: String) throws -> Bool {
        let fm = FileManager.default
        let target = plugin(home:home)
        let folder = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffee")
        guard executable.standardizedFileURL.path == folder.appendingPathComponent("CoffeeHelper").standardizedFileURL.path,
              !CoffeeInstaller.isBasic(target),
              (try? Data(contentsOf:target.appendingPathComponent(CoffeeInstaller.marker))) == Data(CoffeeInstaller.label.utf8),
              fm.fileExists(atPath:target.appendingPathComponent("plugin.wasm").path),
              try version(of:target).text == expected else { return false }
        if store.helperEnabled {
            if store.legacyEnabled { try store.retireLegacy() }
            return true
        }
        guard !store.basicEnabled, store.legacyEnabled, try store.legacy.loaded() else { return false }
        let team = try ReleaseFeed.signingTeam(executable, helper:true, team:nil)
        try ReleaseFeed.verifySignatures(of:store.app, matching:team)
        guard try ReleaseFeed.Build(app:store.app).version.text == expected else { return false }
        try store.configure(source:store.app, helper:true, updates:true) {}
        return store.helperEnabled
    }

    // Basic users who opted into updates have no resident process. Their
    // scheduled executable runs only this branch, before any helper starts.
    static func runBasic(executable: URL, installed: ReleaseFeed.Build) -> Int32 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return scheduled(home:home) {
            let store = try UpdateStore(home:home)
            guard executable.standardizedFileURL.path == store.worker.standardizedFileURL.path,
                  store.basicEnabled, try store.service.loaded() else { return }
            if store.legacyEnabled { try store.retireLegacy() }
            try checkBasic(home:home, store:store, installed:installed) { folder in
                let team = try ReleaseFeed.signingTeam(executable,helper:true,team:nil)
                guard let offer = try ReleaseFeed.offer(after:installed.version) else { return nil }
                return try ReleaseFeed.download(offer,installed:installed,team:team,staging:folder)
            }
        }
    }

    static func checkBasic(home: URL, store: UpdateStore, installed: ReleaseFeed.Build,
                           now: Date = Date(), agent: (any CoffeeAgent)? = nil,
                           fetch: (URL) throws -> URL?) throws {
        let target = plugin(home:home)
        guard store.basicEnabled, due(store, now:now), CoffeeInstaller.isBasic(target),
              try store.service.loaded(),
              try version(of:target) == installed.version else { return }
        let fm = FileManager.default
        let staging = store.directory.appendingPathComponent(".download-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:staging,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:staging) }
        if let candidate = try fetch(staging) {
            let next = try SetupPlan(home:home,app:candidate,agent:agent,updates:store.service,legacy:store.legacy)
            guard next.updater.basicEnabled, next.basicInstalled, !next.helperInstalled,
                  try !next.core.service.loaded(), try next.updater.service.loaded(),
                  try version(of:target) == installed.version,
                  try installed.accepts(ReleaseFeed.Build(app:candidate), tagged:ReleaseFeed.Version(next.version)) else { return }
            try next.installComponents(helper:false, updates:true)
        }
        try success(store,at:now)
    }

    static func scheduled(home: URL, wait: TimeInterval = 15, _ body: () throws -> Void) -> Int32 {
        let log = Logger(subsystem:UpdateStore.label, category:"automatic-updates")
        do {
            if try SetupLock.perform(home:home, wait:wait, body) == nil {
                log.info("Coffee setup is busy. Deferring until the next scheduled check.")
            }
            return 0
        } catch {
            // launchd normally discards stderr. Keep diagnostics available in
            // Console without logging URLs, user paths or pairing credentials.
            let message: String
            if let failure = error as? ReleaseFeed.Failure {
                message = failure.localizedDescription
            } else if error is InstallError {
                message = "Coffee couldn’t verify or update the local installation. Check the login items in System Settings."
            } else {
                message = "Coffee update failed (error \((error as NSError).code))."
            }
            log.error("\(message, privacy:.public)")
            FileHandle.standardError.write(Data((message + "\n").utf8))
            return 1
        }
    }
}
