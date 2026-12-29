import AppKit
import Foundation

// Only authenticated Settings actions reach this object on the main thread.
// Keep network I/O and Gatekeeper checks off the widget and power event loop.
final class ManualUpdates {
    static let version = "1.8.0"
    static let build = "6"
    private let executable: URL
    private let home: URL
    private let lookup: (ReleaseFeed.Version) throws -> ReleaseFeed.Offer?
    private let download: (ReleaseFeed.Offer, URL, URL) throws -> URL
    private let launch: (URL, Bool, @escaping (Bool) -> Void) -> Void
    private var state = "idle"
    private var message = ""
    private var offer: ReleaseFeed.Offer?
    private var handoff: URL?
    private(set) var scheduledCheck = false
    private var checkID = 0

    init(executable: URL, home: URL,
         lookup: @escaping (ReleaseFeed.Version) throws -> ReleaseFeed.Offer? = ReleaseFeed.offer,
         download: @escaping (ReleaseFeed.Offer, URL, URL) throws -> URL = ManualUpdates.stage,
         launch: @escaping (URL, Bool, @escaping (Bool) -> Void) -> Void = ManualUpdates.open) {
        self.executable = executable
        self.home = home
        self.lookup = lookup
        self.download = download
        self.launch = launch
    }

    private static func stage(_ offer: ReleaseFeed.Offer, _ executable: URL, _ directory: URL) throws -> URL {
        let team = try ReleaseFeed.signingTeam(executable, helper:true, team:nil)
        let build = try ReleaseFeed.Build(version:version, number:Self.build)
        return try ReleaseFeed.download(offer, installed:build, team:team, staging:directory)
    }

    // Launch Services owns the installer independently. Replacing CoffeeHelper
    // stops its launch job and all children, including an ordinary subprocess.
    private static func open(_ candidate: URL, automatic: Bool, completion: @escaping (Bool) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = [automatic ? "--apply-automatic-update" : "--apply-update", version]
        configuration.activates = false
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at:candidate, configuration:configuration) { app, error in
            DispatchQueue.main.async { completion(app != nil && error == nil) }
        }
    }

    private func fail(_ text: String) {
        handoff = nil
        offer = nil
        state = "failed"
        message = text
    }

    // Reuse the helper's run loop. No second login item checks for updates.
    // A manual request can supersede an in-flight background metadata check.
    func automaticCheck(now: Date = Date(), busy: @escaping () -> Bool) {
        guard !scheduledCheck, state != "checking", state != "installing" else { return }
        scheduledCheck = true
        let request = checkID
        let active = busy()
        DispatchQueue.global(qos:.utility).async {
            var candidate: ReleaseFeed.Offer?
            _ = UpdateRunner.scheduled(home:self.home) {
                let store = try UpdateStore(home:self.home)
                guard try UpdateRunner.prepareHelper(home:self.home, store:store,
                            executable:self.executable, version:Self.version),
                      !active, UpdateRunner.due(store, now:now) else { return }
                candidate = try self.lookup(ReleaseFeed.Version(Self.version))
                if candidate == nil { try UpdateRunner.success(store, at:now) }
            }
            let result = candidate
            DispatchQueue.main.async {
                self.scheduledCheck = false
                guard let result, request == self.checkID, self.state != "installing",
                      !busy(), (try? UpdateStore(home:self.home).helperEnabled) == true else { return }
                self.offer = result
                self.state = "available"
                self.message = ""
                self.install(result.version.text, automatic:true, busy:busy)
            }
        }
    }

    func check() {
        guard state != "checking", state != "installing" else { return }
        checkID += 1
        state = "checking"
        message = ""
        offer = nil
        DispatchQueue.global(qos:.utility).async {
            let result = Result { try self.lookup(ReleaseFeed.Version(Self.version)) }
            DispatchQueue.main.async {
                switch result {
                case .success(let available):
                    self.offer = available
                    self.state = available == nil ? "current" : "available"
                case .failure:
                    self.fail("Couldn’t check GitHub. Try again later.")
                }
            }
        }
    }

    func install(_ target: String, automatic: Bool = false, busy: @escaping () -> Bool) {
        guard state == "available", let offer, target == offer.version.text, !busy() else { return }
        state = "installing"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CoffeeUpdate-" + UUID().uuidString)
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,
                                                        attributes:[.posixPermissions:0o700])
                let app = try self.download(offer,self.executable,folder)
                DispatchQueue.main.async {
                    if busy() || (automatic && (try? UpdateStore(home:self.home).helperEnabled) != true) {
                        self.state = "available"
                        try? FileManager.default.removeItem(at:folder)
                        return
                    }
                    self.handoff = folder
                    self.launch(app, automatic) { started in
                        if !started && self.handoff == folder {
                            try? FileManager.default.removeItem(at:folder)
                            self.fail("Couldn’t open the verified installer.")
                        }
                    }
                    // A successful update replaces this process. If the installer
                    // fails or is closed, never leave the old helper stuck busy.
                    DispatchQueue.main.asyncAfter(deadline:.now()+90) {
                        if self.handoff == folder {
                            try? FileManager.default.removeItem(at:folder)
                            self.fail("Update did not finish. Check Coffee Installer and try again.")
                        }
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at:folder)
                let text = (error as? ReleaseFeed.Failure)?.localizedDescription ?? "Couldn’t download the update."
                DispatchQueue.main.async { self.fail(text) }
            }
        }
    }

    func fields(busy: Bool) -> [String:String] {
        let wait = state == "available" && busy
        let automatic = (try? UpdateStore(home:home).helperEnabled) == true
        return ["updateState":wait ? "blocked" : state, "updateVersion":offer?.version.text ?? "",
                "updateMessage":wait ? "End the current Coffee session before updating." : message,
                "automaticUpdates":automatic ? "on" : "off"]
    }
}
