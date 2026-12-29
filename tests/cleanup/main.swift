import Foundation

// Only use the fixture's recording callback. No installer is executed and
// the real Trash, Downloads, login items and updater are never accessed.
func testCleanup() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("Coffee cleanup " + UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:root) }
    let downloads = root.appendingPathComponent("Downloads")
    let app = downloads.appendingPathComponent("Coffee Installer.app")
    let binary = app.appendingPathComponent("Contents/MacOS/CoffeeInstaller")
    let zip = downloads.appendingPathComponent("Coffee-Installer-macOS.zip")
    let content = Data("fixture".utf8)
    try fm.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true)
    try content.write(to:binary)
    try content.write(to:zip)
    var requested = [URL]()
    func record(_ url: URL) {
        precondition(url.path == app.path)
        requested.append(url)
    }
    func reject(_ candidate: URL, folder: URL = downloads, enabled: Bool = true) {
        let result = InstallerCleanup.clean(app:candidate, downloads:folder, enabled:enabled, verify: { _ in
            fatalError("Ineligible path passed to verifier")
        }, trash:record)
        precondition(result == .skipped && requested.isEmpty)
    }

    reject(app, enabled:false)
    reject(zip)
    for parent in ["Applications","AppTranslocation/UUID/d","Library/Application Support/SwitchbladeCoffeeUpdates","Downloads/sub"] {
        let copy = root.appendingPathComponent(parent + "/Coffee Installer.app")
        try fm.createDirectory(at:copy.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.copyItem(at:app,to:copy)
        reject(copy)
    }
    let renamed = downloads.appendingPathComponent("Coffee Installer 2.app")
    try fm.copyItem(at:app,to:renamed)
    reject(renamed)
    let alias = root.appendingPathComponent("Linked")
    try fm.createSymbolicLink(at:alias,withDestinationURL:downloads)
    reject(alias.appendingPathComponent("Coffee Installer.app"),folder:alias)

    try fm.removeItem(at:binary)
    reject(app)
    try fm.createSymbolicLink(at:binary, withDestinationURL:zip)
    reject(app)
    try fm.removeItem(at:binary)
    try content.write(to:binary)
    try fm.removeItem(at:app)
    try fm.createSymbolicLink(at:app,withDestinationURL:renamed)
    reject(app)
    try fm.removeItem(at:app)
    try fm.copyItem(at:renamed,to:app)
    let nestedLink = app.appendingPathComponent("Contents/elsewhere")
    try fm.createSymbolicLink(at:nestedLink,withDestinationURL:zip)
    reject(app)
    try fm.removeItem(at:nestedLink)

    let unsigned = InstallerCleanup.clean(app:app,downloads:downloads,enabled:true,verify:{ _ in false },trash:record)
    let error = InstallerCleanup.clean(app:app,downloads:downloads,enabled:true,verify:{ _ in
        throw CocoaError(.fileReadNoPermission)
    },trash:record)
    let replaced = InstallerCleanup.clean(app:app,downloads:downloads,enabled:true,verify:{ _ in
        try content.write(to:binary, options:.atomic)
        return true
    },trash:record)
    precondition(unsigned == .skipped && error == .skipped && replaced == .skipped && requested.isEmpty)
    let failure = InstallerCleanup.clean(app:app,downloads:downloads,enabled:true,verify:{ _ in true },trash:{
        record($0)
        throw CocoaError(.fileWriteNoPermission)
    })
    precondition(failure == .failed && requested.count == 1 && fm.fileExists(atPath:app.path))
    requested.removeAll()
    let success = InstallerCleanup.clean(app:app,downloads:downloads,enabled:true,verify:{ $0 == app },trash:record)
    precondition(success == .movedInstaller && requested == [app])
    let zipData = try Data(contentsOf:zip)
    precondition(zipData == content && fm.fileExists(atPath:renamed.path))
    print("Installer cleanup passed opt-out, location, symlink, signature, replacement, Trash failure and app-only tests.")
}

try testCleanup()
