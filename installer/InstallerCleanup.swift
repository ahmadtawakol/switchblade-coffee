import Darwin
import Foundation
import Security

/// Called after a successful interactive install or update, on exit. Never
/// search for a translocated app or infer the source of a moved download.
enum InstallerCleanup {
    enum Result { case skipped, failed, movedInstaller }

    private static var downloads: URL? {
        FileManager.default.urls(for:.downloadsDirectory, in:.userDomainMask).first
    }

    static var isDownload: Bool {
        guard let downloads else { return false }
        return eligible(Bundle.main.bundleURL, in:downloads)
    }

    @discardableResult
    static func runAfterSuccess(enabled: Bool) -> Result {
        guard enabled, let downloads,
              Bundle.main.bundleIdentifier == "com.ahmadtawakol.switchblade-coffee.installer" else { return .skipped }
        return clean(app:Bundle.main.bundleURL, downloads:downloads, enabled:enabled, verify: { app in
            try ReleaseFeed.verifySignatures(of:app)
            return matchesRunningCopy(app)
        }, trash: { try FileManager.default.trashItem(at:$0, resultingItemURL:nil) })
    }

    // A different signed release could have replaced the app while it was open.
    private static func matchesRunningCopy(_ app: URL) -> Bool {
        let flags = SecCSFlags()
        var running: SecCode?
        var live: SecStaticCode?
        var disk: SecStaticCode?
        var liveInfo: CFDictionary?
        var diskInfo: CFDictionary?
        guard SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, flags, &live) == errSecSuccess, let live,
              SecStaticCodeCreateWithPath(app as CFURL, flags, &disk) == errSecSuccess, let disk,
              SecCodeCopySigningInformation(live, flags, &liveInfo) == errSecSuccess,
              SecCodeCopySigningInformation(disk, flags, &diskInfo) == errSecSuccess,
              let hash = (liveInfo as? [String:Any])?[kSecCodeInfoUnique as String] as? Data else { return false }
        return (diskInfo as? [String:Any])?[kSecCodeInfoUnique as String] as? Data == hash
    }

    private static func eligible(_ app: URL, in downloads: URL) -> Bool {
        app.isFileURL && downloads.isFileURL &&
        app.path == downloads.appendingPathComponent("Coffee Installer.app").path &&
        downloads.resolvingSymlinksInPath().path == downloads.path &&
        app.resolvingSymlinksInPath().path == app.path
    }

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int

        init?(_ item: URL, kind: mode_t) {
            var st = stat()
            guard lstat(item.path, &st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == kind else { return nil }
            device = st.st_dev
            inode = st.st_ino
            seconds = st.st_ctimespec.tv_sec
            nanos = st.st_ctimespec.tv_nsec
        }
    }

    // A valid Coffee bundle is small and contains only regular files and
    // directories. Refuse nested links, unreadable paths or unexpected types.
    private static func snapshot(_ app: URL) -> [String:Identity]? {
        var result = [String:Identity]()
        func visit(_ current: URL, depth: Int) -> Bool {
            guard depth < 12, result.count < 128 else { return false }
            if let file = Identity(current,kind:S_IFREG) {
                result[current.path] = file
                return true
            }
            guard let directory = Identity(current,kind:S_IFDIR),
                  let children = try? FileManager.default.contentsOfDirectory(atPath:current.path),
                  !children.isEmpty else { return false }
            result[current.path] = directory
            return children.allSatisfy { visit(current.appendingPathComponent($0),depth:depth + 1) }
        }
        guard visit(app,depth:0),
              Identity(app.appendingPathComponent("Contents/MacOS/CoffeeInstaller"),kind:S_IFREG) != nil
        else { return nil }
        return result
    }

    // Never give arbitrary input paths a default real Trash operation.
    static func clean(app: URL, downloads: URL, enabled: Bool,
                      verify: (URL) throws -> Bool, trash: (URL) throws -> Void) -> Result {
        guard enabled, eligible(app, in:downloads),
              let root = Identity(downloads,kind:S_IFDIR), let bundle = snapshot(app),
              (try? verify(app)) == true,
              Identity(downloads,kind:S_IFDIR) == root, snapshot(app) == bundle else { return .skipped }
        do { try trash(app); return .movedInstaller } catch { return .failed }
    }
}
