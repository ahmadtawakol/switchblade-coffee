import Darwin
import Foundation
import Security
import zlib

/// Synchronous for use on the updater's worker queue. Never installs or runs the candidate.
struct ReleaseFeed {
    private static let repository = "ahmadtawakol/switchblade-coffee"
    private static let latest = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    private static let filename = "Coffee-Installer-macOS.zip"
    private static let identifier = "com.ahmadtawakol.switchblade-coffee.installer"
    private static let helperID = "com.ahmadtawakol.switchblade-coffee.helper"
    private static let maxArchive = 16 * 1024 * 1024

    enum Failure: String, LocalizedError {
        case metadata = "Coffee couldn’t verify the latest release information."
        case transfer = "The Coffee update download failed or exceeded its limits."
        case archive = "The Coffee update archive is invalid or unsupported."
        case directory = "Coffee requires an empty, private staging folder."
        case signature = "Coffee couldn’t verify the installer and helper signing identities."
        case policy = "macOS did not confirm that this Coffee update is notarized and allowed."
        case version = "The downloaded build does not match the release or is not newer."
        var errorDescription: String? { rawValue }
    }

    struct Version: Comparable {
        let parts: [Int]
        var text: String { parts.map(String.init).joined(separator: ".") }

        init(_ text: String) throws {
            let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
            guard pieces.count == 3 else { throw Failure.version }
            parts = try pieces.map { try Self.number(String($0)) }
        }

        static func number(_ text: String) throws -> Int {
            guard let n = Int(text), n >= 0, String(n) == text else { throw Failure.version }
            return n
        }

        static func < (a: Version, b: Version) -> Bool {
            a.parts.lexicographicallyPrecedes(b.parts)
        }
    }

    struct Build {
        let version: Version
        let number: Int

        func accepts(_ candidate: Build, tagged release: Version) -> Bool {
            candidate.version == release && candidate.version > version && candidate.number > number
        }

        init(app: URL) throws {
            let bytes = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String:Any],
                  info["CFBundleIdentifier"] as? String == identifier,
                  info["CFBundleExecutable"] as? String == "CoffeeInstaller",
                  let release = info["CFBundleShortVersionString"] as? String,
                  let value = info["CFBundleVersion"] as? String else { throw Failure.version }
            try self.init(version: release, number: value)
        }

