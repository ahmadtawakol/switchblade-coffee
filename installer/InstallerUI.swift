import AppKit
import SwiftUI

@main
struct CoffeeInstallerApp: App {
    @NSApplicationDelegateAdaptor(InstallerController.self) private var controller

    init() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--check-for-updates"] { exit(UpdateRunner.run()) }
        if arguments.first == "--apply-update" || arguments.first == "--apply-automatic-update" { exit(SettingsUpdate.run(arguments)) }
        if arguments.first?.hasPrefix("--") == true {
            exit(SetupCommand.run(arguments))
        }
    }

    var body: some Scene {
        Window("Coffee Installer", id: "installer") {
            InstallerView(controller: controller)
                .task { controller.checkOnLaunch() }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

private enum Operation: Sendable {
    case check, install, update, remove

    var progress: String {
        switch self {
        case .check: "Checking your Mac…"
        case .install: "Installing Coffee…"
        case .update: "Updating Coffee…"
        case .remove: "Removing Coffee…"
        }
    }

    var failure: String {
        switch self {
        case .check: "Couldn’t check this Mac"
        case .install: "Couldn’t install Coffee"
        case .update: "Couldn’t update Coffee"
        case .remove: "Couldn’t remove Coffee"
        }
    }
}

@MainActor
private final class InstallerController: NSObject, NSApplicationDelegate, ObservableObject {
    enum Screen {
        case busy(Operation)
        case ready(installed: Bool)
        case finished(Operation)
        case failed(Operation, String)
    }

    @Published private(set) var screen: Screen = .busy(.check)
    @Published private(set) var version = ""
    @Published var helper = false
    @Published var updates = false
    @Published var trashInstaller = InstallerCleanup.isDownload
    private var cleanOnExit = false
    private(set) var hadHelper = false
    private var started = false
    private var running = false
    private var quitRequested = false

    func checkOnLaunch() {
        guard !started, ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return }
        started = true
        run(.check)
    }

    func run(_ operation: Operation) {
        guard !running else { return }
        running = true
        screen = .busy(operation)
        let choices = (helper: helper, updates: updates)
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    let plan = try SetupPlan()
                    switch operation {
                    case .check: break
                    case .install, .update:
                        try plan.apply(helper: choices.helper, updates: choices.updates)
                    case .remove:
                        try plan.removeAll()
                    }
                    return (version: plan.version, basic: plan.basicInstalled,
                            helper: plan.helperInstalled, updates: plan.updatesEnabled)
                }.value
                version = String(info.version.prefix { $0 != "+" })
                if operation == .check {
                    hadHelper = info.helper
                    helper = info.helper
                    updates = info.updates
                    screen = .ready(installed: info.basic || info.helper || info.updates)
                } else {
                    cleanOnExit = operation != .remove && trashInstaller
                    screen = .finished(operation)
                    if cleanOnExit {
                        DispatchQueue.main.asyncAfter(deadline:.now()+4) {
                            NSApp.terminate(nil)
                        }
                    }
                }
            } catch {
                screen = .failed(operation, error.localizedDescription)
            }
            running = false
            if quitRequested { NSApp.reply(toApplicationShouldTerminate: true) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        InstallerCleanup.runAfterSuccess(enabled:cleanOnExit)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A quit request during a file change takes effect as soon as the operation finishes.
        if case .busy(let op) = screen, op != .check {
            quitRequested = true
            return .terminateLater
        }
        return .terminateNow
    }
}

