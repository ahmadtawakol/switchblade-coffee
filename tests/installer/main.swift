import Foundation
import Darwin

// Launch the packaged helper under a fresh test home. No call to launchctl,
// no real login item, no user's existing plugin files or machine preferences.
final class TestAgent: CoffeeAgent, @unchecked Sendable {
    let home: URL
    var process: Process?
    var starts = 0
    var failNext = false
    init(_ home: URL) { self.home = home }
    func loaded() throws -> Bool { process?.isRunning == true }
    func start() throws {
        precondition(process == nil)
        if failNext { failNext = false; throw InstallError("Injected startup error") }
        let child = Process()
        child.environment = ["HOME":home.path, "CFFIXED_USER_HOME":home.path, "PATH":"/no-tools",
                             "DEVELOPER_DIR":"/no-developer-tools"]
        child.executableURL = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffee/CoffeeHelper")
        child.standardInput = FileHandle.nullDevice
        try child.run()
        process = child
        starts += 1
    }
    func stop() throws {
        guard let process else { return }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        self.process = nil
    }
}

// Never register or execute a scheduled job. The test drives UpdateRunner
// explicitly with a simulated clock and a local release fixture.
final class TestUpdater: CoffeeAgent, @unchecked Sendable {
    var active = false
    var starts = 0
    var stops = 0
    func loaded() -> Bool { active }
    func start() { precondition(!active); active = true; starts += 1 }
    func stop() { precondition(active); active = false; stops += 1 }
}

func requireFailure(_ test: () throws -> Void) {
    do { try test(); fatalError("Unexpected success") } catch { }
}

