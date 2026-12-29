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
    let version = "1.5.1"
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
do {
    try runTest()
} catch {
    print("Installer test failed:",error.localizedDescription)
    exit(1)
}
