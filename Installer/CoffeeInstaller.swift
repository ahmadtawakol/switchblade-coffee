import Darwin
import Foundation

struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

protocol CoffeeAgent: Sendable {
    func loaded() throws -> Bool
    func start() throws
    func stop() throws
}

struct LoginAgent: CoffeeAgent {
    let plist: URL
    private var domain: String { "gui/\(getuid())" }

    private func run(_ args: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = args
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }

    func loaded() throws -> Bool {
        let code = try run(["print", domain + "/" + CoffeeInstaller.label])
        switch code {
        case 0: return true
        case 113: return false
        default: throw InstallError("Couldn’t check the login item (launchctl \(code)). Sign in to your Mac and try again.")
        }
    }

    func start() throws {
        if try run(["bootstrap", domain, plist.path]) != 0 {
            throw InstallError("Couldn’t load the helper. Check System Settings → General → Login Items & Extensions.")
        }
    }

    func stop() throws {
        if try run(["bootout", domain, plist.path]) != 0 {
            throw InstallError("Couldn’t unload the Coffee login item. Close Coffee and try again.")
        }
        for _ in 0..<40 {
            if try !loaded() { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw InstallError("The Coffee helper is still shutting down. Try again in a moment.")
    }
}

struct CoffeeInstaller: Sendable {
    static let label = "local.switchblade.coffee"
    static let marker = ".switchblade-coffee"
    let version: String
    let folder: URL
    let target: URL
    let plist: URL
    let contents: URL
    let switchblade: URL
    let service: any CoffeeAgent
    private var fm: FileManager { .default }
    var helper: URL { folder.appendingPathComponent("CoffeeHelper") }
    var installed: Bool {
        fm.fileExists(atPath: helper.path) || fm.fileExists(atPath: plist.path)
            || fm.fileExists(atPath: target.appendingPathComponent(Self.marker).path)
    }

    init() throws {
        try self.init(home: FileManager.default.homeDirectoryForCurrentUser,
                      contents: Bundle.main.bundleURL.appendingPathComponent("Contents"),
                      version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                      switchblade: URL(fileURLWithPath: "/Applications/Switchblade.app/Contents/MacOS/switchblade"))
    }

    init(home: URL, contents: URL, version: String, switchblade: URL, agent: (any CoffeeAgent)? = nil) throws {
        guard geteuid() != 0 else { throw InstallError("Open Coffee Installer as your normal user.") }
        guard !version.isEmpty else { throw InstallError("This copy of Coffee Installer is incomplete.") }
        self.version = version
        self.contents = contents
        self.switchblade = switchblade
        folder = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffee")
        target = home.appendingPathComponent(".config/switchblade/extensions/coffee")
        plist = home.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist")
        service = agent ?? LoginAgent(plist: plist)
        try protect()
    }

    // Do not claim an existing directory, service or link that isn't ours.
    private func protect() throws {
        for dir in [folder, target] {
            let marker = dir.appendingPathComponent(Self.marker)
            guard !isLink(dir), !isLink(marker) else { throw conflict(dir) }
            if fm.fileExists(atPath: dir.path) {
                let info = try fm.attributesOfItem(atPath: dir.path)
                guard info[.type] as? FileAttributeType == .typeDirectory,
                      (info[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                      (try? Data(contentsOf: marker)) == Data(Self.label.utf8) else { throw conflict(dir) }
                let reserved: Set<String> = [Self.marker, "plugin.wasm", "switchblade.toml", "CoffeeHelper",
                                             "local.key", "port", "menu-enabled", "helper.log", "schedule.json"]
                for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                    if isLink(file) { throw conflict(file) }
                    if reserved.contains(file.lastPathComponent) {
                        let attrs = try fm.attributesOfItem(atPath: file.path)
                        guard attrs[.type] as? FileAttributeType == .typeRegular,
                              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
                        else { throw conflict(file) }
                    }
                }
            }
        }
        if isLink(plist) { throw conflict(plist) }
        if fm.fileExists(atPath: plist.path) {
            let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
            guard let old = object as? [String:Any], old["Label"] as? String == Self.label,
                  old["ProgramArguments"] as? [String] == [helper.path] else { throw conflict(plist) }
        }
    }

    private func conflict(_ url: URL) -> InstallError {
        InstallError("Coffee can’t safely replace an existing item at \(url.path). Nothing was changed.")
    }

    private func isLink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private func existingPair() throws -> LocalPair? {
        let key = folder.appendingPathComponent("local.key")
        let port = folder.appendingPathComponent("port")
        if !fm.fileExists(atPath: key.path) && !fm.fileExists(atPath: port.path) { return nil }
        return try LocalPair(port: String(contentsOf: port, encoding: .utf8),
                             key: String(contentsOf: key, encoding: .utf8))
    }

    private func verifyIdle() throws -> Bool {
        guard try service.loaded() else { return false }
        guard fm.fileExists(atPath: plist.path), let pair = try existingPair() else { throw conflict(plist) }
        guard let active = try? pair.managed() else {
            throw InstallError("Couldn’t verify the current session. Coffee was left running. Try again once it responds.")
        }
        if active { throw InstallError("End your active Coffee session in Switchblade before updating.") }
        return true
    }

    private struct Item {
        let url: URL
        let data: Data
        var mode: Int = 0o600

        func save() throws {
            let fm = FileManager.default
            let stage = url.deletingLastPathComponent().appendingPathComponent(".coffee-" + UUID().uuidString)
            defer { try? fm.removeItem(at: stage) }
            try data.write(to: stage, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: stage.path)
            guard rename(stage.path, url.path) == 0 else { throw InstallError("Couldn’t write \(url.lastPathComponent).") }
        }

        func backup() throws -> Item? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let bits = info[.posixPermissions] as? NSNumber else { throw InstallError("Unexpected file at \(url.path).") }
            return Item(url: url, data: try Data(contentsOf: url), mode: bits.intValue)
        }
    }

    private func prepare(_ pair: LocalPair) throws -> [Item] {
        guard fm.isExecutableFile(atPath: switchblade.path) else {
            throw InstallError("Move Switchblade to the Applications folder, then try again.")
        }
        let plugin = contents.appendingPathComponent("Resources/plugin")
        let template = contents.appendingPathComponent("Helpers/CoffeeHelper")
        guard fm.isExecutableFile(atPath: template.path), !isLink(template) else {
            throw InstallError("This installer is missing its helper. Download a fresh copy.")
        }
        func personalize(_ input: Data, _ before: String, _ after: String) throws -> Data {
            let token = Data(before.utf8)
            guard token.count == after.utf8.count, let range = input.range(of: token),
                  input.range(of: token, in: range.upperBound..<input.endIndex) == nil else {
                throw InstallError("The bundled plugin is incomplete or already configured. Download a fresh installer.")
            }
            var result = input
            result.replaceSubrange(range, with: after.utf8)
            return result
        }
        let slot = "COFFEE_LOCAL_KEY_" + String(repeating: "X", count: 47)
        let endpoint = "127.0.0.1:56631"
        let origin = "127.0.0.1:" + pair.port
        let module = try Data(contentsOf: plugin.appendingPathComponent("plugin.wasm"))
        let config = try Data(contentsOf: plugin.appendingPathComponent("switchblade.toml"))
        guard module.starts(with: [0,97,115,109,1,0,0,0]),
              config.range(of: Data("slug = \"coffee\"".utf8)) != nil,
              config.range(of: Data("version = \"\(version)+off\"".utf8)) != nil else {
            throw InstallError("The plugin version and installer don’t match.")
        }
        let wasm = try personalize(personalize(module, slot, pair.key), endpoint, origin)
        let manifest = try personalize(config, endpoint, origin)
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = staging.appendingPathComponent("coffee")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: bundle, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Item(url: bundle.appendingPathComponent("plugin.wasm"), data: wasm).save()
        try Item(url: bundle.appendingPathComponent("switchblade.toml"), data: manifest).save()
        let validation = Process()
        validation.executableURL = switchblade
        validation.arguments = ["ext", "validate", bundle.path]
        validation.standardOutput = FileHandle.nullDevice
        validation.standardError = FileHandle.nullDevice
        try validation.run()
        validation.waitUntilExit()
        guard validation.terminationStatus == 0 else {
            throw InstallError("Switchblade didn’t accept the plugin. Check your Switchblade version.")
        }
        let settings: [String: Any] = [
            "Label":Self.label, "ProgramArguments":[helper.path],
            "RunAtLoad":true, "KeepAlive":true, "ThrottleInterval":10, "Umask":0o077,
            "LimitLoadToSessionType":"Aqua", "StandardErrorPath":folder.appendingPathComponent("helper.log").path
        ]
        let agentData = try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
        return [
            Item(url: folder.appendingPathComponent(Self.marker), data: Data(Self.label.utf8)),
            Item(url: target.appendingPathComponent(Self.marker), data: Data(Self.label.utf8)),
            Item(url: folder.appendingPathComponent("port"), data: Data(pair.port.utf8)),
            Item(url: folder.appendingPathComponent("local.key"), data: Data(pair.key.utf8)),
            Item(url: helper, data: try Data(contentsOf: template), mode: 0o700),
            Item(url: target.appendingPathComponent("plugin.wasm"), data: wasm),
            Item(url: target.appendingPathComponent("switchblade.toml"), data: manifest),
            Item(url: plist, data: agentData)
        ]
    }

    func check() throws { _ = try prepare(.fresh()) }

    private func startAndWait(_ pair: LocalPair) throws {
        try service.start()
        let limit = ProcessInfo.processInfo.systemUptime + 9
        repeat {
            if (try? pair.managed()) != nil { return }
            Thread.sleep(forTimeInterval: 0.15)
        } while ProcessInfo.processInfo.systemUptime < limit
        throw InstallError("Coffee didn’t respond. Check System Settings → General → Login Items & Extensions.")
    }

    func install() throws {
        try protect()
        _ = try verifyIdle()
        let pair = try existingPair() ?? LocalPair.fresh()
        let items = try prepare(pair)
        try protect()
        let running = try verifyIdle()
        let backups = try items.map { try $0.backup() }
        let directories = [folder, target, plist.deletingLastPathComponent()]
        let fresh = [folder, target].filter { !fm.fileExists(atPath: $0.path) }
        if running { try service.stop() }
        do {
            for directory in directories {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            for item in items { try item.save() }
            try startAndWait(pair)
        } catch {
            let original = error
            do {
                if try service.loaded() { try service.stop() }
                for (item, previous) in zip(items, backups) {
                    if let previous { try previous.save() }
                    else if fm.fileExists(atPath: item.url.path) { try fm.removeItem(at: item.url) }
                }
                for dir in fresh where fm.fileExists(atPath: dir.path) {
                    let files = try fm.contentsOfDirectory(atPath: dir.path)
                    if files.isEmpty { try fm.removeItem(at: dir) }
                    else { try Item(url:dir.appendingPathComponent(Self.marker), data:Data(Self.label.utf8)).save() }
                }
                if running { try startAndWait(pair) }
            } catch {
                throw InstallError("Couldn’t finish restoring Coffee. \(error.localizedDescription) Original error: \(original.localizedDescription)")
            }
            throw original
        }
    }

    func remove() throws {
        try protect()
        if try service.loaded() {
            guard fm.fileExists(atPath: plist.path) else { throw conflict(plist) }
            try service.stop()
        }
        if fm.fileExists(atPath: plist.path) { try fm.removeItem(at: plist) }
        for (dir, names) in [(target, ["plugin.wasm", "switchblade.toml"]),
                              (folder, ["CoffeeHelper", "local.key", "port", "menu-enabled", "helper.log"])] {
            guard fm.fileExists(atPath: dir.path) else { continue }
            for name in names {
                let url = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            }
            let remaining = try fm.contentsOfDirectory(atPath: dir.path)
            if remaining.allSatisfy({ $0 == Self.marker }) { try fm.removeItem(at: dir) }
        }
    }
}