func runTest() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("Coffee Test " + UUID().uuidString)
    try fm.createDirectory(at: home, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
    let agent = TestAgent(home)
    defer {
        try? agent.stop()
        try? fm.removeItem(at: home)
    }
    let contents = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents")
    let version = "1.8.0"
    let sb = URL(fileURLWithPath: "/Applications/Switchblade.app/Contents/MacOS/switchblade")
    let setup = try CoffeeInstaller(home:home, contents:contents, version:version, switchblade:sb, agent:agent)
    let plugin = setup.target.appendingPathComponent("plugin.wasm")
    let template = try Data(contentsOf:contents.appendingPathComponent("Resources/plugin/plugin.wasm"))
    let original = try Data(contentsOf:contents.appendingPathComponent("Helpers/CoffeeHelper"))
    let keyURL = setup.folder.appendingPathComponent("local.key")
    let portURL = setup.folder.appendingPathComponent("port")
    precondition(!setup.installed)
    try setup.check()
    precondition(!setup.installed && !fm.fileExists(atPath:setup.folder.path))
    try fm.createDirectory(at:setup.target, withIntermediateDirectories:true)
    let foreign = setup.target.appendingPathComponent("existing")
    try Data("unrelated".utf8).write(to:foreign)
    requireFailure { try setup.install() }
    requireFailure { try setup.remove() }
    precondition(fm.fileExists(atPath:foreign.path))
    try fm.removeItem(at:setup.target)
    print("Starting install, prior starts",agent.starts)
    try setup.install()
    precondition(setup.installed && agent.starts == 1)
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf:setup.plist), format:nil) as! [String:Any]
    precondition(plist["ProgramArguments"] as? [String] == [setup.helper.path])
    precondition(plist["KeepAlive"] as? Bool == true && plist["RunAtLoad"] as? Bool == true)
    let installedHelper = try Data(contentsOf:setup.helper)
    precondition(installedHelper == original)
    let key = try String(contentsOf:keyURL, encoding:.utf8)
    let port = try String(contentsOf:portURL,encoding:.utf8)
    let pair = try LocalPair(port:port, key:key)
    let active = try pair.managed()
    precondition(!active)
    let wrong = try LocalPair(port:port, key:key == String(repeating:"0",count:64) ? String(repeating:"1",count:64) : String(repeating:"0",count:64))
    requireFailure { _ = try wrong.managed() }
    requireFailure { _ = try LocalPair(port:"99999",key:key) }
    requireFailure { _ = try LocalPair(port:port,key:"short") }
    let installedWasm = try Data(contentsOf:plugin)
    precondition(installedWasm.count == template.count && installedWasm != template)
    precondition(installedWasm.range(of:Data(key.utf8)) != nil && template.range(of:Data(key.utf8)) == nil)
    let config = try String(contentsOf:setup.target.appendingPathComponent("switchblade.toml"),encoding:.utf8)
    precondition(config.contains("127.0.0.1:" + port))
    for path in [setup.helper,setup.plist,keyURL,portURL,plugin,setup.folder,setup.target] {
        let mode = try fm.attributesOfItem(atPath:path.path)[.posixPermissions] as! NSNumber
        precondition(mode.intValue & 0o077 == 0)
    }
    print("Fresh install, launcher validation, login-item definition, pairing, permissions and real helper passed.")
    let saved = setup.folder.appendingPathComponent("schedule.json")
    let pref = Data(#"{"flags":"di","days":{}}"#.utf8)
    try pref.write(to:saved)
    let symlink = setup.target.appendingPathComponent("bad-link")
    try fm.createSymbolicLink(at:symlink,withDestinationURL:saved)
    requireFailure { try setup.install() }
    try fm.removeItem(at:symlink)
    let unexpectedDir = setup.folder.appendingPathComponent("menu-enabled")
    try fm.createDirectory(at:unexpectedDir,withIntermediateDirectories:false)
    requireFailure { try setup.remove() }
    precondition(agent.process?.isRunning == true)
    try fm.removeItem(at:unexpectedDir)
    let invalid = try CoffeeInstaller(home:home,contents:contents,version:"0.0.0",switchblade:sb,agent:agent)
    requireFailure { try invalid.install() }
    precondition(agent.starts == 1)
    print("Starting install, prior starts",agent.starts)
    try setup.install()
    let after = try pair.managed()
    precondition(agent.starts == 2 && !after)
    agent.failNext = true
    requireFailure { try setup.install() }
    print("Checking rollback")
    let restored = try pair.managed()
    precondition(agent.starts == 3 && !restored)
    let recovered = try Data(contentsOf:plugin)
    precondition(recovered == installedWasm)
    try setup.remove()
    let retained = try Data(contentsOf:saved)
    precondition(!setup.installed && retained == pref && agent.process == nil)
    precondition(!fm.fileExists(atPath:setup.plist.path) && !fm.fileExists(atPath:keyURL.path))
    try setup.remove()
    print("Conflict checks, upgrade, rollback and removal with preserved preferences passed.")
}

// Exercise only the freshly paired helper started by the fixture. Its child
// assertions end with the test process, even if the requested time is longer.
func startFixtureSession(_ plan: SetupPlan, duration: String) throws -> LocalPair {
    let key = try String(contentsOf:plan.core.folder.appendingPathComponent("local.key"), encoding:.utf8)
    let port = try String(contentsOf:plan.core.folder.appendingPathComponent("port"), encoding:.utf8)
    let pair = try LocalPair(port:port,key:key)
    var request = URLRequest(url:URL(string:"http://127.0.0.1:\(port)/for")!)
    request.httpMethod = "POST"
    request.httpBody = Data(duration.utf8)
    request.setValue(key,forHTTPHeaderField:"X-Coffee-Key")
    let finished = DispatchSemaphore(value:0)
    let session = URLSession(configuration:.ephemeral)
    session.dataTask(with:request) { _, response, error in
        precondition(error == nil && (response as? HTTPURLResponse)?.statusCode == 200)
        finished.signal()
    }.resume()
    precondition(finished.wait(timeout:.now() + 3) == .success)
    session.finishTasksAndInvalidate()
    let active = try pair.managed()
    precondition(active)
    return pair
}