private struct InstallerView: View {
    @ObservedObject var controller: InstallerController
    @State private var confirmRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 17) {
                MugBadge()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Coffee for Switchblade")
                        .font(.system(size: 22, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Coffee Basic keeps your Mac awake on demand. The helper and automatic updates are optional.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 20)

            contents
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 20)

            Divider()
            HStack(spacing: 10) {
                if !controller.version.isEmpty {
                    Text("Version \(controller.version)").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                actions
            }
            .controlSize(.large)
            .padding(.top, 16)
        }
        .padding(.horizontal, 26)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(width: 510)
        .fixedSize(horizontal: false, vertical: true)
        .alert("Remove Coffee?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Coffee", role: .destructive) { controller.run(.remove) }
        } message: {
            Text("This removes the plugin, Coffee Helper and automatic updates for your account. Your schedules and power preferences will stay on this Mac.")
        }
    }

    @ViewBuilder private var contents: some View {
        switch controller.screen {
        case .busy(let operation):
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(operation.progress).font(.headline)
            }
            .frame(maxWidth: .infinity, minHeight: 110)

        case .ready(let installed):
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    option("mug", "Coffee Helper",
                           "Adds a live widget, timers, schedules and app sessions. Starts at login for your account.",
                           isOn: $controller.helper)
                    Divider().padding(.leading, 34)
                    option("arrow.triangle.2.circlepath", "Automatic Updates",
                           controller.helper
                               ? "Coffee Helper checks daily and updates when idle. No separate updater runs."
                               : "A scheduled updater checks daily and exits. It doesn’t run Coffee Helper.",
                           isOn: $controller.updates)
                }
                .padding(15)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
                if InstallerCleanup.isDownload {
                    Toggle("Move Coffee Installer to Trash after setup", isOn:$controller.trashInstaller)
                        .toggleStyle(.checkbox)
                }
                Text(installationNote(installed: installed))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .finished(let operation):
            VStack(alignment: .leading, spacing: 9) {
                Label(operation == .remove ? "Coffee removed" :
                        operation == .update ? "Coffee updated" : "Coffee installed",
                      systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                if operation == .remove {
                    Text("Coffee and its background jobs have been removed. Your saved schedules and power preferences remain on this Mac.")
                } else {
                    if controller.trashInstaller {
                        Text("Coffee Installer will close and move to Trash. Your ZIP stays in Downloads.")
                    }
                    Text("Close and reopen the Switchblade launcher, then search for **Coffee**.")
                    if controller.helper {
                        Text("Clear the search to see the mug. If all three slots are full, make room in Switchblade’s Widgets settings.")
                    }
                    Text(controller.updates ? "Automatic updates are on. Coffee checks GitHub once a day." :
                            controller.helper ? "Automatic updates are off." : "Coffee Basic is ready with no background jobs.")
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

        case .failed(let operation, let message):
            VStack(alignment: .leading, spacing: 9) {
                Label(operation.failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                ScrollView {
                    Text(message).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(height: 94)
            }
        }
    }

    private func installationNote(installed: Bool) -> String {
        if controller.hadHelper && !controller.helper {
            return "Switching to Basic removes the login helper. Your schedules and preferences stay saved."
        }
        if controller.hadHelper {
            return "End any active Coffee session before updating."
        }
        if !controller.helper && !controller.updates {
            return "With both options off, Coffee Basic runs without background jobs."
        }
        return installed ? "You can change either option later in Coffee Installer."
                         : "Requires Apple silicon, macOS 15 or later and Switchblade in Applications."
    }

    private func option(_ icon: String, _ name: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(name, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(name)
                .accessibilityHint(detail)
        }
    }

    @ViewBuilder private var actions: some View {
        if case .finished = controller.screen {
            Button("Done") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
        } else {
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
            switch controller.screen {
            case .ready(let installed):
                if installed {
                    Button("Remove Coffee…", role: .destructive) { confirmRemoval = true }
                }
                Button(installed ? "Update Coffee" : "Install Coffee") {
                    controller.run(installed ? .update : .install)
                }
                .keyboardShortcut(.defaultAction)
            case .failed(let operation, _):
                if operation != .check {
                    Button("Review Options") { controller.run(.check) }
                }
                Button("Try Again") {
                    if operation == .remove { confirmRemoval = true }
                    else { controller.run(operation) }
                }
                .keyboardShortcut(.defaultAction)
            default: EmptyView()
            }
        }
    }
}

private struct MugBadge: View {
    var body: some View {
        Image(systemName: "mug.fill")
            .font(.system(size: 34, weight: .medium))
            .foregroundStyle(Color(red: 1, green: 0.71, blue: 0.34))
            .frame(width: 68, height: 68)
            .background(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.10)],
                                       startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.white.opacity(0.17)))
            .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
            .accessibilityHidden(true)
    }
}
