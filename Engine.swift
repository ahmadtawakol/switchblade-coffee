import AppKit
import Foundation
import Darwin
import IOKit.ps
import IOKit.pwr_mgt

/// All calls, including periodic ticks, are serialized on the main thread.
/// Each assertion is a child that watches this helper via caffeinate -w. Neither
/// a launchd restart nor an old session file can give us ownership of another PID.
final class CoffeeEngine {
    private struct Schedule: Codable {
        let from: Int
        let to: Int
        var paused = false
        var skipped: String?
    }
    private struct Settings: Codable {
        var flags = "dmi"
        var days = [String: Schedule]()
        // Missing fields in earlier schedule files mean "off".
        var limit: Int?
        var adapter: Bool?
        var ignoreAC: Bool?
    }
    private struct Session {
        let task: Process
        let end: Date?
        let app: NSRunningApplication?
        let day: String?
    }
    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let url: URL
    private let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private var settings = Settings()
    private var session: Session?
    var hasSession: Bool { session != nil }
    private var configError = ""
    private var tickError = ""
    private var closed = false
    typealias Power = (onAC: Bool, percent: Int?)
    private let readPower: () -> Power?
    private let readAwake: () -> String
    private let stopAwake: () -> Bool
    private var previousAC: Bool?
    private var blockedAt: Int?

    // Read the assertion Switchblade owns. Coffee's own caffeinate children
    // and unrelated display-sleep assertions must never count as this switch.
    static func keepAwakeState(owners: [pid_t], assertions: NSDictionary?) -> String {
        if owners.isEmpty { return "off" }
        guard let assertions else { return "unknown" }
        for pid in owners {
            guard let rows = assertions[NSNumber(value: pid)] as? [NSDictionary] else { continue }
            for row in rows {
                if row[kIOPMAssertionNameKey as String] as? String == "Switchblade Keep Awake",
                   row[kIOPMAssertionTypeKey as String] as? String == (kIOPMAssertionTypePreventUserIdleDisplaySleep as String),
                   let level = row[kIOPMAssertionLevelKey as String] as? NSNumber, level.intValue > 0 {
                    return "on"
                }
            }
        }
        return "off"
    }

