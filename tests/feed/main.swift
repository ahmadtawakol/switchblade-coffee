import Foundation

// All inputs are local. No networking, signing, launching bundles or service changes.
func expectFailure(_ body: () throws -> Void) {
    do { try body(); fatalError("Invalid fixture accepted") } catch {}
}

func testPolicy() throws {
    typealias V = ReleaseFeed.Version
    let v = try V("1.9.12")
    let next = try V("1.10.0")
    precondition(next > v)
    typealias Build = ReleaseFeed.Build
    let installed = try Build(version:"1.9.12",number:"9")
    let newer = try Build(version:"1.10.0",number:"10")
    let replay = try Build(version:"1.10.0",number:"9")
    let older = try Build(version:"1.9.12",number:"11")
    precondition(installed.accepts(newer, tagged:next))
    precondition(!installed.accepts(newer, tagged:v))
    precondition(!installed.accepts(replay, tagged:next))
    precondition(!installed.accepts(older, tagged:v))
    expectFailure { _ = try Build(version:"1.10.0", number:"0") }
    expectFailure { _ = try Build(version:"1.10.0", number:"3.1") }
    for helper in [true, false] {
        _ = try ReleaseFeed.signingRule(helper:helper, team:"SAMPLE0001")
        expectFailure { _ = try ReleaseFeed.signingRule(helper:helper, team:"invalid") }
    }
    for invalid in ["v1.2.3", "1.2", "1.2.3.4", "1.2.3-rc", "1.02.3", "-1.0.0", "1..0",
                    "＋1.0.2", "1.2.3\n", "1.2." + String(repeating: "9", count: 100)] {
        expectFailure { _ = try V(invalid) }
    }
    let endpoint = "https://github.com/ahmadtawakol/switchblade-coffee/releases/download/v1.10.0/Coffee-Installer-macOS.zip"
    func release(_ tag: String = "v1.10.0", url: String = endpoint, size: Int = 1024, preview: Bool = false) throws -> ReleaseFeed.Release {
        let fixture: [String:Any] = [
            "tag_name":tag, "draft":false, "prerelease":preview,
            "assets":[["name":"Coffee-Installer-macOS.zip", "browser_download_url":url, "size":size, "state":"uploaded"]]
        ]
        return try JSONDecoder().decode(ReleaseFeed.Release.self, from:JSONSerialization.data(withJSONObject:fixture))
    }
    let found = try release().update(after:v)
    precondition(found?.version == next && found?.url.absoluteString == endpoint)
    let same = try release().update(after:next)
    let old = try release("v1.9.11").update(after:v)
    precondition(same == nil && old == nil)
    expectFailure { _ = try release("v1.10.1").update(after:v) }
    expectFailure { _ = try release(preview:true).update(after:v) }
    expectFailure { _ = try release(size:64 * 1024 * 1024).update(after:v) }
    expectFailure { _ = try release(url:endpoint + "?redirect").update(after:v) }
    expectFailure { _ = try release(url:endpoint.replacingOccurrences(of:"github.com",with:"example.org")).update(after:v) }
    let path = "/github-production-release-asset/123/abc?redacted"
    precondition(ReleaseFeed.validCDN(URL(string:"https://release-assets.githubusercontent.com" + path)!))
    for host in ["http://release-assets.githubusercontent.com", "https://objects.githubusercontent.com:1234",
                 "https://user@objects.githubusercontent.com", "https://release-assets.githubusercontent.com.example.org",
                 "https://github.com", "https://127.0.0.1", "file:///tmp"] {
        precondition(!ReleaseFeed.validCDN(URL(string:host + path)!))
    }
}

func testArchive(_ zip: Data, folder: URL, mode: String) throws {
    let fm = FileManager.default
    func temp(_ name: String) throws -> URL {
        let path = folder.appendingPathComponent(name)
        try fm.createDirectory(at: path, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        return path
    }
    let unpack = try temp("unpacked")
    let app = try ReleaseFeed.extract(zip, into:unpack)
    let build = try ReleaseFeed.Build(app:app)
    precondition(build.number > 0)
    expectFailure { _ = try ReleaseFeed.extract(zip, into:unpack) }
    if mode == "preview" {
        // Both binaries in the preview are ad hoc. Verify they are denied
        // without calling fetch(), which would make networking possible.
        do {
            _ = try ReleaseFeed.verifySignatures(of:app)
            fatalError("Ad hoc preview qualified for automatic updates")
        } catch ReleaseFeed.Failure.signature {}
        print("Preview rejected as an update signer.")
    } else if mode == "release" {
        let team = try ReleaseFeed.verifySignatures(of:app)
        let other = team == "SAMPLE0001" ? "SAMPLE0002" : "SAMPLE0001"
        expectFailure { try ReleaseFeed.verifySignatures(of:app, matching:other) }
        try ReleaseFeed.assess(app)
        print("Installer, helper, Team ID and Gatekeeper update verification passed.")
    }
    let invalid = try temp("invalid")
    func reject(_ input: Data) throws {
        expectFailure { _ = try ReleaseFeed.extract(input, into:invalid) }
        let contents = try fm.contentsOfDirectory(atPath: invalid.path)
        precondition(contents.isEmpty)
    }
    try reject(Data())
    try reject(Data(zip.dropLast(1)))
    try reject(Data(repeating:0,count:22))
    try reject(Data(repeating:0,count:16 * 1024 * 1024 + 1))

    // Mutate both directory records, or the central record alone. No
    // untrusted fixture is passed to an external unzip utility.
    let name = Data("Coffee Installer.app/Contents/Info.plist".utf8)
    let first = zip.range(of:name)!, last = zip.range(of:name,options:.backwards)!
    precondition(first != last)
    let record = last.lowerBound - 46
    precondition(zip[record..<record+4].elementsEqual([80,75,1,2]))
    var traversal = zip
    let bad = Data("Coffee Installer.app/Contents/../o.plist".utf8)
    precondition(name.count == bad.count)
    traversal.replaceSubrange(first,with:bad)
    try reject(traversal)
    traversal.replaceSubrange(last,with:bad)
    try reject(traversal)
    var link = zip
    link[record+41] = 0xa1
    try reject(link)
    var tooLarge = zip
    tooLarge[record+27] = 0x7f
    try reject(tooLarge)
    var corrupted = zip
    corrupted[first.upperBound + 32] ^= 1
    try reject(corrupted)
    print("Version and download policy, private staging, ZIP limits, link, traversal and corruption checks passed.")
}

do {
    try testPolicy()
    let archive = URL(fileURLWithPath:CommandLine.arguments[1])
    let directory = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
    try testArchive(Data(contentsOf:archive), folder:directory, mode:CommandLine.arguments[3])
} catch {
    fputs("Release feed test failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
