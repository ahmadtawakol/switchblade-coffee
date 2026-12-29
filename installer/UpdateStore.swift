import Darwin
import Foundation

/// Full installs use the running helper. Only Basic needs a scheduled job.
/// All transitions run inside the caller's setup lock.
struct UpdateStore: Sendable {
    static let label = "local.switchblade.coffee.updates"
    static let basicLabel = "local.switchblade.coffee.basic-updates"
    let directory, lastCheck, app, worker, plist, legacyPlist: URL
    let service, legacy: any CoffeeAgent
    private let marker, owner: URL
    private var fm: FileManager { .default }
    private var arguments: [String] { [worker.path, "--basic-updates"] }
    private var legacyArguments: [String] { [app.appendingPathComponent("Contents/MacOS/CoffeeInstaller").path, "--check-for-updates"] }
    private var mode: String? { try? String(contentsOf:owner, encoding:.utf8) }
    var helperEnabled: Bool { mode == "helper" }
    var basicEnabled: Bool { mode == "basic" && exists(plist) && fm.isExecutableFile(atPath:worker.path) }
    var legacyEnabled: Bool { exists(legacyPlist) && fm.isExecutableFile(atPath:legacyArguments[0]) }
    var enabled: Bool { helperEnabled || basicEnabled || legacyEnabled }

    // An injected test service must never fall through to the user's launchd.
    private struct Inactive: CoffeeAgent {
        func loaded() -> Bool { false }
        func start() throws { throw InstallError("No legacy service configured.") }
        func stop() {}
    }