    static func switchbladeKeepAwake() -> String {
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: "anomaly.switchblade")
            .filter { !$0.isTerminated }.map { $0.processIdentifier }
        guard !owners.isEmpty else { return "off" }
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let raw else { return "unknown" }
        return keepAwakeState(owners: owners, assertions: raw.takeRetainedValue() as NSDictionary)
    }

    // Only the installed helper supplies a live bridge. Isolated engine tests
    // must never operate the user's running launcher.
    init(directory: URL, powerSource: (() -> Power?)? = nil,
         readAwake: @escaping () -> String = { "off" },
         stopAwake: @escaping () -> Bool = { false }) {
        self.readAwake = readAwake
        self.stopAwake = stopAwake
        readPower = powerSource ?? Self.systemPower
        url = directory.appendingPathComponent("schedule.json")
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: url))
                guard try normalizedFlags(data.flags) == data.flags, Self.validLimit(data.limit),
                      data.days.allSatisfy({ days.contains($0.key) && $0.value.from >= 0
                          && $0.value.from < $0.value.to && $0.value.to <= 1440 })
                else { throw Problem("Invalid settings") }
                settings = data
            } catch {
                configError = "Could not read schedule.json. Existing settings were left untouched."
            }
        }
    }

    private func save(_ next: Settings) throws {
        guard configError.isEmpty else { throw Problem(configError) }
        guard !closed else { throw Problem("Coffee is shutting down.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                               withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(next)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        settings = next
    }

    private func normalizedFlags(_ raw: String) throws -> String {
        let flags = raw.lowercased()
        guard flags.allSatisfy({ "dmis".contains($0) }), flags.contains("d") || flags.contains("i")
        else { throw Problem("Include display (d) or system (i). Optional flags are disk (m) and AC power (s).") }
        return String("dmis".filter { flags.contains($0) })
    }

    private static func systemPower() -> Power? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let state = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
              state == kIOPSACPowerValue || state == kIOPSBatteryPowerValue else { return nil }
        let ac = state == kIOPSACPowerValue
        if let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String:Any],
                      d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int,
                      max > 0, (0...max).contains(current) else { continue }
                return (ac, current * 100 / max)
            }
        }
        return (ac, nil)
    }

    private static func validLimit(_ n: Int?) -> Bool {
        guard let n else { return true }
        return (5...95).contains(n) && n % 5 == 0
    }

    private func powerSetting(_ action: String, _ text: String) throws {
        var next = settings
        if action == "limit" {
            if text == "off" { next.limit = nil }
            else {
                guard let n = Int(text), String(n) == text, Self.validLimit(n)
                else { throw Problem("Choose Off or a battery limit from 5% to 95% in steps of 5%.") }
                next.limit = n
            }
        } else {
            guard text == "on" || text == "off" else { throw Problem("Choose on or off.") }
            if action == "adapter" { next.adapter = text == "on" }
            else { next.ignoreAC = text == "on" }
        }
        try save(next)
        tick()
    }

    private func release(_ owned: Session?) {
        guard let task = owned?.task, task.isRunning else { return }
        task.terminate()
        task.waitUntilExit()
    }

    func shutdown() {
        closed = true
        let old = session
        session = nil
        release(old)
    }

    private func begin(end: Date? = nil, app: NSRunningApplication? = nil, day: String? = nil) throws {
        guard !closed else { throw Problem("Coffee is shutting down.") }
        if let blockedAt { throw Problem("Coffee cannot start while the battery is below \(blockedAt)%.") }
        if app?.isTerminated == true { throw Problem("That app is no longer running.") }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        var args = ["-" + settings.flags, "-w", String(getpid())]
        if let end {
            let seconds = ceil(end.timeIntervalSinceNow)
            guard seconds >= 1, seconds <= Double(Int32.max) else { throw Problem("Choose a future time within range.") }
            args += ["-t", String(Int(seconds))]
        }
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        try task.run()
        guard task.isRunning else { throw Problem("macOS did not start caffeinate.") }
        let old = session
        session = Session(task: task, end: end, app: app, day: day)
        release(old)
    }

    private func dayKey(_ now: Date) -> String {
        days[(Calendar.current.component(.weekday, from: now) + 5) % 7]
    }

    private func stamp(_ now: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private func activeSchedule(_ now: Date) -> (String, Date)? {
        let day = dayKey(now)
        guard let rule = settings.days[day], !rule.paused, rule.skipped != stamp(now) else { return nil }
        let c = Calendar.current
        let minutes = c.component(.hour, from: now) * 60 + c.component(.minute, from: now)
        guard rule.from <= minutes, minutes < rule.to else { return nil }
        let end = rule.to == 1440
            ? c.date(byAdding: .day, value: 1, to: c.startOfDay(for: now))
            : c.date(bySettingHour: rule.to / 60, minute: rule.to % 60, second: 0,
                     of: now, repeatedTimePolicy: .last)
        guard let end, end > now else { return nil }
        return (day, end)
    }

    /// Manual sessions take precedence over automatic ones. Editing, pausing or
    /// expiring a schedule must never terminate a manual replacement.
    func tick() {
        guard !closed else { return }
        tickError = ""
        let automatic = settings.adapter == true
        let power = (automatic || settings.limit != nil) ? readPower() : nil
        // Only a witnessed transition counts. Startup, enabling the preference
        // while plugged in, and resuming after a failed reading are baselines.
        let connected = automatic && previousAC == false && power?.onAC == true
        previousAC = automatic ? power?.onAC : nil
        blockedAt = nil
        if let limit = settings.limit, let power, let percent = power.percent, percent < limit,
           !(power.onAC && settings.ignoreAC == true) {
            blockedAt = limit
            let old = session
            session = nil
            release(old)
            return
        }
        guard session != nil || !settings.days.isEmpty || connected else { return }
        let now = Date()
        let active = activeSchedule(now)
        if let cur = session {
            let obsolete = cur.day != nil && (cur.day != active?.0 || cur.end != active?.1)
            if obsolete || !cur.task.isRunning || cur.app?.isTerminated == true ||
                cur.end.map({ $0 <= now }) == true {
                session = nil
                release(cur)
            }
        }
        if session == nil {
            do {
                if let (day, end) = active { try begin(end: end, day: day) }
                else if connected { try begin() }
            } catch { tickError = error.localizedDescription }
        }
    }

    private func stop() throws {
        var failure: Error?
        if let (day, _) = activeSchedule(Date()) {
            var next = settings
            next.days[day]?.skipped = stamp(Date())
            do { try save(next) }
            catch {
                // Preserve the user's stop request in memory even on disk failure.
                settings = next
                failure = error
            }
        }
        let old = session
        session = nil
        release(old)
        if let failure { throw failure }
    }

    // An explicit user request to stop is the only path that may release
    // the other assertion. Expiration and background checks stay passive.
    private func stopFromUser(_ state: String) throws {
        let released = state == "off" || (state == "on" && stopAwake())
        try stop()
        if !released { throw Problem("Couldn’t confirm Coffee is off. Refresh to check.") }
    }

    private func parseDuration(_ raw: String) throws -> TimeInterval {
        let text = raw.lowercased().filter { !$0.isWhitespace }
        let bad = Problem("Use a duration such as 90, 1h 30m or 45s.")
        guard !text.isEmpty, text.count <= 60 else { throw bad }
        var value = 0, total = 0, digits = false, units = false
        for c in text {
            if c.isASCII, let d = c.wholeNumberValue {
                value = value * 10 + d
                guard value <= Int(Int32.max) else { throw bad }
                digits = true
            } else {
                guard digits, let factor = ["h":3600, "m":60, "s":1][String(c)] else { throw bad }
                total += value * factor
                units = true
                value = 0
                digits = false
            }
        }
        if digits {
            guard !units else { throw bad }
            total = value * 60
        }
        guard total > 0, total <= Int(Int32.max) else { throw bad }
        return TimeInterval(total)
    }

    private func clockMinutes(_ text: String, allowEnd: Bool = false) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.allSatisfy({ $0.isASCII && $0.isNumber }) }),
              let h = Int(parts[0]), let m = Int(parts[1]), m < 60,
              h < 24 || (allowEnd && h == 24 && m == 0) else { return nil }
        return h * 60 + m
    }

    private func parseUntil(_ raw: String) throws -> Date {
        let now = Date()
        let bad = Problem("Use 5pm, 17:30 or a future date such as 2030-04-22 17:30.")
        if raw.contains("-") {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = .current
            f.dateFormat = "yyyy-MM-dd HH:mm"
            guard let date = f.date(from: raw), f.string(from: date) == raw, date > now else { throw bad }
            return date
        }
        var s = raw.lowercased().filter { !$0.isWhitespace }
        let explicit = s.hasSuffix("am") || s.hasSuffix("pm")
        let pm = s.hasSuffix("pm")
        if explicit { s.removeLast(2) }
        guard let mins = clockMinutes(s.contains(":") ? s : s + ":00") else { throw bad }
        var hour = mins / 60
        if explicit {
            guard (1...12).contains(hour) else { throw bad }
            hour = hour % 12 + (pm ? 12 : 0)
        }
        // HH:mm from the menu's native time picker is an unambiguous 24-hour time.
        let fullClock = s.count == 5 && s.contains(":")
        let candidates = !explicit && !fullClock && hour <= 12 && !s.hasPrefix("0") ? [hour % 12, hour % 12 + 12] : [hour]
        let matches = candidates.compactMap { h in
            Calendar.current.nextDate(after: now, matching: DateComponents(hour: h, minute: mins % 60, second: 0),
                                      matchingPolicy: .nextTime)
        }
        guard let end = matches.min() else { throw bad }
        return end
    }

    private func parseDays(_ text: String) throws -> [String] {
        switch text.lowercased() {
        case "daily", "everyday", "all": return days
        case "weekdays": return Array(days.prefix(5))
        case "weekends": return Array(days.suffix(2))
        default:
            let full = ["monday","tuesday","wednesday","thursday","friday","saturday","sunday"]
            let list = text.lowercased().split(separator: ",", omittingEmptySubsequences: false)
            guard !text.isEmpty else { throw Problem("Choose one or more weekdays.") }
            return try list.map { item in
                let d = item.trimmingCharacters(in: .whitespaces)
                guard let i = full.firstIndex(of: d) ?? days.firstIndex(where: { $0.lowercased() == d })
                else { throw Problem("Use Mon,Tue,Wed, weekdays, weekends or daily.") }
                return days[i]
            }
        }
    }

    private func changeSchedule(_ action: String, _ arg: String) throws {
        var next = settings
        if action == "schedule" {
            let args = arg.split(whereSeparator: { $0.isWhitespace })
            guard args.count >= 3, let start = clockMinutes(String(args[args.count - 2])),
                  let end = clockMinutes(String(args[args.count - 1]), allowEnd: true), start < end
            else { throw Problem("Use weekdays 09:00 17:00 with the end later on the same day.") }
            for d in try parseDays(args.dropLast(2).joined(separator: " ")) {
                next.days[d] = Schedule(from: start, to: end)
            }
        } else {
            let targets = try parseDays(arg).filter { settings.days[$0] != nil }
            guard !targets.isEmpty else { throw Problem("No schedule for the selected days.") }
            for d in targets {
                if action == "delete" { next.days.removeValue(forKey: d) }
                else {
                    next.days[d]?.paused = action == "pause"
                    next.days[d]?.skipped = nil
                }
            }
        }
        try save(next)
        tick()
    }

    // Only inspect process names and PIDs. Command lines can contain private data.
    private func externalCount() -> Int? {
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        for _ in 0..<3 {
            var n = 0
            guard sysctl(&mib, 4, nil, &n, nil, 0) == 0 else { return nil }
            var entries = [kinfo_proc](repeating: kinfo_proc(), count: n/stride + 128)
            n = entries.count * stride
            let result = entries.withUnsafeMutableBytes { sysctl(&mib, 4, $0.baseAddress, &n, nil, 0) }
            if result == 0 {
                let owned = session?.task.processIdentifier
                let name = "caffeinate".utf8CString
                var count = 0
                for i in 0..<(n / stride) {
                    var p = entries[i].kp_proc
                    if p.p_pid == owned || p.p_stat == SZOMB { continue }
                    let match = withUnsafeBytes(of: &p.p_comm) { raw in
                        name.withUnsafeBufferPointer { memcmp(raw.baseAddress!, $0.baseAddress!, name.count) == 0 }
                    }
                    if match { count += 1 }
                }
                return count
            }
        }
        return nil
    }

    private func row(_ id: String, _ title: String, _ subtitle: String, _ accessory: String) -> String {
        [id, title, subtitle, accessory].map {
            String($0.prefix(120)).components(separatedBy: .controlCharacters).joined(separator: " ")
        }.joined(separator: "\t")
    }

    private func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes/60, minutes%60) }

    private func scheduleRows() -> String {
        let now = Date()
        return days.compactMap { d -> String? in
            guard let s = settings.days[d] else { return nil }
            let state = s.paused ? "Paused" : s.skipped == stamp(now) ? "Skipped" : session?.day == d ? "Active" : "Scheduled"
            return row(d, d, "\(clock(s.from)) – \(clock(s.to))", state)
        }.joined(separator: "\n")
    }

    private func applications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier > 0 && $0.localizedName != nil
        }.sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func blockers() throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        task.arguments = ["-g", "assertions"]
        task.environment = ["LC_ALL": "C"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let raw = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        guard task.terminationStatus == 0, raw.contains("Assertion status system-wide") else {
            throw Problem("Could not read macOS power assertions.")
        }
        let system = ["PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "InternalPreventSleep"]
        let display = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion", "InternalPreventDisplaySleep", "UserIsActive"]
        let pattern = try NSRegularExpression(pattern: #"^\s*pid (\d+)\((.*?)\):\s*\[.*?\]\s+(\d+:\d+:\d+)\s+(\w+)\s+named:\s*\"(.*?)\"?\s*$"#)
        var rows = [String]()
        let launcherPids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "anomaly.switchblade")
            .map { String($0.processIdentifier) })
        var coffeeSources = Set<String>()
        var duration = ""
        for line in raw.components(separatedBy: .newlines) {
            if line.hasPrefix("Kernel assertions") || line.hasPrefix("Inactive assertions") { break }
            let source = line as NSString
            guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: source.length)) else { continue }
            func field(_ i: Int) -> String { source.substring(with: match.range(at: i)) }
            let pid = field(1), kind = field(4)
            guard system.contains(kind) || display.contains(kind) else { continue }
            let block = display.contains(kind) ? "Display" : "System"
            let builtIn = launcherPids.contains(pid) && kind == "PreventUserIdleDisplaySleep"
                && field(5) == "Switchblade Keep Awake"
            if builtIn || session?.task.processIdentifier == Int32(pid) {
                coffeeSources.insert(block)
                duration = max(duration, field(3))
            } else {
                rows.append(row("\(pid)-\(rows.count)", field(2), field(5), "\(block) · \(field(3))"))
            }
        }
        if !coffeeSources.isEmpty {
            let label = coffeeSources.count == 2 ? "System and display" : coffeeSources.first!
            rows.insert(row("coffee", "Coffee", label, duration), at: 0)
        }
        return rows.joined(separator: "\n")
    }

    private func status(_ error: String) -> [String:String] {
        let keepAwake = readAwake()
        let external = externalCount()
        let count = external ?? 0
        let extra = count > 0 ? "\(count) external" : external == nil ? "External status unknown" : ""
        var title = "Coffee Off", value = "Decaffeinated", detail = "No Coffee session"
        if let cur = session {
            title = "Coffee On"
            var info = [String]()
            if let app = cur.app {
                value = "While \(app.localizedName ?? "app")"
            } else if let end = cur.end {
                let f = DateFormatter()
                f.dateFormat = Calendar.current.isDateInToday(end) ? "HH:mm" : "EEE HH:mm"
                value = "Until " + f.string(from: end)
                let seconds = max(0, Int(ceil(end.timeIntervalSinceNow)))
                let remaining = seconds >= 3600 ? "\(seconds / 3600)h \(seconds % 3600 / 60)m" :
                    seconds >= 60 ? "\((seconds + 59) / 60)m" : "\(seconds)s"
                info.append(remaining + " left")
                if cur.day != nil { info.append("Scheduled") }
            } else { value = "Indefinitely" }
            if !extra.isEmpty { info.append(extra) }
            detail = info.isEmpty ? (settings.flags.contains("d") || keepAwake == "on" ? "Display stays on" : "Mac stays awake") : info.joined(separator: " · ")
        } else if keepAwake == "on" {
            title = "Coffee On"
            value = "Indefinitely"
            detail = extra.isEmpty ? "Display stays on" : extra
        } else if keepAwake == "unknown" {
            title = "Coffee"
            value = "Status unavailable"
            detail = "Try again"
        } else if count > 0 {
            title = "Coffee Ext."
            value = count == 1 ? "1 other process" : "\(count) other processes"
            detail = "Coffee is off"
        } else if external == nil { detail = extra }
        if let blockedAt, title == "Coffee Off" { detail = "Battery below \(blockedAt)%" }
        let failure = !error.isEmpty ? error : !configError.isEmpty ? configError : tickError
        let summary = [title, value, detail].joined(separator: " · ")
        return ["title":title, "value":value, "detail":detail, "summary":summary, "keepAwake":keepAwake,
                "managed":session == nil ? "off" : "on",
                "error":failure, "flags":settings.flags,
                "limit":settings.limit.map(String.init) ?? "off", "adapter":settings.adapter == true ? "on" : "off",
                "ignore-ac":settings.ignoreAC == true ? "on" : "off"]
    }

    func handle(_ action: String, _ arg: String) -> [String:String] {
        if !["limit", "adapter", "ignore-ac"].contains(action) { tick() }
        let text = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: String?
        var failure = ""
        do {
            switch action {
            case "status", "settings": break
            case "limit", "adapter", "ignore-ac": try powerSetting(action, text.lowercased())
            case "start":
                if session != nil || readAwake() != "on" { try begin() }
            case "stop": try stopFromUser(readAwake())
            case "skip": try stop()
            case "toggle", "widget":
                let state = readAwake()
                let active = session != nil || state == "on"
                // Ignore a queued press if a previous click or timer already
                // changed the state shown when the user clicked.
                if action == "widget" && text != (active ? "on" : "off") { break }
                if active { try stopFromUser(state) }
                else if state == "off" { try begin() }
                else { throw Problem("Status unavailable. Refresh to check.") }
            case "for": try begin(end: Date().addingTimeInterval(try parseDuration(text)))
            case "until": try begin(end: parseUntil(text))
            case "while":
                guard let pid = Int32(text), let app = applications().first(where: { $0.processIdentifier == pid })
                else { throw Problem("Choose a running application.") }
                try begin(app: app)
            case "schedule", "pause", "resume", "delete":
                try changeSchedule(action, text)
            case "schedules": rows = scheduleRows()
            case "apps":
                rows = applications().map { row(String($0.processIdentifier), $0.localizedName ?? "App",
                                                $0.bundleIdentifier ?? "", "PID \($0.processIdentifier)") }.joined(separator: "\n")
            case "blockers": rows = try blockers()
            case "options":
                var next = settings
                next.flags = try normalizedFlags(text)
                if next.flags != settings.flags {
                    let before = settings
                    try save(next)
                    if let cur = session {
                        do { try begin(end: cur.end, app: cur.app, day: cur.day) }
                        catch { try save(before); throw error }
                    }
                }
            default: throw Problem("Unknown Coffee action.")
            }
        } catch { failure = error.localizedDescription }
        var response = status(failure)
        response["rows"] = rows
        return response
    }
}
