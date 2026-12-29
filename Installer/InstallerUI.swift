import AppKit
import SwiftUI

@main
struct CoffeeInstallerApp: App {
    @NSApplicationDelegateAdaptor(InstallerController.self) private var controller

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
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) {
                    let installer = try CoffeeInstaller()
                    switch operation {
                    case .check: break
                    case .install, .update: try installer.install()
                    case .remove: try installer.remove()
                    }
                    return (installer.version, installer.installed)
                }.value
                version = String(info.0.prefix { $0 != "+" })
                screen = operation == .check ? .ready(installed: info.1) : .finished(operation)
            } catch {
                screen = .failed(operation, error.localizedDescription)
            }
            running = false
            if quitRequested { NSApp.reply(toApplicationShouldTerminate: true) }
        }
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
                    Text("Keep your Mac awake for a set time, while an app runs or on a schedule.")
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
        .frame(width: 490)
        .fixedSize(horizontal: false, vertical: true)
        .alert("Remove Coffee?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Coffee", role: .destructive) { controller.run(.remove) }
        } message: {
            Text("This stops the Coffee helper and removes the plugin and login item. Your saved schedules and power preferences will stay on this Mac.")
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
                    feature("rectangle.3.group", "Switchblade widget",
                            "Click the mug to turn Coffee on or off. Click the text for timers and settings.")
                    Divider().padding(.leading, 34)
                    feature("clock.arrow.circlepath", "Background helper",
                            "Starts at login for your account and keeps timers running when Switchblade is closed.")
                }
                .padding(15)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary))
                Text(installed
                     ? "Coffee is installed. End any active Coffee session before updating."
                     : "Requires Apple silicon, macOS 15 or later and Switchblade in Applications.")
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
                    Text("The plugin and login helper have been removed. Your schedules and power preferences are saved.")
                } else {
                    Text("Open Switchblade and search for **Coffee**. Clear the search to see the mug.")
                    Text("If all three widget slots are full, make room in Switchblade’s Widgets settings.")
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

    private func feature(_ icon: String, _ name: String, _ detail: String) -> some View {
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
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var actions: some View {
        if case .finished = controller.screen {
            Button("Done") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
        } else {
            Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut(.cancelAction)
            switch controller.screen {
            case .ready(let installed):
                if installed {
                    Button("Remove…", role: .destructive) { confirmRemoval = true }
                }
                Button(installed ? "Update Coffee" : "Install Coffee") {
                    controller.run(installed ? .update : .install)
                }
                .keyboardShortcut(.defaultAction)
            case .failed(let operation, _):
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
