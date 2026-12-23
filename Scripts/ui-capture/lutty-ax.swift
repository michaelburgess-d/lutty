// Accessibility driver for Scripts/ui-capture/lutty_ui.py. AX actions do not activate the target app.
// usage: lutty-ax PID dump [maxDepth]
//        lutty-ax PID list|actions REGEX            REGEX matches "role|title|description|identifier|h=help|v=value|@x,y wxh[|disabled]"
//        lutty-ax PID press|menu REGEX [index]      AXPress / AXShowMenu on the index-th match
//        lutty-ax PID repeat REGEX COUNT MS         AXPress the first match COUNT times, one every MS, walking the tree once
//        lutty-ax PID perform REGEX ACTION [index]  any action whose name contains ACTION (custom actions too)
//        lutty-ax PID set REGEX VALUE [index]       set AXValue (number for sliders, text + confirm for fields)
import ApplicationServices
import Foundation
setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
let pid = pid_t(args[1])!
let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 10)
func attr(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
func str(_ e: AXUIElement, _ a: String) -> String { if let s = attr(e, a) as? String { return s }; return "" }
func frame(_ e: AXUIElement) -> CGRect {
  var p = CGPoint.zero, s = CGSize.zero
  if let v = attr(e, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
  if let v = attr(e, kAXSizeAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
  let r = CGRect(origin: p, size: s)  // some SwiftUI elements report non-finite geometry; Int() would trap on it
  return [r.minX, r.minY, r.width, r.height].allSatisfy { $0.isFinite && abs($0) < 1e7 } ? r : .zero
}
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func label(_ e: AXUIElement) -> String {
  let r = str(e, kAXRoleAttribute), t = str(e, kAXTitleAttribute), d = str(e, kAXDescriptionAttribute), i = str(e, "AXIdentifier"), h = str(e, kAXHelpAttribute)
  var v = ""; if let vv = attr(e, kAXValueAttribute) { v = "\(vv)" }; if v.count > 40 { v = String(v.prefix(40)) }
  // SwiftUI sliders keep the spoken value ("0.0 dB") apart from the number.
  let spoken = str(e, "AXValueDescription"); if !spoken.isEmpty, spoken != v { v = v.isEmpty ? String(spoken.prefix(40)) : "\(v) (\(spoken.prefix(40)))" }
  let f = frame(e)
  let h1 = h.replacingOccurrences(of: "\n", with: " ⏎ ")
  v = v.replacingOccurrences(of: "\n", with: " ")
  let off = (attr(e, kAXEnabledAttribute) as? Bool) == false ? "|disabled" : ""  // last, so existing patterns still match
  return "\(r)|\(t)|\(d)|\(i)|h=\(h1)|v=\(v)|@\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))\(off)"
}
var all: [(Int, AXUIElement, String)] = []
func walk(_ e: AXUIElement, _ d: Int, _ maxD: Int) {
  all.append((d, e, label(e)))
  if d >= maxD { return }
  for c in children(e) { walk(c, d + 1, maxD) }
}
let cmd = args[2]
var roots: [AXUIElement] = []
for attempt in 0..<20 {  // the app can be too busy to answer for a moment (e.g. right after expanding every section)
  roots = (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
  if !roots.isEmpty { break }
  usleep(useconds_t(250_000 + attempt * 50_000))
}
if cmd == "dump" {
  let maxD = args.count > 3 ? Int(args[3])! : 40
  for w in roots { walk(w, 0, maxD) }
  for (d, _, l) in all { print(String(repeating: " ", count: d) + l) }
  exit(0)
}
for w in roots { walk(w, 0, 60) }
let pat = args[3]
let matches = all.filter { $0.2.range(of: pat, options: [.regularExpression]) != nil }
if cmd == "actions" { for (i, m) in matches.enumerated() { var names: CFArray?; AXUIElementCopyActionNames(m.1, &names); print(i, ((names as? [String]) ?? []).map { $0.replacingOccurrences(of: "\n", with: " ") }, m.2) }; exit(0) }
if cmd == "list" { for (i, m) in matches.enumerated() { print(i, m.2) }; exit(0) }
if cmd == "repeat" {  // walking the tree costs the app far more than a press, so a paced run looks the control up once
  guard let el = matches.first?.1, let count = Int(args[4]), let pace = Double(args[5]) else { print("NOMATCH \(pat)"); exit(2) }
  let start = Date()
  var failed = 0
  for i in 0..<count {
    let wait = start.addingTimeInterval(Double(i) * pace / 1000).timeIntervalSinceNow
    if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    if AXUIElementPerformAction(el, kAXPressAction as CFString) != .success { failed += 1 }
  }
  print("pressed \(count) failed \(failed) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
  exit(failed == 0 ? 0 : 4)
}
let idxArg = (cmd == "perform" || cmd == "set") ? 5 : 4
let idx = args.count > idxArg ? Int(args[idxArg])! : 0
guard idx < matches.count else { print("NOMATCH \(pat) (\(matches.count))"); exit(2) }
let el = matches[idx].1
if cmd == "set" {  // set REGEX VALUE [index]: numeric values become numbers (sliders), others strings (fields)
  let raw = args[4]
  let value: CFTypeRef = Double(raw).map { $0 as NSNumber } ?? (raw as NSString)
  let err = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, value)
  if Double(raw) == nil { AXUIElementPerformAction(el, kAXConfirmAction as CFString) }
  print("set \(raw) -> \(err.rawValue) on \(matches[idx].2)")
  exit(err == .success ? 0 : 4)
}
var action = cmd == "menu" ? "AXShowMenu" : (cmd == "press" ? kAXPressAction : cmd)
if cmd == "perform" {
  var names: CFArray?; AXUIElementCopyActionNames(el, &names)
  guard let found = ((names as? [String]) ?? []).first(where: { $0.contains(args[4]) }) else { print("NOACTION \(args[4])"); exit(3) }
  action = found
}
let err = AXUIElementPerformAction(el, action as CFString)
print("\(action) -> \(err.rawValue) on \(matches[idx].2)")
