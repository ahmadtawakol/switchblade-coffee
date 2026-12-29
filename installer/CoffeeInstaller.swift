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
    var jobLabel = CoffeeInstaller.label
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
        let code = try run(["print", domain + "/" + jobLabel])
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
    static let basicHeader = "# Coffee for Switchblade | Basic | v1"
    var helperInstalled: Bool {
        fm.fileExists(atPath:helper.path) && fm.fileExists(atPath:plist.path)
    }
    var basicInstalled: Bool { Self.isBasic(target) }
    var installed: Bool {
        basicInstalled || fm.fileExists(atPath: helper.path) || fm.fileExists(atPath: plist.path)
            || fm.fileExists(atPath: target.appendingPathComponent(Self.marker).path)
    }

    // Switchblade's GitHub installer creates just these two files. Never
    // replace a different plugin merely because it picked the same slug.
    static func isBasic(_ dir: URL) -> Bool {
        let fm = FileManager.default
        let config = dir.appendingPathComponent("switchblade.toml")
        let wasm = dir.appendingPathComponent("plugin.wasm")
        guard let names = try? fm.contentsOfDirectory(atPath:dir.path),
              Set(names).isSubset(of:["switchblade.toml", "plugin.wasm", ".DS_Store", Self.marker]),
              [dir,config,wasm].allSatisfy({ (try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false }),
              let size = try? config.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 262144,
              let source = try? String(contentsOf:config,encoding:.utf8),
              source.hasPrefix(Self.basicHeader + "\n"), source.contains("slug = \"coffee\""),
              source.contains("wasm = \"plugin.wasm\""), fm.fileExists(atPath:wasm.path) else { return false }
        return true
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
                      (try? Data(contentsOf: marker)) == Data(Self.label.utf8)
                      || (dir == target && !fm.fileExists(atPath:marker.path) && basicInstalled)
                else { throw conflict(dir) }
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

    func existingPair() throws -> LocalPair? {
        let key = folder.appendingPathComponent("local.key")
        let port = folder.appendingPathComponent("port")
        if !fm.fileExists(atPath: key.path) && !fm.fileExists(atPath: port.path) { return nil }
        return try LocalPair(port: String(contentsOf: port, encoding: .utf8),
                             key: String(contentsOf: key, encoding: .utf8))
    }

    func verifyIdle(deferActive: Bool = false) throws -> Bool {
        guard try service.loaded() else { return false }
        guard fm.fileExists(atPath: plist.path), let pair = try existingPair() else { throw conflict(plist) }
        guard let active = try? pair.managed() else {
            throw InstallError("Couldn’t verify the current session. Coffee was left running. Try again once it responds.")
        }
        if active && deferActive { return false }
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

    private func prepare(_ pair: LocalPair?) throws -> [Item] {
        guard fm.isExecutableFile(atPath: switchblade.path) else {
            throw InstallError("Move Switchblade to the Applications folder, then try again.")
        }
        let plugin = contents.appendingPathComponent(pair == nil ? "Resources/basic" : "Resources/plugin")
        let template = contents.appendingPathComponent("Helpers/CoffeeHelper")
        if pair != nil && (!fm.isExecutableFile(atPath:template.path) || isLink(template)) {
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
        let module = try Data(contentsOf: plugin.appendingPathComponent("plugin.wasm"))
        let config = try Data(contentsOf: plugin.appendingPathComponent("switchblade.toml"))
        let expectedVersion = pair == nil ? version : version + "+off"
        guard module.starts(with: [0,97,115,109,1,0,0,0]),
              config.range(of: Data("slug = \"coffee\"".utf8)) != nil,
              config.range(of: Data("version = \"\(expectedVersion)\"".utf8)) != nil else {
            throw InstallError("The plugin version and installer don’t match.")
        }
        let wasm: Data
        let manifest: Data
        if let pair {
            let origin = "127.0.0.1:" + pair.port
            wasm = try personalize(personalize(module, slot, pair.key), endpoint, origin)
            manifest = try personalize(config, endpoint, origin)
        } else {
            guard Self.isBasic(plugin), config.range(of:Data(endpoint.utf8)) == nil else {
                throw InstallError("This copy is missing the basic Coffee plugin.")
            }
            wasm = module
            manifest = config
        }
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
        guard let pair else {
            return [
                Item(url: target.appendingPathComponent("plugin.wasm"), data: wasm),
                Item(url: target.appendingPathComponent("switchblade.toml"), data: manifest)
            ]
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

    func check() throws { _ = try prepare(nil); _ = try prepare(.fresh()) }

    private func startAndWait(_ pair: LocalPair, restoring: Bool = false) throws {
        try service.start()
        let limit = ProcessInfo.processInfo.systemUptime + 9
        repeat {
            if let status = try? pair.health() {
                guard restoring || status.version == version else {
                    throw InstallError("The helper did not start the expected version.")
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.15)
        } while ProcessInfo.processInfo.systemUptime < limit
        throw InstallError("Coffee didn’t respond. Check System Settings → General → Login Items & Extensions.")
    }

    func install(withHelper: Bool = true) throws {
        try protect()
        _ = try verifyIdle()
        let pair: LocalPair? = withHelper ? try (existingPair() ?? LocalPair.fresh()) : nil
        let items = try prepare(pair)
        try protect()
        let running = try verifyIdle()
        let obsolete: [URL] = withHelper ? [] : [
            helper, plist, folder.appendingPathComponent("port"), folder.appendingPathComponent("local.key"),
            folder.appendingPathComponent("menu-enabled"), target.appendingPathComponent(Self.marker)
        ]
        let changes = items + obsolete.map { Item(url:$0,data:Data()) }
        let backups = try changes.map { try $0.backup() }
        let directories = withHelper ? [folder, target, plist.deletingLastPathComponent()] : [target]
        let fresh = [folder, target].filter { !fm.fileExists(atPath: $0.path) }
        let previousPair = running ? try existingPair() : nil
        if let previousPair {
            // Hold off scheduled or manual starts between the idle check and bootout.
            try previousPair.reserveIdle()
            try service.stop()
        }
        do {
            for directory in directories {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            for item in items { try item.save() }
            for url in obsolete where fm.fileExists(atPath:url.path) { try fm.removeItem(at:url) }
            if let pair { try startAndWait(pair) }
        } catch {
            let original = error
            do {
                if try service.loaded() { try service.stop() }
                for (item, previous) in zip(changes, backups) {
                    if let previous { try previous.save() }
                    else if fm.fileExists(atPath: item.url.path) { try fm.removeItem(at: item.url) }
                }
                for dir in fresh where fm.fileExists(atPath: dir.path) {
                    let files = try fm.contentsOfDirectory(atPath: dir.path)
                    if files.isEmpty { try fm.removeItem(at: dir) }
                    else { try Item(url:dir.appendingPathComponent(Self.marker), data:Data(Self.label.utf8)).save() }
                }
                if let previousPair { try startAndWait(previousPair, restoring:true) }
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