        init(version release: String, number value: String) throws {
            version = try Version(release)
            number = try Version.number(value)
            guard number > 0 else { throw Failure.version }
        }
    }

    typealias Offer = (version: Version, url: URL, size: Int)

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
            let state: String
            let size: Int
        }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        func update(after current: Version) throws -> Offer? {
            guard !draft, !prerelease, tag_name.first == "v" else { throw Failure.metadata }
            let next = try Version(String(tag_name.dropFirst()))
            guard next > current else { return nil }
            let expected = "https://github.com/\(repository)/releases/download/\(tag_name)/\(filename)"
            let matches = assets.filter { $0.name == filename }
            guard matches.count == 1, let asset = matches.first, asset.state == "uploaded",
                  (22...maxArchive).contains(asset.size), asset.browser_download_url == expected,
                  let url = URL(string: expected) else { throw Failure.metadata }
            return (next, url, asset.size)
        }
    }

    // The settings screen checks metadata only. A separate, explicit action
    // downloads the exact release that the user chose.
    static func offer(after current: Version) throws -> Offer? {
        let json = try Download(limit: 1_048_576).get(latest)
        guard let release = try? JSONDecoder().decode(Release.self, from: json) else { throw Failure.metadata }
        return try release.update(after: current)
    }

    static func fetch(current: URL, staging: URL) throws -> URL? {
        let team = try verifySignatures(of: current)
        let installed = try Build(app: current)
        guard let asset = try offer(after: installed.version) else { return nil }
        return try download(asset, installed: installed, team: team, staging: staging)
    }

    static func download(_ asset: Offer, installed: Build, team: String, staging: URL) throws -> URL {
        let zip = try Download(limit: asset.size, permitCDN: true).get(asset.url)
        guard zip.count == asset.size else { throw Failure.transfer }
        let candidate = try extract(zip, into: staging)
        do {
            try verifySignatures(of: candidate, matching: team)
            guard installed.accepts(try Build(app: candidate), tagged: asset.version) else { throw Failure.version }
            try assess(candidate)
        } catch {
            try? FileManager.default.removeItem(at: candidate)
            throw error
        }
        return candidate
    }

    // GitHub redirects release asset requests to signed, short-lived CDN URLs.
    // Metadata redirects, credentials, arbitrary ports and non-GitHub hosts are rejected.
    static func validCDN(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.fragment == nil,
              let host = parts.percentEncodedHost,
              ["release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host),
              parts.percentEncodedPath.hasPrefix("/github-production-release-asset/") else { return false }
        return true
    }

    // URLSession serializes delegate callbacks. The caller reads data only after
    // the completion signal. Enforce a cap while receiving even a chunked reply.
    private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        let permitCDN: Bool
        private let done = DispatchSemaphore(value: 0)
        private var received = Data()
        private var accepted = false
        private var validResponse = false
        private var redirects = 0

        init(limit: Int, permitCDN: Bool = false) {
            self.limit = limit
            self.permitCDN = permitCDN
        }

        func get(_ url: URL) throws -> Data {
            let settings = URLSessionConfiguration.ephemeral
            settings.httpCookieStorage = nil
            settings.urlCredentialStorage = nil
            settings.urlCache = nil
            settings.timeoutIntervalForRequest = 15
            settings.timeoutIntervalForResource = permitCDN ? 60 : 20
            let session = URLSession(configuration: settings, delegate: self, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            var request = URLRequest(url: url)
            request.setValue("Switchblade-Coffee", forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            session.dataTask(with: request).resume()
            guard done.wait(timeout: .now() + settings.timeoutIntervalForResource + 2) == .success,
                  accepted else { throw Failure.transfer }
            return received
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            redirects += 1
            guard permitCDN, redirects <= 3, let url = request.url, validCDN(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.expectedContentLength <= limit,
                  let url = http.url, url == dataTask.originalRequest?.url || (permitCDN && validCDN(url))
            else { completionHandler(.cancel); return }
            validResponse = true
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= limit - received.count else {
                validResponse = false
                dataTask.cancel()
                return
            }
            received.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            accepted = validResponse && error == nil && !received.isEmpty
            done.signal()
        }
    }

    static func signingRule(helper: Bool, team: String) throws -> SecRequirement {
        guard team.utf8.count == 10,
              team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) })
        else { throw Failure.signature }
        let requirement = """
        anchor apple generic and identifier "\(helper ? helperID : identifier)" and certificate leaf[subject.OU] = "\(team)" and
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists
        """
        var rule: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, SecCSFlags(), &rule) == errSecSuccess,
              let rule else { throw Failure.signature }
        return rule
    }

    static func signingTeam(_ url: URL, helper: Bool, team: String?) throws -> String {
        let empty = SecCSFlags()
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, empty, &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let fields = info as? [String:Any],
              let actual = fields[kSecCodeInfoTeamIdentifier as String] as? String,
              team == nil || actual == team else { throw Failure.signature }
        let rule = try signingRule(helper: helper, team: actual)
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate |
                               kSecCSCheckNestedCode | kSecCSRestrictSymlinks)
        guard SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess else { throw Failure.signature }
        return actual
    }

    /// Verify the Apple Developer ID Application chain, signed identifiers and
    /// Team ID of both binaries. The enclosing seal covers the unpaired plugin.
    @discardableResult
    static func verifySignatures(of app: URL, matching expected: String? = nil) throws -> String {
        let team = try signingTeam(app, helper: false, team: expected)
        _ = try signingTeam(app.appendingPathComponent("Contents/Helpers/CoffeeHelper"), helper: true, team: team)
        return team
    }

    static func assess(_ app: URL) throws {
        // Require a positive notarization verdict, even if the local system
        // policy would otherwise allow an exception for this application.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        task.arguments = ["--assess", "--type", "execute", "--ignore-cache", "--no-cache", "--verbose=2", app.path]
        task.environment = ["LC_ALL":"C"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        let report = Pipe()
        task.standardError = report
        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        try task.run()
        guard finished.wait(timeout: .now() + 45) == .success else {
            if task.isRunning { task.terminate() }
            throw Failure.policy
        }
        let result = String(decoding: report.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard task.terminationStatus == 0, result.split(separator: "\n").contains("source=Notarized Developer ID")
        else { throw Failure.policy }
    }
}

extension ReleaseFeed {
    /// Only the ZIP32 subset created by ditto -c -k --norsrc --keepParent.
    /// Do not pass untrusted paths or ZIP metadata to a general-purpose extractor.
    /// Decode and verify every entry before writing anything into the private directory.
    static func extract(_ bytes: Data, into staging: URL) throws -> URL {
        let fm = FileManager.default
        var st = stat()
        guard staging.isFileURL, lstat(staging.path, &st) == 0,
              st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0,
              try fm.contentsOfDirectory(atPath: staging.path).isEmpty else { throw Failure.directory }
        guard (22...maxArchive).contains(bytes.count) else { throw Failure.archive }
        let files = try Zip(bytes: Array(bytes)).unpack()
        let app = staging.appendingPathComponent("Coffee Installer.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for (name, contents) in files {
                let dest = staging.appendingPathComponent(name)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try contents.write(to: dest, options: .withoutOverwriting)
                let executable = name.hasSuffix("/MacOS/CoffeeInstaller") || name.hasSuffix("/Helpers/CoffeeHelper")
                try fm.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: dest.path)
            }
            return app
        } catch {
            try? fm.removeItem(at: app)
            throw error
        }
    }

    private struct Zip {
        let bytes: [UInt8]
        private let prefix = "Coffee Installer.app/Contents/"

        // All offsets and lengths are ZIP32 values widened to the Mac's 64-bit Int.
        private func get(_ i: Int, _ n: Int = 2) throws -> Int {
            guard i >= 0, i + n <= bytes.count else { throw Failure.archive }
            var value = 0
            for j in 0..<n { value |= Int(bytes[i+j]) << (8*j) }
            return value
        }

        private func unpackFile(_ input: Range<Int>, method: Int, size: Int, checksum: Int) throws -> Data {
            var result: Data
            if method == 0 {
                guard input.count == size else { throw Failure.archive }
                result = Data(bytes[input])
            } else {
                // One extra byte detects streams that exceed the advertised length.
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                else { throw Failure.archive }
                defer { inflateEnd(&stream) }
                result = Data(count: size + 1)
                let end = bytes.withUnsafeBufferPointer { source in
                    result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                        stream.next_in = UnsafeMutablePointer(mutating: source.baseAddress!.advanced(by: input.lowerBound))
                        stream.avail_in = uInt(input.count)
                        stream.next_out = out.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_out = uInt(out.count)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard end == Z_STREAM_END, stream.total_in == input.count, stream.total_out == size
                else { throw Failure.archive }
                result.removeLast()
            }
            let crc = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(size)) }
            guard crc == checksum else { throw Failure.archive }
            return result
        }

        func unpack() throws -> [String:Data] {
            let end = bytes.count - 22
            let count = try get(end + 10)
            let central = try get(end + 16, 4)
            guard try get(end, 4) == 0x06054b50, try get(end + 4, 4) == 0,
                  try get(end + 20) == 0, try get(end + 8) == count, (1...128).contains(count),
                  try central + get(end + 12, 4) == end else { throw Failure.archive }
            var names = Set<String>()
            var files = [String:Data]()
            var offset = central, nextLocal = 0, budget = 32 * 1024 * 1024
            for _ in 0..<count {
                guard try get(offset, 4) == 0x02014b50, try get(offset + 34) == 0,
                      try get(offset + 42, 4) == nextLocal, try get(nextLocal, 4) == 0x04034b50
                else { throw Failure.archive }
                let flags = try get(offset + 8), method = try get(offset + 10)
                let crc = try get(offset + 16, 4)
                let compressed = try get(offset + 20, 4), size = try get(offset + 24, 4)
                let length = try get(offset + 28), mode = try get(offset + 40)
                let pathStart = offset + 46, localName = nextLocal + 30
                let start = try localName + length + get(nextLocal + 28)
                let stop = start + compressed
                offset = try pathStart + length + get(offset + 30) + get(offset + 32)
                guard offset <= end, stop <= central, size <= budget, (1...512).contains(length),
                      flags & ~0x080e == 0, method == 0 || method == 8,
                      try get(nextLocal + 6) == flags, try get(nextLocal + 8) == method,
                      try get(nextLocal + 26) == length,
                      bytes[pathStart..<pathStart+length].elementsEqual(bytes[localName..<localName+length]),
                      let name = String(bytes: bytes[pathStart..<pathStart+length], encoding: .ascii)
                else { throw Failure.archive }
                budget -= size
                if flags & 8 != 0 {
                    guard try get(stop, 4) == 0x08074b50, try get(stop + 4, 4) == crc,
                          try get(stop + 8, 4) == compressed, try get(stop + 12, 4) == size
                    else { throw Failure.archive }
                    nextLocal = stop + 16
                } else {
                    guard try get(nextLocal + 14, 4) == crc, try get(nextLocal + 18, 4) == compressed,
                          try get(nextLocal + 22, 4) == size else { throw Failure.archive }
                    nextLocal = stop
                }

                let directory = name.hasSuffix("/")
                let path = directory ? String(name.dropLast()) : name
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                guard name.hasPrefix(prefix) || name == "Coffee Installer.app/",
                      names.insert(path.lowercased()).inserted, parts.count <= 12,
                      parts.allSatisfy({ piece in
                          !piece.isEmpty && !piece.hasPrefix(".") && piece.utf8.count <= 128 &&
                          piece.allSatisfy { $0.isLetter || $0.isNumber || " -_.+".contains($0) }
                      }) else { throw Failure.archive }
                if directory {
                    guard mode & 0o170000 == 0o040000, compressed == 0, size == 0, crc == 0
                    else { throw Failure.archive }
                } else {
                    guard mode & 0o170000 == 0o100000 else { throw Failure.archive }
                    files[name] = try unpackFile(start..<stop, method: method, size: size, checksum: crc)
                }
            }
            let required = ["Info.plist", "MacOS/CoffeeInstaller", "Helpers/CoffeeHelper",
                            "_CodeSignature/CodeResources", "Resources/plugin/plugin.wasm",
                            "Resources/plugin/switchblade.toml", "Resources/basic/plugin.wasm",
                            "Resources/basic/switchblade.toml"]
            guard offset == end, nextLocal == central,
                  required.allSatisfy({ files[prefix + $0]?.isEmpty == false }) else { throw Failure.archive }
            return files
        }
    }
}
