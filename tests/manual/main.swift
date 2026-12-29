import Foundation

// Drain the dispatch completions on the main run loop, without an app window,
// while keeping a deadline on every asynchronous assertion.
func waitFor(_ description: String, _ ready: () -> Bool) {
    let limit = ProcessInfo.processInfo.systemUptime + 5
    while !ready() {
        precondition(ProcessInfo.processInfo.systemUptime < limit, "Timeout waiting for " + description)
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
}

func runManualTests() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("Coffee Manual " + UUID().uuidString)
    try fm.createDirectory(at:home, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:home) }
    let executable = home.appendingPathComponent("CoffeeHelper")
    let store = try UpdateStore(home:home)
    let target = try ReleaseFeed.Version("9.10.0")
    let url = URL(string:"https://example.invalid/Coffee-Installer-macOS.zip")!
    let asset: ReleaseFeed.Offer = (target,url,1234)

    // Mutate the fixture only between completed operations. The main queue
    // receives each worker result before the next request starts.
    var lookups = 0, launches = 0
    var staged: [URL] = []
    var busy = false
    var refuseDownload = false
    var allowLaunch = false
    let updates = ManualUpdates(executable:executable, home:home, lookup: { current in
        precondition(!Thread.isMainThread && current.text == ManualUpdates.version && current < target)
        lookups += 1
        if lookups == 1 { return nil }
        if lookups == 2 { throw ReleaseFeed.Failure.transfer }
        return asset
    }, download: { offer, helper, folder in
        precondition(!Thread.isMainThread && helper == executable)
        precondition(offer.version == target && offer.url == url && offer.size == asset.size)
        let permissions = try fm.attributesOfItem(atPath:folder.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue & 0o777 == 0o700)
        let contents = try fm.contentsOfDirectory(atPath:folder.path)
        precondition(contents.isEmpty && !staged.contains(folder))
        staged.append(folder)
        let app = folder.appendingPathComponent("Coffee Installer.app", isDirectory:true)
        try fm.createDirectory(at:app, withIntermediateDirectories:false)
        if refuseDownload { throw ReleaseFeed.Failure.signature }
        return app
    }, launch: { candidate, automatic, completion in
        precondition(!automatic)
        precondition(Thread.isMainThread && !busy)
        precondition(candidate == staged.last!.appendingPathComponent("Coffee Installer.app", isDirectory:true))
        precondition(fm.fileExists(atPath:candidate.path))
        launches += 1
        completion(allowLaunch)
    })
    func fields() -> [String:String] { updates.fields(busy:busy) }
    func state() -> String { fields()["updateState"]! }
    func install(_ version: String = target.text) {
        updates.install(version) {
            precondition(Thread.isMainThread)
            return busy
        }
    }
    func check(_ expected: String) {
        updates.check()
        updates.check()
        precondition(state() == "checking" && fields()["updateVersion"] == "")
        waitFor(expected) { state() == expected }
    }

    precondition(state() == "idle" && fields()["automaticUpdates"] == "off")
    try store.configure(source:home, helper:true, updates:true) {}
    precondition(fields()["automaticUpdates"] == "on")
    try store.disable()
    install()
    precondition(fields()["automaticUpdates"] == "off" && state() == "idle" && lookups == 0)

    check("current")
    install()
    precondition(lookups == 1 && state() == "current" && staged.isEmpty)
    check("failed")
    precondition(lookups == 2 && fields()["updateMessage"]?.isEmpty == false)
    check("available")
    precondition(lookups == 3 && fields()["updateVersion"] == target.text && fields()["updateMessage"] == "")
    install("9.9.0")
    busy = true
    install()
    precondition(state() == "blocked" && fields()["updateMessage"]?.isEmpty == false && staged.isEmpty)

    // A session starts after acceptance but before the staged app can launch.
    busy = false
    install()
    precondition(state() == "installing")
    install()
    updates.check()
    busy = true
    waitFor("deferred update") { state() == "blocked" }
    precondition(lookups == 3 && launches == 0 && staged.count == 1)
    precondition(!fm.fileExists(atPath:staged[0].path))

    busy = false
    refuseDownload = true
    install()
    waitFor("verification failure") { state() == "failed" }
    precondition(fields()["updateMessage"] == ReleaseFeed.Failure.signature.localizedDescription)
    precondition(fields()["updateVersion"] == "" && launches == 0 && staged.count == 2)
    precondition(!fm.fileExists(atPath:staged[1].path))
    install()
    precondition(state() == "failed")

    refuseDownload = false
    check("available")
    install()
    waitFor("launch failure") { state() == "failed" }
    precondition(!fm.fileExists(atPath:staged[2].path) && launches == 1 && fields()["updateVersion"] == "")

    allowLaunch = true
    check("available")
    install()
    waitFor("installer handoff") { launches == 2 }
    install()
    updates.check()
    precondition(lookups == 5 && staged.count == 4 && state() == "installing")
    precondition(fields()["updateVersion"] == target.text && fields()["automaticUpdates"] == "off")
    // The installer owns staging after a successful handoff.
    precondition(fm.fileExists(atPath:staged[3].path))
    try fm.removeItem(at:staged[3])
    print("Manual update checks, session deferral, exact-version install, retry, cleanup and handoff passed.")
}

