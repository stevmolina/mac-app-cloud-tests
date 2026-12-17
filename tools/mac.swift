// Small helper for cloud Mac tests.
//   mac post <name> <object>   post a distributed notification (app automation hooks)
//   mac windows [owner]        list on-screen windows as JSON (bounds need no permission)
//   mac click <x> <y>          synthesize a left click at screen point (top-left origin)
//   mac trusted                print whether this process has Accessibility trust
import AppKit
import ApplicationServices
import Foundation

let args = CommandLine.arguments
func out(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }

switch args.count > 1 ? args[1] : "" {
case "post":
    DistributedNotificationCenter.default().postNotificationName(
        NSNotification.Name(args[2]), object: args.count > 3 ? args[3] : nil,
        userInfo: nil, deliverImmediately: true)
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
case "windows":
    let owner = args.count > 2 ? args[2] : nil
    let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    var rows: [[String: Any]] = []
    for w in list {
        let o = w[kCGWindowOwnerName as String] as? String ?? ""
        if let owner, o != owner { continue }
        rows.append([
            "owner": o,
            "name": w[kCGWindowName as String] as? String ?? "",
            "layer": w[kCGWindowLayer as String] as? Int ?? 0,
            "bounds": w[kCGWindowBounds as String] ?? [:],
            "pid": w[kCGWindowOwnerPID as String] as? Int ?? 0,
        ])
    }
    let data = try! JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
    out(String(data: data, encoding: .utf8)!)
case "click":
    let p = CGPoint(x: Double(args[2])!, y: Double(args[3])!)
    let src = CGEventSource(stateID: .hidSystemState)
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(150_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80_000)
    CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    out("clicked \(p.x),\(p.y)")
case "trusted":
    out("AXIsProcessTrusted=\(AXIsProcessTrusted()) screenCapturePreflight=\(CGPreflightScreenCaptureAccess())")
default:
    out("usage: mac post|windows|click|trusted")
    exit(2)
}
