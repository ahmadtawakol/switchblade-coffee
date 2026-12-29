import AppKit
import Foundation
import Darwin

// With Basic, the same signed binary runs once per scheduled check. Exit
// before opening a socket, loading any pairing data or starting AppKit.
if Array(CommandLine.arguments.dropFirst()) == ["--basic-updates"] {
    guard let build = try? ReleaseFeed.Build(version:ManualUpdates.version, number:ManualUpdates.build)
    else { exit(1) }
    exit(UpdateRunner.runBasic(executable:URL(fileURLWithPath:CommandLine.arguments[0]), installed:build))
}

// A narrow bridge for the sandboxed Switchblade widget. Only the local, per-user
// plugin knows the installation key. Never interpret input as a shell command.
private let reads: Set<String> = ["status", "apps", "schedules", "blockers", "settings"]
private let writes: Set<String> = ["check-update","install-update","reserve-update","start","stop","toggle","widget","for","until","while","schedule",
                                   "pause","resume","delete","options","limit","adapter","ignore-ac","menu-on","menu-off"]
let directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let key = try String(contentsOf: directory.appendingPathComponent("local.key"), encoding:.utf8)
let port = try String(contentsOf: directory.appendingPathComponent("port"), encoding:.utf8)
guard key.count == 64, let portNum = UInt16(port), portNum > 1024 else { exit(78) }
let listener = socket(AF_INET, SOCK_STREAM, 0)
guard listener >= 0 else { exit(71) }
var yes: Int32 = 1
let intSize = socklen_t(MemoryLayout<Int32>.size)
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, intSize)
_ = fcntl(listener, F_SETFD, FD_CLOEXEC)
var address = sockaddr_in()
address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
address.sin_family = sa_family_t(AF_INET)
address.sin_addr.s_addr = inet_addr("127.0.0.1")
address.sin_port = portNum.bigEndian
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
guard bound == 0, listen(listener, 8) == 0 else { perror("Coffee listen"); exit(71) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let engine = CoffeeEngine(directory: directory, readAwake: CoffeeEngine.switchbladeKeepAwake,
                          stopAwake: Switchblade.releaseIfActive)
let menuURL = directory.appendingPathComponent("menu-enabled")
var menuEnabled = FileManager.default.fileExists(atPath: menuURL.path)
let mug = CoffeeMug(directory: FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/switchblade/extensions/coffee", isDirectory:true),
    didChange: Switchblade.refreshVisibleCatalog)
let watch = StatusWatch()
let updates = ManualUpdates(executable:directory.appendingPathComponent("CoffeeHelper"),
                            home:FileManager.default.homeDirectoryForCurrentUser)
private var reservedUntil: TimeInterval = 0
private var reserved: Bool { ProcessInfo.processInfo.systemUptime < reservedUntil }
private var lastReply: [String:String] = [:]
let menu = CoffeeMenu(action: handle)
// Acknowledgement is supplied by a newly spawned card, never inferred
// from the on-disk manifest. This state stays in the helper's memory.
var lastWidgetIcon = ""
var widgetInstance = 0
var mugPressGate = MugPressGate()
// One volatile routing result for diagnostics, without input data.
var lastWidgetAction = "none"
var activationCount = 0
var lastKeepAwake = "unknown"
var keepAwakeCheck: Timer?

// Observe only within the widget's current one-minute refresh window.
@Sendable func startObservingKeepAwake() {
    keepAwakeCheck?.invalidate()
    let end = Date().addingTimeInterval(60)
    let timer = Timer(timeInterval: 1, repeats: true) { current in
        guard Date() < end else { current.invalidate(); return }
        if !reserved && watch.watching && CoffeeEngine.switchbladeKeepAwake() != lastKeepAwake {
            display(engine.handle("status", ""))
        }
    }
    timer.tolerance = 0.2
    RunLoop.main.add(timer, forMode:.common)
    keepAwakeCheck = timer
}

@Sendable func display(_ response: [String:String]) {
    lastReply = response
    lastKeepAwake = response["keepAwake"] ?? "unknown"
    mug.update(CoffeeMug.active(title:response["title"] ?? ""))
    watch.publish(response)
    menu.update(enabled: menuEnabled, status: response.filter {
        ["title","value","detail","summary"].contains($0.key)
    })
}

@Sendable func handle(_ op: String, _ arg: String) -> [String:String] {
    precondition(Thread.isMainThread)
    if reserved {
        var paused = lastReply
        if !reads.contains(op) && op != "reserve-update" { paused["error"] = "Coffee is updating. Try again shortly." }
        return paused
    }
    var result: [String:String]
    if op == "check-update" || op == "install-update" {
        result = engine.handle("settings", "")
        if op == "check-update" && arg.isEmpty { updates.check() }
        if op == "install-update" { updates.install(arg) { reserved || engine.hasSession } }
    } else if op == "reserve-update" {
        result = engine.handle("status", "")
        if result["managed"] == "off" {
            reservedUntil = ProcessInfo.processInfo.systemUptime + 12
            result["reserved"] = "yes"
        }
    } else if op == "menu-on" || op == "menu-off" {
        result = engine.handle("status", "")
        do {
            if op == "menu-on" { try Data().write(to: menuURL, options:.atomic) }
            else if menuEnabled { try FileManager.default.removeItem(at: menuURL) }
            menuEnabled = (op == "menu-on")
        } catch { result["error"] = "Could not save menu bar preference" }
    } else {
        result = engine.handle(op, arg)
        if ["schedule", "pause", "resume", "delete"].contains(op), result["error", default: ""].isEmpty {
            result["rows"] = engine.handle("schedules", "")["rows"] ?? ""
        }
    }
    if op == "settings" || op == "check-update" || op == "install-update" {
        result.merge(updates.fields(busy:engine.hasSession)) { _, updated in updated }
    }
    result["version"] = ManualUpdates.version
    result["menu"] = menuEnabled ? "on" : "off"
    display(result)
    return result
}

@Sendable func parse(_ fd: Int32) -> (String,String,String,String)? {
    var raw = Data()
    let sep = Data("\r\n\r\n".utf8)
    var buf = [UInt8](repeating: 0, count: 4096)
    let end = Date().addingTimeInterval(2)
    while raw.count < 8192 && Date() < end {
        let n = recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return nil }
        raw.append(buf, count:n)
        guard let split = raw.range(of: sep) else { continue }
        guard let head = String(data:raw[..<split.lowerBound], encoding:.utf8) else { return nil }
        let lines = head.components(separatedBy:"\r\n")
        let first = lines[0].split(separator:" ")
        guard first.count == 3, first[1].first == "/", first[2].hasPrefix("HTTP/1.") else { return nil }
        let op = String(first[1].dropFirst())
        guard (first[0] == "GET" && reads.contains(op)) || (first[0] == "POST" && writes.contains(op)) else { return nil }
        var headers: [String:String] = [:]
        for line in lines.dropFirst() {
            guard let i = line.firstIndex(of:":") else { return nil }
            let name = line[..<i].lowercased()
            guard headers[name] == nil else { return nil }
            headers[name] = line[line.index(after:i)...].trimmingCharacters(in:.whitespaces)
        }
        guard headers["host"] == "127.0.0.1:" + port,
              headers["origin"] == nil, headers["transfer-encoding"] == nil,
              headers["x-coffee-key"] == key,
              let size = Int(headers["content-length"] ?? "0"), (0...512).contains(size)
        else { return nil }
        let body = raw[split.upperBound...]
        if body.count < size { continue }
        guard body.count == size, let arg = String(data:body, encoding:.utf8),
              !arg.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return (op, arg, op == "status" ? headers["x-coffee-watch"] ?? "" : "",
                headers["x-coffee-icon"] ?? "")
    }
    return nil
}