    init(home: URL, service: (any CoffeeAgent)? = nil, legacy: (any CoffeeAgent)? = nil) throws {
        directory = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffeeUpdates")
        marker = directory.appendingPathComponent(".coffee-updater")
        owner = directory.appendingPathComponent("owner")
        lastCheck = directory.appendingPathComponent("last-check")
        app = directory.appendingPathComponent("Coffee Installer.app", isDirectory:true)
        worker = directory.appendingPathComponent("CoffeeUpdater")
        plist = home.appendingPathComponent("Library/LaunchAgents/\(Self.basicLabel).plist")
        legacyPlist = home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
        self.service = service ?? LoginAgent(plist:plist, jobLabel:Self.basicLabel)
        if let legacy { self.legacy = legacy }
        else if service != nil { self.legacy = Inactive() }
        else { self.legacy = LoginAgent(plist:legacyPlist, jobLabel:Self.label) }
        try protect()
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath:url.path) }

    private func protect() throws {
        let conflict = InstallError("Coffee can’t safely replace the existing update files. Check the installation before continuing.")
        for url in [directory,app,worker,owner,marker,plist,legacyPlist,lastCheck] {
            var st = stat()
            if lstat(url.path,&st) == 0 {
                guard st.st_uid == getuid(), st.st_mode & S_IFMT == ((url == directory || url == app) ? S_IFDIR : S_IFREG)
                else { throw conflict }
            } else if errno != ENOENT { throw conflict }
        }
        if exists(directory) {
            guard (try? Data(contentsOf:marker)) == Data(Self.label.utf8) else { throw conflict }
        }
        if exists(owner), mode != "helper" && mode != "basic" { throw conflict }
        if exists(app) {
            let info = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
            let value = try PropertyListSerialization.propertyList(from:info, format:nil)
            guard (value as? [String:Any])?["CFBundleIdentifier"] as? String == "com.ahmadtawakol.switchblade-coffee.installer"
            else { throw conflict }
        }
        for (file,label,args) in [(plist,Self.basicLabel,arguments),(legacyPlist,Self.label,legacyArguments)] where exists(file) {
            let value = try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil)
            guard let settings = value as? [String:Any], settings["Label"] as? String == label,
                  settings["ProgramArguments"] as? [String] == args else { throw conflict }
        }
    }

    private func ensureDirectory() throws {
        if exists(directory) { return }
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        do { try Data(Self.label.utf8).write(to:marker,options:.withoutOverwriting) }
        catch { _ = rmdir(directory.path); throw error }
    }

    private func prune() {
        guard let names = try? fm.contentsOfDirectory(atPath:directory.path), names == [marker.lastPathComponent] else { return }
        // Never recursively delete an update directory containing unknown entries.
        if unlink(marker.path) == 0 && rmdir(directory.path) != 0 {
            try? Data(Self.label.utf8).write(to:marker,options:.withoutOverwriting)
        }
    }

    func configure(source: URL, helper: Bool, updates: Bool, retiringLegacy: Bool = true,
                   apply: () throws -> Void) throws {
        try transition { change in
            if updates { try ensureDirectory() }
            if updates && !helper {
                let binary = source.appendingPathComponent("Contents/Helpers/CoffeeHelper")
                let info = try binary.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                guard fm.isExecutableFile(atPath:binary.path), info.isRegularFile == true, info.isSymbolicLink == false else {
                    throw InstallError("This installer is missing its Basic update worker.")
                }
                let loaded = try service.loaded()
                guard !loaded || exists(plist) else { throw InstallError("An unrelated login item is using Coffee’s Basic update label.") }
                guard loaded || !exists(plist) else { throw InstallError("The Basic updater is disabled in Login Items.") }
                try change.replace(worker, with:Data(contentsOf:binary), mode:0o700)
                if !exists(plist) {
                    try fm.createDirectory(at:plist.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    let job: [String:Any] = ["Label":Self.basicLabel, "ProgramArguments":arguments,
                        "StartInterval":3600, "ProcessType":"Background", "LimitLoadToSessionType":"Aqua",
                        "Umask":0o077, "RunAtLoad":true]
                    try change.replace(plist, with:PropertyListSerialization.data(fromPropertyList:job,format:.xml,options:0))
                }
                if !loaded { try change.start(service) }
            } else {
                try change.retire(service, plist:plist, executable:worker)
            }
            try change.replace(owner, with:updates ? Data((helper ? "helper" : "basic").utf8) : nil)
            if !updates { try change.replace(lastCheck, with:nil) }
            if retiringLegacy {
                try change.retire(legacy, plist:legacyPlist, executable:app)
            } else {
                guard updates, legacyEnabled, try legacy.loaded() else {
                    throw InstallError("The legacy updater is no longer enabled.")
                }
            }
            guard helperEnabled == (updates && helper), basicEnabled == (updates && !helper) else {
                throw InstallError("Couldn’t confirm Coffee’s automatic update settings.")
            }
            // Keep backups until the paired plugin and helper pass their own checks.
            try apply()
        }
    }

    func retireLegacy() throws {
        try transition { try $0.retire(legacy, plist:legacyPlist, executable:app) }
    }

    func disable() throws {
        try configure(source:app, helper:false, updates:false) {}
    }

    private func transition(_ body: (Change) throws -> Void) throws {
        try protect()
        let change = Change()
        do { try body(change) }
        catch {
            var failed = false
            for undo in change.undo.reversed() {
                do { try undo() } catch { failed = true }
            }
            if failed { throw InstallError("Couldn’t fully restore Coffee’s updater. Reopen Coffee Installer to repair it.") }
            change.clean()
            prune()
            throw error
        }
        change.clean()
        prune()
    }

    /// Swap files beside their destinations so a running Basic worker can
    /// replace its executable without unloading its own launch job. Reverse
    /// operations in order, restoring files before restarting previous jobs.
    private final class Change {
        var undo: [() throws -> Void] = []
        private var backups: [URL] = []
        private let fm = FileManager.default

        func replace(_ url: URL, with data: Data?, mode: Int = 0o600) throws {
            let hadFile = fm.fileExists(atPath:url.path)
            guard data != nil || hadFile else { return }
            let spare = url.deletingLastPathComponent().appendingPathComponent(".coffee-" + UUID().uuidString)
            if let data {
                try data.write(to:spare,options:.withoutOverwriting)
                backups.append(spare)
                try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:spare.path)
            }
            let from = data == nil ? url : spare
            let to = data == nil ? spare : url
            let flags = UInt32(data != nil && hadFile ? RENAME_SWAP : RENAME_EXCL)
            guard renamex_np(from.path,to.path,flags) == 0 else { throw InstallError("Couldn’t update Coffee’s files.") }
            if data == nil { backups.append(spare) }
            undo.append {
                guard renamex_np(to.path,from.path,flags) == 0 else { throw InstallError("Couldn’t restore Coffee’s files.") }
            }
        }

        func start(_ service: any CoffeeAgent) throws {
            undo.append { if try service.loaded() { try service.stop() } }
            try service.start()
            guard try service.loaded() else { throw InstallError("Couldn’t start Coffee’s Basic updater.") }
        }

        func retire(_ service: any CoffeeAgent, plist: URL, executable: URL) throws {
            if fm.fileExists(atPath:plist.path), try service.loaded() {
                undo.append { if try !service.loaded() { try service.start() } }
                try service.stop()
                guard try !service.loaded() else { throw InstallError("Couldn’t stop Coffee’s previous updater.") }
            }
            try replace(plist,with:nil)
            try replace(executable,with:nil)
        }

        func clean() { for file in backups { try? fm.removeItem(at:file) } }
    }
}
