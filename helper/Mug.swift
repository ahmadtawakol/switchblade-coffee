import Foundation
import Darwin

/// Stock Switchblade 0.1.4 uses its catalog for per-card icons, but the
/// extension icon accepts macOS SF Symbols. Change only Coffee's own two
/// presentation fields on transitions. The build suffix refreshes the
/// cached card the next time Switchblade reads its extension registry.
final class CoffeeMug {
    private let directory: URL
    private var current: Bool?
    private let didChange: () -> Void

    init(directory: URL, didChange: @escaping () -> Void = {}) {
        self.directory = directory
        self.didChange = didChange
    }

    // The normal FSEvents app watcher also refreshes the extension registry.
    // Use one empty, private temporary entry. No user files, application
    // bundles, permissions or directory timestamps are edited by hand.
    @discardableResult
    static func signalCatalog(in apps: URL) -> Bool {
        var info = stat()
        guard lstat(apps.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { return false }
        var template = Array(apps.appendingPathComponent(".coffee-refresh.XXXXXX").path.utf8CString)
        return template.withUnsafeMutableBufferPointer { buffer in
            guard let path = buffer.baseAddress else { return false }
            let fd = mkstemp(path)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            return unlink(path) == 0
        }
    }

    static func active(title: String) -> Bool? {
        switch title {
        case "Coffee On": return true
        case "Coffee Off", "Coffee Ext.": return false
        default: return nil
        }
    }

    func update(_ active: Bool?) {
        guard let active, current != active else { return }
        let marker = directory.appendingPathComponent(".switchblade-coffee")
        let manifest = directory.appendingPathComponent("switchblade.toml")
        do {
            guard try directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,
                  try marker.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,
                  try String(contentsOf:marker, encoding:.utf8) == "local.switchblade.coffee",
                  try manifest.resourceValues(forKeys:[.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
                  try manifest.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { return }
            let original = try String(contentsOf: manifest, encoding:.utf8)
            let fields = original.components(separatedBy: "\n")
            guard let split = fields.firstIndex(where: { $0.hasPrefix("[") }),
                  fields[..<split].contains("slug = \"coffee\""),
                  let icon = fields[..<split].firstIndex(where: { ["icon = \"mug\"","icon = \"mug.fill\""].contains($0) }),
                  let version = fields[..<split].firstIndex(where: { ["version = \"1.7.1+off\"","version = \"1.7.1+on\""].contains($0) })
            else { return }
            var new = fields
            new[icon] = active ? "icon = \"mug.fill\"" : "icon = \"mug\""
            new[version] = active ? "version = \"1.7.1+on\"" : "version = \"1.7.1+off\""
            if fields != new {
                let temp = directory.appendingPathComponent(".coffee-" + UUID().uuidString)
                defer { try? FileManager.default.removeItem(at:temp) }
                let data = Data(new.joined(separator:"\n").utf8)
                try data.write(to:temp, options:.withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:temp.path)
                guard try String(contentsOf:manifest, encoding:.utf8) == original,
                      rename(temp.path,manifest.path) == 0 else { return }
            }
            current = active
            if fields != new { didChange() }
        } catch {
            // The manifest can be absent mid-update. Retry after installation.
            return
        }
    }
}