func serve(_ fd: Int32) {
    defer { close(fd) }
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    var set: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &set, intSize)
    for flag in [SO_RCVTIMEO, SO_SNDTIMEO] {
        setsockopt(fd, SOL_SOCKET, flag, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
    var code = "403 Forbidden", body = Data("{}".utf8)
    if let (op, arg, marker, icon) = parse(fd) {
        if !marker.isEmpty { watch.wait(after: marker) }
        // Take the pointer sample before launching any CLI checks. Only
        // this authenticated, explicit activation may route a widget click.
        let input = op == "widget" ? WidgetClick.sample() : nil
        let result: [String:String] = DispatchQueue.main.sync {
            if op == "widget" {
                guard arg == "on" || arg == "off" else { return [:] }
                activationCount &+= 1
                switch Switchblade.cardAction(input) {
                case .ignore: lastWidgetAction = "cancelled"; return [:]
                case .controls:
                    lastWidgetAction = "controls"
                    Switchblade.openCoffeeControls()
                    return [:]
                case .toggle:
                    guard let input, mugPressGate.accept(input.receivedAt, interval:NSEvent.doubleClickInterval)
                    else { lastWidgetAction = "duplicate"; return [:] }
                    lastWidgetAction = "mug"
                }
            }
            var reply = handle(op, arg)
            if (op == "toggle" || op == "widget"), let problem = reply["error"], !problem.isEmpty {
                Switchblade.showError(problem)
            }
            if !marker.isEmpty { reply["watch"] = watch.next(marker) }
            if marker == "new" {
                if icon == "mug" || icon == "mug.fill" {
                    lastWidgetIcon = icon
                    widgetInstance &+= 1
                }
                startObservingKeepAwake()
            }
            if marker.isEmpty && op == "status" {
                reply["widgetIcon"] = lastWidgetIcon
                reply["widgetInstance"] = String(widgetInstance)
                reply["lastWidgetAction"] = lastWidgetAction
                reply["activationCount"] = String(activationCount)
            }
            return reply
        }
        if let encoded = try? JSONSerialization.data(withJSONObject:result) {
            body = encoded
            code = "200 OK"
        }
    }
    let headers = "HTTP/1.1 \(code)\r\nConnection: close\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: \(body.count)\r\n\r\n"
    var data = Data(headers.utf8)
    data.append(body)
    data.withUnsafeBytes { b in
        var offset = 0
        while offset < b.count {
            let count = send(fd, b.baseAddress!.advanced(by:offset), b.count - offset, 0)
            if count <= 0 { break }
            offset += count
        }
    }
}

let capacity = DispatchSemaphore(value:4)
DispatchQueue.global(qos:.utility).async {
    while true {
        capacity.wait()
        let client = accept(listener, nil, nil)
        if client < 0 { capacity.signal(); if errno == EINTR { continue }; exit(71) }
        _ = fcntl(client, F_SETFD, FD_CLOEXEC)
        DispatchQueue.global(qos:.userInitiated).async {
            defer { capacity.signal() }
            autoreleasepool { serve(client) }
        }
    }
}

signal(SIGTERM, SIG_IGN)
let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue:.main)
stop.setEventHandler { engine.shutdown(); exit(0) }
stop.resume()
engine.tick()
display(engine.handle("status", ""))
var ticks = 0
let timer = Timer(timeInterval:5, repeats:true) { _ in
    guard !reserved else { return }
    engine.tick()
    ticks += 1
    if watch.watching || (menuEnabled && ticks % 3 == 0) {
        display(engine.handle("status", ""))
    } else if engine.hasSession {
        mug.update(true)
    } else {
        // A scheduled session or the built-in switch may change while hidden.
        let state = CoffeeEngine.switchbladeKeepAwake()
        if state != "unknown" { mug.update(state == "on") }
    }
}
timer.tolerance = 0.5
RunLoop.main.add(timer, forMode:.common)
let wake = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification, object:nil, queue:.main) { _ in
    guard !reserved else { return }
    engine.tick()
    display(engine.handle("status", ""))
}
// Start after the listener. A previous updater may still be waiting for
// health while holding the setup lock. Only the login job schedules checks.
if getppid() == 1 && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil {
    let schedule = Timer(timeInterval:3600, repeats:true) { _ in
        updates.automaticCheck { reserved || engine.hasSession }
    }
    schedule.fireDate = Date().addingTimeInterval(2)
    schedule.tolerance = 60
    RunLoop.main.add(schedule,forMode:.common)
}
app.run()
engine.shutdown()
