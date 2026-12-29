import AppKit
import Foundation

func sample(_ point: CGPoint, age: Double = 0.033, key: Double = 10, pressed: Bool = false) -> WidgetClick {
    WidgetClick(point:point, keyboardActivation:WidgetClick.keyboardLikely(mouseAge:age,keyAge:key,pressed:pressed),receivedAt:10)
}
func widgetRow(_ x: Double, _ y: Double, _ width: Double) -> [String:Any] {
    ["rect":[x,y,width,36.0] as [NSNumber], "key":"widget:plugin", "role":"widget",
     "label":"Coffee On","disabled":false,"offscreen":false]
}
func root(_ rows: [[String:Any]]) -> [String:Any] {
    ["visible":true, "mode":"root", "query":"","actions_open":false,"elements":rows]
}
var checks=0
for scale in [0.90,1.0,1.15,1.30] {
    for origin in [CGPoint(x:300,y:200),CGPoint(x:-1452,y:-660),CGPoint(x:2030,y:93)] {
        let panel=CGRect(origin:origin,size:CGSize(width:round(scale*750.0),height:round(scale*102.0)))
        for (x,w) in [(12.0,726.0),(379.0,359.0),(466.0,272.0),(501.5,236.5)] {
            let card=WidgetClick.card(in:root([widgetRow(x,56,w)]))!
            func point(_ dx:Double,_ dy:Double)->CGPoint{
                CGPoint(x:origin.x+scale*(card.minX+dx),y:origin.y+scale*(card.minY+dy))
            }
            let center=point(18,18)
            for x in [9.0,18,27] {
                for y in [9.0,18,27] { precondition(sample(point(x,y)).isMug(panel:panel,card:card)) }
            }
            for p in [point(-1,17),point(37,18),point(39,18),point(w/2,18),point(w-1,18),point(18,37)] {
                precondition(!sample(p).isMug(panel:panel,card:card))
            }
            precondition(sample(center,age:2).isMug(panel:panel,card:card))
            precondition(!sample(center,key:0.001).isMug(panel:panel,card:card))
            precondition(sample(center,age:0,key:0).isMug(panel:panel,card:card))
            checks += 1
        }
    }
}

let row=widgetRow(379,56,359)
var other=row; other["label"]="Other"
var hidden=widgetRow(379,12,359); hidden["offscreen"]=true
var disabled=row; disabled["disabled"]=true
for r in [root([row,row]),root([other]),root([hidden]),root([disabled]),root([])]{
    precondition(WidgetClick.card(in:r)==nil)
}
for (key, value) in [("query","Hello" as Any),("visible",false as Any),("actions_open",true as Any),("mode","plugin" as Any)]{
    var r=root([row]);r[key]=value
    precondition(WidgetClick.card(in:r)==nil)
}
var gate=MugPressGate()
precondition(gate.accept(0.2,interval:0.5))
precondition(!gate.accept(0.28,interval:0.5))
precondition(!gate.accept(0.29,interval:0.5))
precondition(gate.accept(1,interval:0.5))
print("Passed",checks,"card layouts, keyboard, missing/zero timestamps, stale event, edge, visibility and double-click checks")

let example = CGRect(x:300, y:200, width:750, height:102)
func window(_ rect:CGRect, _ pid:Int32, layer:Int = 25) -> [String:Any] {
    [kCGWindowBounds as String:rect.dictionaryRepresentation, kCGWindowLayer as String:layer,
     kCGWindowOwnerPID as String:NSNumber(value:pid)]
}
let deviceCard=WidgetClick.card(in:root([row]))!
let pointer=CGPoint(x:697,y:274)
for age in [0,0.02,0.401,23.5,100,Double.infinity] {
    let click=sample(pointer,age:age,key:0)
    let background = window(example,1000)
    let elsewhere = window(example.offsetBy(dx:1400,dy:0),55)
    let visible = window(example,55,layer:10)
    let owner = click.panel(in:[background,elsewhere,visible],pid:55)
    precondition(owner == example && click.isMug(panel:owner!,card:deviceCard))
    precondition(click.panel(in:[elsewhere,background],pid:55)==nil)
    precondition(click.panel(in:[visible,visible],pid:55)==nil)
    precondition(!sample(CGPoint(x:850,y:274),age:age,key:0).isMug(panel:example,card:deviceCard))
}
precondition(sample(pointer,age:10,key:0.02,pressed:true).isMug(panel:example,card:deviceCard))
precondition(!sample(pointer,age:10,key:0.02).isMug(panel:example,card:deviceCard))
var clipped=widgetRow(379,45,359)
clipped["offscreen"]=true
let visiblePart=WidgetClick.card(in:root([clipped]))!
precondition(sample(CGPoint(x:697,y:261)).isMug(panel:example,card:visiblePart))
precondition(!sample(CGPoint(x:697,y:253)).isMug(panel:example,card:visiblePart))
print("Passed example root frame, missing mouse timestamps, ambiguous windows and scroll clipping")

// Regression: the old rule rejected this activation inside the mug because
// the system's last hardware event was older than the launcher activation.
let noFreshEvent = sample(CGPoint(x:697.2,y:274.1),age:30,key:20)
precondition(noFreshEvent.isMug(panel:example,card:deviceCard))
let sameTimingBody = sample(CGPoint(x:850,y:274.1),age:30,key:20)
precondition(!sameTimingBody.isMug(panel:example,card:deviceCard))
print("Mug and text with identical stale timestamps take different paths")
