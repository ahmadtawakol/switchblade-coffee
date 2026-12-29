import Foundation

/// Both choices must be explicit. Existing installations are managed in the app.
struct SetupCommand {
    static let usage = "CoffeeInstaller --setup --helper on|off --updates on|off"
    let helper: Bool
    let updates: Bool

    init(arguments: [String]) throws {
        let values = ["on": true, "off": false]
        guard arguments.count == 5, arguments[0] == "--setup",
              arguments[1] == "--helper", let helper = values[arguments[2]],
              arguments[3] == "--updates", let updates = values[arguments[4]] else {
            throw InstallError(Self.usage)
        }
        self.helper = helper
        self.updates = updates
    }

    func apply(to plan: SetupPlan) throws {
        try plan.apply(helper: helper, updates: updates, firstSetupOnly: true)
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments == ["--help"] {
            print(usage)
            print("For a fresh, matching Coffee Basic installation in the default Switchblade profile.")
            return 0
        }
        do {
            let command = try SetupCommand(arguments: arguments)
            guard (ProcessInfo.processInfo.environment["SWITCHBLADE_HOME"] ?? "").isEmpty else {
                throw InstallError("Command-line setup requires the default Switchblade profile.")
            }
            let app = Bundle.main.bundleURL
            try ReleaseFeed.verifySignatures(of: app)
            try ReleaseFeed.assess(app)
            let plan = try SetupPlan()
            try command.apply(to: plan)
            print("Coffee \(plan.version) verified. Coffee Helper \(command.helper ? "on" : "off"). Automatic Updates \(command.updates ? "on" : "off").")
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }
}
