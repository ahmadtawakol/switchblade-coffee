import AppKit
import Foundation
import Darwin

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let dir = root.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at:dir) }
let e = CoffeeEngine(directory:dir)
defer { e.shutdown() }
signal(SIGTERM, SIG_IGN)
let marker = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
marker.setEventHandler { e.shutdown(); exit(0) }
marker.resume()
@discardableResult func check(_ action:String, _ arg:String = "", on:Bool? = nil, error:Bool = false) -> [String:String] {
    let r = e.handle(action,arg)
    precondition((r["error"] != "") == error, "\(action): \(r["error"] ?? "missing error field")")
    precondition(on == nil || (r["title"] == "Coffee On") == on, "\(action): \(r["title"] ?? "")")
    return r
}
let off = check("status", on:false)
precondition(off["flags"] == "dmi")
if CommandLine.arguments.contains("--crash") {
    check("start",on:true)
    sleep(2)
    _exit(0)
}
for s in ["-1", "9h15", "1.5", "", "0", "6h 1e", "999999999999"] {
    check("for",s,on:false,error:true)
}
for s in ["25:49","3:74pm","77","21pm","2020-01-01 12:45"] {
    check("until",s,on:false,error:true)
}
check("while","-1",on:false,error:true)
check("options","ms",on:false,error:true)
check("schedule","Mon 12:00 08:00",on:false,error:true)
print("Invalid inputs refused")
check("start",on:true)
check("toggle",on:false)
check("toggle",on:true)
check("for","90",on:true)
check("for","1h 30m",on:true)
check("until","17:30",on:true)
check("until","5pm",on:true)
let now = Date()
let target = now.addingTimeInterval(3600)
let df = DateFormatter()
df.dateFormat = "yyyy-MM-dd HH:mm"
check("until",df.string(from:target),on:true)
print("Manual start, toggle, duration, until and replacement passed")
let apps = check("apps")
if let first = apps["rows"]?.split(separator:"\n").first, let pid = first.split(separator:"\t").first {
    check("while",String(pid),on:true)
    print("Running app binding passed")
}
check("for","2s",on:true)
Thread.sleep(forTimeInterval:0.14)
let rows = check("blockers")["rows"] ?? ""
precondition(rows.contains("Coffee"),"Couldn't find assertion")
print("Sleep blocker check passed")
Thread.sleep(forTimeInterval:2.15)
check("status", on:false)
print("Expiry passed")
check("schedule","daily 00:00 24:00",on:true)
let all = check("schedules")["rows"]!.split(separator:"\n")
precondition(all.count==7)
check("stop",on:false)
check("status",on:false)
let schedule = check("schedules")["rows"]!
precondition(schedule.contains("Skipped"))
let e2 = CoffeeEngine(directory:dir)
precondition(e2.handle("status","")["title"] != "Coffee On")
e2.shutdown()
check("resume","daily",on:true)
check("for","30m",on:true)
check("pause","daily",on:true)
check("stop",on:false)
check("resume","daily",on:true)
check("delete","daily",on:false)
precondition(check("schedules")["rows"] == "")
print("Schedule start/stop/skip, persistence, manual priority and deletion passed")
check("start",on:true)
let updated = check("options","i",on:true)
precondition(updated["flags"] == "i")
check("stop",on:false)
let ext = Process()
ext.executableURL = URL(fileURLWithPath:"/usr/bin/caffeinate")
ext.arguments = ["-i","-t","10","-w",String(getpid())]
try ext.run()
Thread.sleep(forTimeInterval:0.1)
precondition(check("status")["title"]=="Coffee Ext.")
check("start",on:true)
precondition(check("stop")["title"]=="Coffee Ext.")
precondition(ext.isRunning)
ext.terminate()
ext.waitUntilExit()
print("External process preserved")