try runManualTests()

// Drive the actual helper's timer path, with a private profile, a simulated
// clock and an injected release feed. Never touch launchd or the network.
func testAutomatic() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("Coffee timer " + UUID().uuidString)
    try fm.createDirectory(at:home, withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer { try? fm.removeItem(at:home) }
    let exe = home.appendingPathComponent("Library/Application Support/SwitchbladeCoffee/CoffeeHelper")
    let store = try UpdateStore(home:home)
    let target = UpdateRunner.plugin(home:home)
    try fm.createDirectory(at:target,withIntermediateDirectories:true)
    try Data(CoffeeInstaller.label.utf8).write(to:target.appendingPathComponent(CoffeeInstaller.marker))
    try Data("version = \"\(ManualUpdates.version)+on\"\n".utf8).write(to:target.appendingPathComponent("switchblade.toml"))
    let wasm = target.appendingPathComponent("plugin.wasm")
    try Data([1]).write(to:wasm)
    let start = Date(timeIntervalSince1970:1_800_000_000)
    var calls=0, downloads=0, handoffs=0
    var staged:URL?
    var blockAfterDownload = false
    let checker = ManualUpdates(executable:exe,home:home,lookup:{ version in
        precondition(version.text == ManualUpdates.version && !Thread.isMainThread)
        calls += 1
        if calls == 1 { throw ReleaseFeed.Failure.transfer }
        if calls == 2 { return nil }
        return (try ReleaseFeed.Version("9.0.0"),URL(string:"https://example.invalid/never")!,100)
    }, download:{ _,source,folder in
        precondition(source == exe)
        downloads += 1
        if blockAfterDownload { try store.disable() }
        staged = folder
        return folder.appendingPathComponent("Coffee Installer.app")
    }, launch:{ _,automatic,done in
        precondition(automatic)
        handoffs += 1
        done(true)
    })
    func fire(_ hours:Int, busy:Bool=false) {
        let date = start.addingTimeInterval(TimeInterval(hours*3600))
        checker.automaticCheck(now:date) { busy }
        checker.automaticCheck(now:date) { busy }
        waitFor("automatic check") { !checker.scheduledCheck }
    }
    fire(0)
    precondition(calls == 0)
    try store.configure(source:home, helper:true,updates:true) {}
    precondition(!fm.fileExists(atPath:store.plist.path) && !fm.fileExists(atPath:store.worker.path))
    precondition(!fm.fileExists(atPath:store.app.path) && !fm.fileExists(atPath:store.legacyPlist.path))
    fire(0,busy:true)
    precondition(calls == 0)
    fire(1)
    precondition(calls == 1 && !fm.fileExists(atPath:store.lastCheck.path))
    fire(2)
    fire(25)
    precondition(calls == 2 && downloads == 0 && handoffs == 0)
    blockAfterDownload = true
    fire(26)
    waitFor("opt-out while staging") { checker.fields(busy:false)["updateState"] != "installing" }
    precondition(calls == 3 && downloads == 1 && handoffs == 0 && !store.enabled)
    try store.configure(source:home,helper:true,updates:true) {}
    blockAfterDownload = false
    fire(27)
    waitFor("automatic handoff") { handoffs == 1 }
    precondition(calls == 4 && downloads == 2 && handoffs == 1)
    if let staged { try fm.removeItem(at:staged) }
    try fm.removeItem(at:wasm)
    let ready = try UpdateRunner.prepareHelper(home:home,store:store,executable:exe,version:ManualUpdates.version)
    precondition(!ready)
    print("Helper-owned automatic checks, no standalone job, opt-out, deferred sessions, retries and 24-hour interval passed.")
}

try testAutomatic()
