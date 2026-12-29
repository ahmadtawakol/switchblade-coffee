import AppKit
import Foundation
let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:base,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
defer { try? FileManager.default.removeItem(at:base) }
let marker = base.appendingPathComponent(".switchblade-coffee")
let path = base.appendingPathComponent("switchblade.toml")
let initial = try String(contentsOfFile:"plugin/switchblade.toml",encoding:.utf8) + "\n# user comment\n"
func read() -> String { (try? String(contentsOf:path,encoding:.utf8)) ?? "" }
func inode() -> NSNumber { try! FileManager.default.attributesOfItem(atPath:path.path)[.systemFileNumber] as! NSNumber }
var refreshes = 0
let mug = CoffeeMug(directory:base, didChange: {refreshes += 1})
try initial.write(to:path,atomically:true,encoding:.utf8)
mug.update(true)
precondition(read()==initial && refreshes == 0)
try "local.switchblade.coffee".write(to:marker,atomically:true,encoding:.utf8)
mug.update(CoffeeMug.active(title:"Coffee On"))
let filled = initial.replacingOccurrences(of:"1.6.0+off",with:"1.6.0+on").replacingOccurrences(of:"icon = \"mug\"",with:"icon = \"mug.fill\"")
precondition(read()==filled && filled != initial)
let originalInode=inode()
for _ in 0..<20 { mug.update(true) }
mug.update(CoffeeMug.active(title:"Coffee"))
precondition(inode()==originalInode && refreshes == 1)
mug.update(CoffeeMug.active(title:"Coffee Off"))
precondition(read()==initial)
mug.update(true)
mug.update(CoffeeMug.active(title:"Coffee Ext."))
precondition(read()==initial)
let unrelated = initial.replacingOccurrences(of:"slug = \"coffee\"",with:"slug = \"unrelated\"")
try unrelated.write(to:path,atomically:true,encoding:.utf8)
mug.update(true)
precondition(read()==unrelated && refreshes == 4)
let apps = base.appendingPathComponent("Applications")
precondition(!CoffeeMug.signalCatalog(in:apps))
try FileManager.default.createDirectory(at:apps,withIntermediateDirectories:false)
let existing = apps.appendingPathComponent("Keep.app")
try Data("Unchanged".utf8).write(to:existing)
precondition(CoffeeMug.signalCatalog(in:apps))
let contents = try FileManager.default.contentsOfDirectory(atPath:apps.path)
let after = try Data(contentsOf:existing)
precondition(contents == ["Keep.app"] && after == Data("Unchanged".utf8))
let link = base.appendingPathComponent("alias")
try FileManager.default.createSymbolicLink(at:link,withDestinationURL:apps)
precondition(!CoffeeMug.signalCatalog(in:link))
print("Catalog notification occurs only on transitions. No files left behind.")
func draw(_ symbol:String) -> Int {
    let icon=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)!.withSymbolConfiguration(.init(pointSize:14,weight:.medium))!
    let bitmap=NSBitmapImageRep(data:icon.tiffRepresentation!)!
    var count=0
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x:x,y:y)?.alphaComponent ?? 0)>0.1 { count += 1 }
    }
    return count
}
let outline=draw("mug"), solid=draw("mug.fill")
precondition(outline>0 && solid>outline)
print("Mug transitions, unchanged-state writes, scope guards and preserved settings passed. Native 14 pt rendering: outline \(outline), filled \(solid) pixels.")