func runFirstSetupTest() throws {
    let fm = FileManager.default
    let app = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
    let basic = app.appendingPathComponent("Contents/Resources/basic")
    let manifest = "switchblade.toml", module = "plugin.wasm"

    func command(_ helper: Bool, _ automatic: Bool) throws -> SetupCommand {
        try SetupCommand(arguments:["--setup", "--helper", helper ? "on" : "off",
                                    "--updates", automatic ? "on" : "off"])
    }
    for invalid in [
        [], ["--setup"], ["--helper","on","--updates","off"],
        ["--setup","--helper","on"], ["--setup","--updates","on"],
        ["--setup","--updates","on","--helper","off"],
        ["--setup","--helper","on","--helper","off"],
        ["--setup","--helper","yes","--updates","off"],
        ["--setup","--helper","on","--updates","ON"],
        ["--setup","--helper","off","--updates",""],
        ["--setup","--helper","on","--updates","off","--force"],
        ["--check-for-updates","--helper","on","--updates","off"]
    ] {
        requireFailure { _ = try SetupCommand(arguments:invalid) }
    }

    // Every case gets its own copy of the two public assets and both fake
    // services. No real LaunchAgent registration, scheduled job or download.
    func fixture(basicInstalled: Bool = true,
                 _ exercise: (SetupPlan, TestAgent, TestUpdater) throws -> Void) throws {
        let home = fm.temporaryDirectory.appendingPathComponent("Coffee CLI " + UUID().uuidString)
        try fm.createDirectory(at:home,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let helper = TestAgent(home), updates = TestUpdater()
        defer {
            try? helper.stop()
            try? fm.removeItem(at:home)
        }
        if basicInstalled {
            let target = home.appendingPathComponent(".config/switchblade/extensions/coffee")
            try fm.createDirectory(at:target,withIntermediateDirectories:true)
            for name in [manifest,module] {
                try fm.copyItem(at:basic.appendingPathComponent(name),to:target.appendingPathComponent(name))
            }
        }
        try exercise(SetupPlan(home:home,app:app,agent:helper,updates:updates),helper,updates)
    }
    func verifyBasic(_ plan: SetupPlan) throws {
        let names = try fm.contentsOfDirectory(atPath:plan.core.target.path)
        precondition(Set(names) == Set([manifest,module]))
        for name in names {
            let expected = try Data(contentsOf:basic.appendingPathComponent(name))
            let installed = try Data(contentsOf:plan.core.target.appendingPathComponent(name))
            precondition(installed == expected)
        }
    }

    let both = try command(true,true)
    for enableHelper in [false,true] {
        for automatic in [false,true] {
            try fixture { plan, helper, updates in
                let choice = try command(enableHelper,automatic)
                try choice.apply(to:plan)
                precondition(plan.helperInstalled == enableHelper && plan.basicInstalled == !enableHelper)
                let worker = automatic && !enableHelper
                precondition(plan.updatesEnabled == automatic && updates.active == worker)
                precondition(plan.updater.helperEnabled == (automatic && enableHelper))
                precondition(fm.fileExists(atPath:plan.updater.plist.path) == worker)
                precondition(fm.fileExists(atPath:plan.updater.worker.path) == worker)
                precondition(!fm.fileExists(atPath:plan.updater.app.path))
                precondition(helper.starts == (enableHelper ? 1 : 0) && updates.starts == (worker ? 1 : 0))
                let pid = helper.process?.processIdentifier
                if enableHelper {
                    precondition(helper.process?.isRunning == true)
                } else {
                    try verifyBasic(plan)
                    precondition(!fm.fileExists(atPath:plan.core.plist.path))
                }
                guard enableHelper || automatic else { return }
                requireFailure { try choice.apply(to:plan) }
                // An attempt to add the other option must not undo the first.
                if enableHelper != automatic {
                    requireFailure { try command(!enableHelper,!automatic).apply(to:plan) }
                }
                precondition(helper.process?.processIdentifier == pid && updates.active == worker)
                precondition(helper.starts == (enableHelper ? 1 : 0) && updates.stops == 0)
                if enableHelper && !automatic {
                    let pair = try startFixtureSession(plan,duration:"10s")
                    requireFailure { try command(false,true).apply(to:plan) }
                    let stillActive = try pair.managed()
                    precondition(stillActive && helper.process?.processIdentifier == pid && updates.starts == 0)
                }
            }
        }
    }

    try fixture(basicInstalled:false) { plan, helper, updates in
        requireFailure { try both.apply(to:plan) }
        precondition(!plan.core.installed && helper.starts == 0 && updates.starts == 0)
    }
    for name in [manifest,module] {
        try fixture { plan, helper, updates in
            let path = plan.core.target.appendingPathComponent(name)
            var edited = try Data(contentsOf:path)
            edited.append(contentsOf:name == manifest ? Array("\n# custom\n".utf8) : [0,1,0])
            try edited.write(to:path,options:.atomic)
            requireFailure { try both.apply(to:plan) }
            let after = try Data(contentsOf:path)
            precondition(after == edited && helper.starts == 0 && updates.starts == 0)
        }
    }
    try fixture { plan, helper, updates in
        let extra = plan.core.target.appendingPathComponent("unrelated.txt")
        try Data("keep me".utf8).write(to:extra)
        requireFailure { try both.apply(to:plan) }
        precondition(fm.fileExists(atPath:extra.path) && helper.starts == 0 && updates.starts == 0)
    }
    // Existing job definitions are not fresh installations, even if the
    // user disabled them and neither service is loaded.
    for helperLabel in [false,true] {
        try fixture { plan, helper, updates in
            let plist = helperLabel ? plan.core.plist : plan.updater.plist
            let updater = plan.updater.worker
            let fields: [String:Any] = [
                "Label":helperLabel ? CoffeeInstaller.label : UpdateStore.basicLabel,
                "ProgramArguments":helperLabel ? [plan.core.helper.path] : [updater.path,"--basic-updates"]
            ]
            let original = try PropertyListSerialization.data(fromPropertyList:fields,format:.xml,options:0)
            try fm.createDirectory(at:plist.deletingLastPathComponent(),withIntermediateDirectories:true)
            try original.write(to:plist)
            requireFailure { try both.apply(to:plan) }
            let after = try Data(contentsOf:plist)
            precondition(after == original && helper.starts == 0 && updates.starts == 0)
            try verifyBasic(plan)
        }
    }
    // A pre-existing loaded job must never be adopted, even with no plist.
    for helperLabel in [false,true] {
        try fixture { plan, _, updates in
            let existing = TestUpdater()
            existing.active = true
            let occupied = try SetupPlan(home:plan.home, app:app,
                                         agent:helperLabel ? existing : TestUpdater(),
                                         updates:helperLabel ? updates : existing)
            requireFailure { try both.apply(to:occupied) }
            precondition(existing.active && existing.stops == 0 && existing.starts == 0)
            try verifyBasic(plan)
        }
    }
    try fixture { plan, helper, updates in
        helper.failNext = true
        requireFailure { try both.apply(to:plan) }
        precondition(!helper.failNext && helper.process == nil && !updates.active)
        precondition(!plan.helperInstalled && !plan.updatesEnabled)
        for file in [plan.core.plist,plan.core.helper,plan.updater.plist,plan.updater.app,
                     plan.core.folder.appendingPathComponent("local.key"),plan.core.folder.appendingPathComponent("port")] {
            precondition(!fm.fileExists(atPath:file.path))
        }
        try verifyBasic(plan)
    }
    print("First setup arguments, all four choices, existing jobs, active sessions, conflicts and rollback passed.")
}

func runPlanTest() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("Coffee Plan " + UUID().uuidString)
    try fm.createDirectory(at:home, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
    let helper = TestAgent(home)
    let updates = TestUpdater(), legacy = TestUpdater()
    defer {
        try? helper.stop()
        try? fm.removeItem(at:home)
    }
    let app = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
    let basic = app.appendingPathComponent("Contents/Resources/basic")
    let target = home.appendingPathComponent(".config/switchblade/extensions/coffee")
    let manifest = target.appendingPathComponent("switchblade.toml")
    let wasm = target.appendingPathComponent("plugin.wasm")
    let basicWasm = try Data(contentsOf:basic.appendingPathComponent("plugin.wasm"))
    let basicConfig = try Data(contentsOf:basic.appendingPathComponent("switchblade.toml"))
    // Simulate the first launch after Switchblade's normal GitHub installation.
    try fm.createDirectory(at:target.deletingLastPathComponent(), withIntermediateDirectories:true)
    try fm.copyItem(at:basic, to:target)
    func readPlan() throws -> SetupPlan {
        try SetupPlan(home:home, app:app, agent:helper, updates:updates, legacy:legacy)
    }
    let plan = try readPlan()
    let store = plan.updater
    let saved = plan.core.folder.appendingPathComponent("schedule.json")
    let prefs = Data(#"{"flags":"di","days":{"Mon":{"from":540,"to":600,"paused":true}}}"#.utf8)
    let old = try ReleaseFeed.Build(version:"1.7.1",number:"5")
    let latest = try ReleaseFeed.Build(app:app)
    precondition(latest.version > old.version && latest.number > old.number)

    func verify(helper enabled: Bool, updates automatic: Bool) throws {
        let reopened = try readPlan()
        precondition(reopened.basicInstalled == !enabled && reopened.helperInstalled == enabled)
        let worker = automatic && !enabled
        precondition(reopened.updatesEnabled == automatic && updates.active == worker)
        precondition(store.basicEnabled == worker && store.helperEnabled == (enabled && automatic))
        precondition(!legacy.active && !store.legacyEnabled)
        precondition(!fm.fileExists(atPath:store.app.path) && !fm.fileExists(atPath:store.legacyPlist.path))
        precondition((helper.process?.isRunning == true) == enabled)
        let config = try String(contentsOf:manifest, encoding:.utf8)
        let binary = try Data(contentsOf:wasm)
        if enabled {
            precondition(config.contains("version = \"\(plan.version)+") && binary != basicWasm)
            let pair = try LocalPair(
                port:String(contentsOf:plan.core.folder.appendingPathComponent("port"), encoding:.utf8),
                key:String(contentsOf:plan.core.folder.appendingPathComponent("local.key"), encoding:.utf8))
            let health = try pair.health()
            precondition(health.version == plan.version && health.managed == "off")
            precondition(binary.range(of:Data(pair.key.utf8)) != nil)
        } else {
            precondition(binary == basicWasm && Data(config.utf8) == basicConfig)
            precondition(!fm.fileExists(atPath:plan.core.plist.path))
            precondition(!fm.fileExists(atPath:plan.core.folder.appendingPathComponent("local.key").path))
        }
        if worker {
            let plist = try PropertyListSerialization.propertyList(from:Data(contentsOf:store.plist), format:nil) as! [String:Any]
            precondition(plist["Label"] as? String == UpdateStore.basicLabel)
            precondition(plist["ProgramArguments"] as? [String] == [store.worker.path, "--basic-updates"])
            precondition(plist["RunAtLoad"] as? Bool == true && plist["KeepAlive"] as? Bool != true)
            precondition(plist["StartInterval"] as? Int == 3600)
            let source = app.appendingPathComponent("Contents/Helpers/CoffeeHelper")
            precondition(fm.contentsEqual(atPath:store.worker.path, andPath:source.path))
        } else {
            precondition(!fm.fileExists(atPath:store.plist.path) && !fm.fileExists(atPath:store.worker.path))
        }
        if fm.fileExists(atPath:store.directory.path) {
            let files = try fm.contentsOfDirectory(atPath:store.directory.path)
            precondition(!files.contains { $0.hasPrefix(".download-") || ($0.hasPrefix(".coffee-") && $0 != ".coffee-updater") })
        }
    }

    var fetches = 0
    var day = Date(timeIntervalSince1970:1_800_000_000)
    func check(_ now: Date, installed: ReleaseFeed.Build = latest, candidate: Bool = false) throws {
        try plan.withLock {
            try UpdateRunner.checkBasic(home:home, store:store, installed:installed, now:now, agent:helper) { staging in
                fetches += 1
                guard candidate else { return nil }
                let copy = staging.appendingPathComponent(app.lastPathComponent, isDirectory:true)
                try fm.copyItem(at:app, to:copy)
                return copy
            }
        }
    }

    // A legacy job held a complete installer. Only change an inert fixture.
    func seedLegacy() throws {
        try fm.createDirectory(at:store.directory,withIntermediateDirectories:true)
        try Data(UpdateStore.label.utf8).write(to:store.directory.appendingPathComponent(".coffee-updater"))
        try fm.copyItem(at:app,to:store.app)
        let info = store.app.appendingPathComponent("Contents/Info.plist")
        var settings = try PropertyListSerialization.propertyList(from:Data(contentsOf:info),format:nil) as! [String:Any]
        settings["CFBundleShortVersionString"] = old.version.text
        settings["CFBundleVersion"] = String(old.number)
        try PropertyListSerialization.data(fromPropertyList:settings,format:.xml,options:0).write(to:info,options:.atomic)
        let launch: [String:Any] = ["Label":UpdateStore.label, "ProgramArguments":[
            store.app.appendingPathComponent("Contents/MacOS/CoffeeInstaller").path, "--check-for-updates"
        ], "RunAtLoad":true,"StartInterval":3600]
        try fm.createDirectory(at:store.legacyPlist.deletingLastPathComponent(),withIntermediateDirectories:true)
        try PropertyListSerialization.data(fromPropertyList:launch,format:.xml,options:0).write(to:store.legacyPlist)
        legacy.start()
        let previous = try readPlan()
        precondition(previous.updater.legacyEnabled && previous.updatesEnabled)
        requireFailure { try SetupCommand(arguments:["--setup","--helper","on","--updates","on"]).apply(to:previous) }
        precondition(previous.updater.legacyEnabled && legacy.active)
    }

    try verify(helper:false, updates:false)
    try check(day)
    precondition(fetches == 0 && helper.starts == 0 && updates.starts == 0)

    // RunAtLoad can fire before setup has finished. It must wait to read
    // the profile, and a longer lock holder must cause a clean deferral.
    let started = DispatchSemaphore(value:0)
    let finished = DispatchSemaphore(value:0)
    let entered = DispatchSemaphore(value:0)
    try plan.withLock {
        requireFailure { try plan.withLock { fatalError("Concurrent manual setup") } }
        let deferred = UpdateRunner.scheduled(home:home, wait:0.02) {
            fatalError("Scheduled updater ignored another installation")
        }
        precondition(deferred == 0 && !fm.fileExists(atPath:store.lastCheck.path))
        DispatchQueue.global().async {
            started.signal()
            let result = UpdateRunner.scheduled(home:home, wait:2) {
                entered.signal()
            }
            precondition(result == 0)
            finished.signal()
        }
        precondition(started.wait(timeout:.now()+1) == .success)
        precondition(entered.wait(timeout:.now()+0.1) == .timedOut)
    }
    precondition(finished.wait(timeout:.now()+3) == .success)
    precondition(entered.wait(timeout:.now()) == .success)
    print("First-run setup lock wait, bounded deferral and manual exclusion passed.")

    try plan.apply(helper:false, updates:true)
    try verify(helper:false, updates:true)
    updates.active = false
    try check(day)
    precondition(fetches == 0 && !fm.fileExists(atPath:store.lastCheck.path))
    updates.active = true
    var attempted = false
    requireFailure {
        try plan.withLock {
            try UpdateRunner.checkBasic(home:home, store:store, installed:latest, now:day.addingTimeInterval(-3_600), agent:helper) { _ in
                attempted = true
                throw ReleaseFeed.Failure.transfer
            }
        }
    }
    precondition(attempted && !fm.fileExists(atPath:store.lastCheck.path))
    let prior = String(decoding:basicConfig, as:UTF8.self).replacingOccurrences(of:plan.version,with:old.version.text)
    try prior.write(to:manifest,atomically:true,encoding:.utf8)
    try Data("old fixture worker".utf8).write(to:store.worker)
    try check(day)
    precondition(fetches == 0 && !fm.fileExists(atPath:store.lastCheck.path))
    try check(day, installed:old, candidate:true)
    try verify(helper:false, updates:true)
    precondition(fetches == 1 && helper.starts == 0 && updates.starts == 1 && updates.stops == 0)
    try check(day.addingTimeInterval(3_600))
    try check(day.addingTimeInterval(86_399))
    precondition(fetches == 1)
    day = day.addingTimeInterval(86_400)
    try check(day)
    precondition(fetches == 2)
    helper.failNext = true
    requireFailure { try plan.apply(helper:true, updates:true) }
    try verify(helper:false, updates:true)
    precondition(updates.starts == 2 && updates.stops == 1)
    try plan.apply(helper:false, updates:false)
    try verify(helper:false, updates:false)
    day = day.addingTimeInterval(86_400)
    try check(day, candidate:true)
    precondition(fetches == 2 && updates.stops == 2 && !fm.fileExists(atPath:store.lastCheck.path))
    print("Basic worker upgrade, failed check retry, daily gate, rollback and opt-out passed.")

    // A legacy Basic job cannot stop itself. Its replacement retires it later.
    try seedLegacy()
    try plan.withLock {
        try store.configure(source:store.app,helper:false,updates:true,retiringLegacy:false) {}
        precondition(legacy.active && updates.active && store.legacyEnabled && store.basicEnabled)
        try store.retireLegacy()
    }
    try verify(helper:false, updates:true)
    try plan.apply(helper:false,updates:false)
    try verify(helper:false, updates:false)

    try seedLegacy()
    helper.failNext = true
    requireFailure { try plan.apply(helper:true, updates:true) }
    let restored = try ReleaseFeed.Build(app:store.app)
    precondition(restored.version == old.version && restored.number == old.number)
    precondition(legacy.active && store.legacyEnabled && plan.basicInstalled && !updates.active)
    try plan.apply(helper:true, updates:true)
    try verify(helper:true, updates:true)
    try check(day)
    precondition(fetches == 2)
    print("Legacy Basic handoff, full-install migration, recovery and single update owner passed.")

    let baseline = try Data(contentsOf:wasm)
    try prefs.write(to:saved)
    let livePair = try startFixtureSession(plan,duration:"2s")
    requireFailure { try plan.apply(helper:false, updates:true) }
    requireFailure { try livePair.reserveIdle() }
    let stillActive = try livePair.managed()
    precondition(stillActive && store.helperEnabled && !updates.active)
    Thread.sleep(forTimeInterval:2.1)
    try plan.apply(helper:true, updates:false)
    try verify(helper:true, updates:false)
    let paired = try Data(contentsOf:wasm)
    precondition(paired == baseline)
    try plan.apply(helper:true, updates:true)
    try verify(helper:true, updates:true)
    try plan.apply(helper:false, updates:true)
    try verify(helper:false, updates:true)
    let retained = try Data(contentsOf:saved)
    precondition(retained == prefs && helper.process == nil)
    try fm.removeItem(at:target)
    try check(day.addingTimeInterval(86_400),candidate:true)
    precondition(fetches == 2 && !fm.fileExists(atPath:target.path))
    try plan.removeAll()
    let removed = try readPlan()
    precondition(!removed.core.installed && !removed.updatesEnabled && !updates.active && !fm.fileExists(atPath:target.path))
    let kept = try Data(contentsOf:saved)
    precondition(kept == prefs && !fm.fileExists(atPath:store.directory.path))
    try check(day.addingTimeInterval(86_400))
    precondition(fetches == 2)
    print("Helper opt-out retained updates, Basic transition, removal and schedule preservation passed.")
}
do {
    try runTest()
    try runFirstSetupTest()
    try runPlanTest()
} catch {
    print("Installer test failed:",error.localizedDescription)
    exit(1)
}