func readBuiltIn(_ rows: [Int: [[String:Any]]], owners: [pid_t] = [55]) -> String {
    CoffeeEngine.keepAwakeState(owners:owners, assertions:rows as NSDictionary)
}
let item: [String:Any] = ["AssertName":"Switchblade Keep Awake", "AssertType":"PreventUserIdleDisplaySleep", "AssertLevel":255]
precondition(readBuiltIn([55:[item]]) == "on")
precondition(readBuiltIn([55:[item]], owners:[12,55]) == "on")
precondition(readBuiltIn([56:[item]]) == "off")
precondition(readBuiltIn([55:[item]], owners:[]) == "off")
for (k,v) in [("AssertLevel",0 as Any), ("AssertType","PreventUserIdleSystemSleep" as Any), ("AssertName","Some other app" as Any)] {
    var wrong = item
    wrong[k] = v
    precondition(readBuiltIn([55:[wrong]]) == "off")
    precondition(readBuiltIn([55:[wrong,item]]) == "on")
}
precondition(CoffeeEngine.keepAwakeState(owners:[55],assertions:nil) == "unknown")
print("Verified ownership, type, name, level, and unavailable-state handling for Keep Awake")

// Exercise the unified controls without ever touching the user's launcher.
let isolated = dir.appendingPathComponent("unified")
var native = "on", releases = 0
var succeeds = true
let unified = CoffeeEngine(directory: isolated, readAwake: { native }, stopAwake: {
    releases += 1
    if succeeds { native = "off" }
    return succeeds
})
defer { unified.shutdown() }
let fields = ["title","value","detail","summary"]
func appear(_ item: [String:String]) -> [String] { fields.map { item[$0]! } }
let first = unified.handle("status", "")
precondition(first["title"] == "Coffee On" && first["managed"] == "off" && first["value"] == "Indefinitely")
precondition(!first["summary"]!.contains("Switchblade") && !first["summary"]!.contains("Keep Awake"))
let repeated = unified.handle("start", "")
precondition(repeated["managed"] == "off" && appear(repeated) == appear(first))
for action in ["status","settings","apps","schedules","blockers"] { _ = unified.handle(action, "") }
precondition(releases == 0)
precondition(unified.handle("toggle", "")["title"] == off["title"] && releases == 1)
let started = unified.handle("toggle", "")
precondition(appear(started) == appear(first) && started["managed"] == "on")
native = "on"
precondition(appear(unified.handle("status", "")) == appear(first))
let timed = unified.handle("for", "1s")
precondition(timed["value"]!.hasPrefix("Until") && releases == 1)
Thread.sleep(forTimeInterval: 1.12)
precondition(appear(unified.handle("status", "")) == appear(first) && releases == 1)
precondition(unified.handle("for", "3m")["managed"] == "on")
let stopped = unified.handle("stop", "")
precondition(stopped["title"] == off["title"] && stopped["managed"] == "off" && releases == 2)
precondition(unified.handle("stop", "")["title"] == off["title"] && releases == 2)
native = "unknown"
precondition(unified.handle("status", "")["value"] == "Status unavailable")
precondition(unified.handle("toggle", "")["error"] != "" && releases == 2)
native = "on"; succeeds = false
let failed = unified.handle("stop", "")
precondition(failed["title"] == "Coffee On" && failed["error"] != "" && releases == 3)
unified.shutdown()
precondition(releases == 3 && native == "on")
print("Unified UI, explicit stop, toggle, read-only refresh, timed expiry, failed stop and unknown state passed")

let mugDir=dir.appendingPathComponent("mug")
let clicks = CoffeeEngine(directory:mugDir)
defer { clicks.shutdown() }
precondition(clicks.handle("widget", "on")["managed"] == "off")
precondition(clicks.handle("widget", "off")["managed"] == "on")
precondition(clicks.handle("widget", "off")["managed"] == "on")
precondition(clicks.handle("widget", "invalid")["managed"] == "on")
precondition(clicks.handle("widget", "on")["managed"] == "off")
precondition(clicks.handle("widget", "on")["managed"] == "off")
print("Verified widget activation and duplicate / stale state protection")
