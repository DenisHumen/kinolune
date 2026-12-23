// SPDX-License-Identifier: MPL-2.0
// QA-018: drives the real Kinolune on a Mac from outside, through the
// accessibility tree. See README.md; kq.sh builds and starts it.

import AppKit
import ApplicationServices
import Foundation

// MARK: - Arguments

var words: [String] = []
var options: [String: String] = [:]
do {
    let valued: Set<String> = ["role", "index", "timeout", "at", "app", "profile", "steps", "expected", "actual", "tail", "quiet"]
    var rest = Array(CommandLine.arguments.dropFirst())
    while !rest.isEmpty {
        let word = rest.removeFirst()
        if word.hasPrefix("--"), word.count > 2 {
            let name = String(word.dropFirst(2))
            options[name] = valued.contains(name) && !rest.isEmpty ? rest.removeFirst() : "yes"
        } else {
            words.append(word)
        }
    }
}
let command = words.isEmpty ? "help" : words.removeFirst()

func fail(_ text: String) -> Never {
    record("FAIL \(text)")
    exit(1)
}

// MARK: - The run

let files = FileManager.default
let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KINOLUNE_QA_DIR"]
    ?? NSHomeDirectory() + "/Library/Caches/kinolune-qa")
let currentLink = root.appendingPathComponent("current")

/// Folder of the open run.
let run: URL? = (try? files.destinationOfSymbolicLink(atPath: currentLink.path)).map { URL(fileURLWithPath: $0) }
/// Home of the tested app: its profile, caches and keychain.
var home: URL? { run?.appendingPathComponent("home") }
var support: URL? { home?.appendingPathComponent("Library/Application Support/app.kinolune") }

func stamp(_ format: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = format
    return formatter.string(from: Date())
}

func append(_ text: String, to name: String, in folder: URL? = run) {
    guard let folder else { return }
    let url = folder.appendingPathComponent(name)
    if !files.fileExists(atPath: url.path) { files.createFile(atPath: url.path, contents: nil) }
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    handle.seekToEndOfFile()
    handle.write(Data((text + "\n").utf8))
    try? handle.close()
}

/// Says it and keeps it in run.log.
func record(_ text: String) {
    print(text)
    append("\(stamp("HH:mm:ss.SSS")) \(text)", to: "run.log")
}

func value(_ name: String) -> String? {
    guard let run, let text = try? String(contentsOf: run.appendingPathComponent(name), encoding: .utf8) else { return nil }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}

func setValue(_ name: String, _ text: String, in folder: URL? = run) {
    try? text.write(to: folder!.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

@discardableResult
func shell(_ arguments: [String], environment: [String: String] = [:]) -> (code: Int32, out: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    guard (try? process.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// The process of this run only, never another Kinolune on the Mac.
func livePid() -> pid_t? {
    guard let text = value("pid"), let pid = pid_t(text), kill(pid, 0) == 0 else { return nil }
    return shell(["ps", "-o", "comm=", "-p", text]).out.contains("Kinolune") ? pid : nil
}

func needPid() -> pid_t {
    guard run != nil else { fail("no open run: kq start") }
    guard let pid = livePid() else { fail("the app is not running") }
    guard window(pid) != nil else { fail("the window is on another desktop: macOS shows nothing of it from here") }
    return pid
}

// MARK: - Start and stop

func isolatedHome(_ home: URL) {
    for name in ["Keychains", "Preferences", "Caches", "Application Support", "Logs"] {
        try? files.createDirectory(at: home.appendingPathComponent("Library/\(name)"), withIntermediateDirectories: true)
    }
    // A keychain of its own: the items of every Kinolune share one name, and
    // the test must not see or replace those of the user.
    let keychain = home.appendingPathComponent("Library/Keychains/login.keychain-db").path
    let own = ["HOME": home.path]
    shell(["security", "create-keychain", "-p", "kinolune-qa", keychain], environment: own)
    shell(["security", "default-keychain", "-s", keychain], environment: own)
    shell(["security", "list-keychains", "-s", keychain], environment: own)
    shell(["security", "set-keychain-settings", keychain], environment: own)
}

func launch() {
    guard let run, let home, let app = value("app") else { fail("no open run") }
    // Logs and crash reports are written only with this file.
    let diagnostics = support!.appendingPathComponent("diagnostics")
    try? files.createDirectory(at: diagnostics, withIntermediateDirectories: true)
    files.createFile(atPath: diagnostics.appendingPathComponent("opt-in").path, contents: nil)

    let out = run.appendingPathComponent("stdout.log")
    if !files.fileExists(atPath: out.path) { files.createFile(atPath: out.path, contents: nil) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/Kinolune")
    process.environment = ProcessInfo.processInfo.environment.merging(
        ["HOME": home.path, "CFFIXED_USER_HOME": home.path]) { $1 }
    process.currentDirectoryURL = home
    if let handle = try? FileHandle(forWritingTo: out) {
        handle.seekToEndOfFile()
        process.standardOutput = handle
        process.standardError = handle
    }
    let front = NSWorkspace.shared.frontmostApplication
    // A window opened next to a full screen one splits that screen in two,
    // and from another desktop macOS gives no accessibility tree.
    if options["front"] == nil, let front, isFullScreen(front.processIdentifier) {
        fail("\(front.localizedName ?? "an app") is in full screen: someone may be watching. Try later or take the screen with --front")
    }
    do { try process.run() } catch { fail("cannot start \(app): \(error.localizedDescription)") }
    setValue("pid", "\(process.processIdentifier)")
    setValue("started", "\(Date().timeIntervalSince1970)")
    let deadline = Date().addingTimeInterval(40)
    while Date() < deadline {
        if livePid() == nil { fail("the app quit at the start, see stdout.log") }
        if window(process.processIdentifier) != nil, tree(process.processIdentifier).count > 3 { break }
        usleep(300_000)
    }
    if let window = window(process.processIdentifier) {
        if attribute(window, "AXFullScreen") == true {
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            sleep(2)
        }
        // The same size in every run.
        var origin = CGPoint(x: 40, y: 40), size = CGSize(width: 1360, height: 860)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    }
    // The work of whoever sits at the Mac stays in front.
    if options["front"] == nil, let front { bringToFront(front.processIdentifier) }
}

func isFullScreen(_ pid: pid_t) -> Bool {
    window(pid).map { attribute($0, "AXFullScreen") == true } ?? false
}

func quit() {
    guard let pid = livePid() else { return }
    NSRunningApplication(processIdentifier: pid)?.terminate()
    let deadline = Date().addingTimeInterval(12)
    while Date() < deadline, livePid() != nil { usleep(200_000) }
    if livePid() != nil {
        record("LOGERR the app did not quit in 12 s, killed")
        kill(pid, SIGKILL)
        usleep(500_000)
    }
}

// MARK: - The screen

struct Item {
    let element: AXUIElement
    let role: String
    let label: String
    let states: [String]
    let frame: CGRect
    let actions: [String]
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func frame(_ element: AXUIElement) -> CGRect {
    var rect = CGRect.zero
    var value: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &value) == .success, let value,
       CFGetTypeID(value) == AXValueGetTypeID() {
        AXValueGetValue(value as! AXValue, .cgRect, &rect)
    }
    return rect
}

func application(_ pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 5)
    return app
}

func window(_ pid: pid_t) -> AXUIElement? {
    let windows: [AXUIElement] = attribute(application(pid), kAXWindowsAttribute) ?? []
    return windows.first { (attribute($0, kAXSubroleAttribute) ?? "") == kAXStandardWindowSubrole } ?? windows.first
}

/// Everything on screen, in reading order. Flutter builds the tree once
/// someone asks for it the way VoiceOver does.
func tree(_ pid: pid_t, all: Bool = false) -> [Item] {
    let app = application(pid)
    AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
    var items: [Item] = []
    func visit(_ element: AXUIElement, _ bounds: CGRect, _ depth: Int) {
        guard depth < 80, items.count < 5000 else { return }
        let role = ((attribute(element, kAXRoleAttribute) as String?) ?? "").replacingOccurrences(of: "AX", with: "").lowercased()
        let texts: [String] = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap {
            if let text: String = attribute(element, $0) { return text }
            if let number: NSNumber = attribute(element, $0), role != "group" { return number.stringValue }
            return nil
        }
        var label: [String] = []
        for text in texts where !text.isEmpty && !label.contains(text) { label.append(text) }
        var states: [String] = []
        if attribute(element, kAXFocusedAttribute) == true { states.append("focused") }
        if attribute(element, kAXSelectedAttribute) == true { states.append("selected") }
        if attribute(element, kAXEnabledAttribute) == false { states.append("disabled") }
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        let rect = frame(element)
        let item = Item(element: element, role: role, label: label.joined(separator: " | ").replacingOccurrences(of: "\n", with: " / "),
                        states: states, frame: rect, actions: names as? [String] ?? [])
        let shown = rect.width > 0 && rect.height > 0 && bounds.intersects(rect)
        if !item.label.isEmpty || !["group", "unknown", "window", ""].contains(role), all || shown { items.append(item) }
        for child in (attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { visit(child, bounds, depth + 1) }
    }
    for window in windows { visit(window, frame(window), 0) }
    return items
}

func describe(_ items: [Item]) -> String {
    items.enumerated().map { index, item in
        let states = item.states.isEmpty ? "" : " {\(item.states.joined(separator: ","))}"
        let press = item.actions.contains(kAXPressAction) ? " *" : ""
        return "#\(index) \(item.role)\(press) \"\(item.label)\"\(states) @\(Int(item.frame.minX)),\(Int(item.frame.minY)) \(Int(item.frame.width))x\(Int(item.frame.height))"
    }.joined(separator: "\n")
}

/// The exact label first, then the start of one, then any place in it.
func find(_ text: String, in items: [Item]) -> [Item] {
    let needle = text.lowercased()
    let wanted = items.filter { options["role"].map($0.role.contains) ?? true }
    let exact = wanted.filter { $0.label.lowercased() == needle }
    if !exact.isEmpty { return exact }
    let start = wanted.filter { $0.label.lowercased().hasPrefix(needle) }
    return start.isEmpty ? wanted.filter { $0.label.lowercased().contains(needle) } : start
}

func target(_ text: String, _ pid: pid_t) -> Item {
    for attempt in 0 ..< 10 {
        let found = find(text, in: tree(pid, all: attempt > 5))
        let index = options["index"].flatMap(Int.init) ?? 0
        // Without an index, what can be pressed goes before a plain text.
        let item = options["index"] == nil ? found.first { $0.actions.contains(kAXPressAction) } ?? found.first
            : (found.indices.contains(index) ? found[index] : nil)
        if let item { return item }
        usleep(300_000)
    }
    shoot("missing")
    fail("not on screen: \"\(text)\"")
}

@discardableResult
func shoot(_ name: String) -> String? {
    guard let run, let pid = livePid() else { return nil }
    let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
    let biggest = mine.max { a, b in
        func area(_ w: [String: Any]) -> Double {
            let bounds = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
            return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
        }
        return area(a) < area(b)
    }
    guard let id = biggest?[kCGWindowNumber as String] as? Int else { return nil }
    let folder = run.appendingPathComponent("screenshots")
    try? files.createDirectory(at: folder, withIntermediateDirectories: true)
    let path = folder.appendingPathComponent("\(stamp("HHmmss"))-\(name).png").path
    // -x: no camera sound; -o: no shadow.
    shell(["screencapture", "-x", "-o", "-l", "\(id)", path])
    return files.fileExists(atPath: path) ? path : nil
}

// MARK: - Input

let keyCodes: [String: CGKeyCode] = [
    "enter": 36, "return": 36, "esc": 53, "escape": 53, "space": 49, "tab": 48, "backspace": 51, "delete": 117,
    "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
    "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
    ",": 43, ".": 47, "/": 44, "[": 33, "]": 30, "-": 27, "=": 24,
]

func press(_ combination: String, _ pid: pid_t) {
    var flags: CGEventFlags = []
    var name = combination.lowercased()
    for (prefix, flag) in [("cmd+", CGEventFlags.maskCommand), ("shift+", .maskShift), ("alt+", .maskAlternate), ("ctrl+", .maskControl)] {
        while let range = name.range(of: prefix) {
            flags.insert(flag)
            name.removeSubrange(range)
        }
    }
    guard let code = keyCodes[name] else { fail("unknown key \(combination)") }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        event?.flags = flags
        event?.postToPid(pid)
        usleep(30000)
    }
}

/// macOS ignores `activate()` from a tool that is not in front itself.
func bringToFront(_ pid: pid_t) {
    AXUIElementSetAttributeValue(application(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    for _ in 0 ..< 30 where NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
}

/// A window that is not in front gets no keys from macOS: take the front for
/// a moment, only after nobody touched the Mac for a while, and give it back
/// with the pointer where it was.
func inFront(_ pid: pid_t, _ body: () -> Void) {
    let front = NSWorkspace.shared.frontmostApplication
    guard front?.processIdentifier != pid else { return body() }
    let anyInput = CGEventType(rawValue: ~0)!
    let quiet = Double(options["quiet"] ?? "45") ?? 45
    let deadline = Date().addingTimeInterval(540)
    while CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) < quiet {
        if Date() > deadline { fail("someone works at the Mac: no quiet \(Int(quiet)) s for the keyboard and the mouse") }
        usleep(500_000)
    }
    let pointer = CGEvent(source: nil)?.location
    bringToFront(pid)
    if let window = window(pid) { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
    body()
    usleep(200_000)
    if let pointer { CGWarpMouseCursorPosition(pointer) }
    if let front { bringToFront(front.processIdentifier) }
}

/// Clicks into a field and types. Flutter shows a value written through
/// accessibility only to accessibility, so these are real keys.
func type(_ text: String, _ pid: pid_t) {
    let fields = tree(pid).filter { $0.role == "textfield" || $0.role == "textarea" }
    let field = options["index"].flatMap(Int.init).flatMap { fields.indices.contains($0) ? fields[$0] : nil }
        ?? fields.first { $0.states.contains("focused") } ?? fields.first
    guard let field else { fail("no text field on screen") }
    inFront(pid) {
        mouse(CGPoint(x: field.frame.midX, y: field.frame.midY))
        usleep(300_000)
        if options["clear"] != nil { press("cmd+a", pid); press("backspace", pid) }
        for character in text {
            var units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                event?.postToPid(pid)
                usleep(8000)
            }
        }
        usleep(300_000)
    }
}

/// Flutter takes a mouse only from the system, so inside `inFront`.
func mouse(_ point: CGPoint, right: Bool = false, double: Bool = false) {
    let button: CGMouseButton = right ? .right : .left
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button)?.post(tap: .cghidEventTap)
    usleep(60000)
    for click in 1 ... (double ? 2 : 1) {
        for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(click))
            event?.post(tap: .cghidEventTap)
            usleep(50000)
        }
    }
}

// MARK: - Health, after every command

func health() {
    guard let run, let support else { return }
    let crashes = support.appendingPathComponent("diagnostics/crashes")
    var seen = Set((value("crashes.seen") ?? "").split(separator: "\n").map(String.init))
    var reports = ((try? files.contentsOfDirectory(at: crashes, includingPropertiesForKeys: nil)) ?? [])
    // What macOS itself wrote about this process.
    let started = Double(value("started") ?? "") ?? 0
    let system = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")
    for url in (try? files.contentsOfDirectory(at: system, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where url.lastPathComponent.hasPrefix("Kinolune-") {
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate?.timeIntervalSince1970 ?? 0
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if created > started, let pid = value("pid"), text.contains("\"pid\" : \(pid)") { reports.append(url) }
    }
    for url in reports where !seen.contains(url.lastPathComponent) {
        seen.insert(url.lastPathComponent)
        record("CRASH report \(url.lastPathComponent)")
        let folder = run.appendingPathComponent("crashes")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.copyItem(at: url, to: folder.appendingPathComponent(url.lastPathComponent))
    }
    setValue("crashes.seen", seen.sorted().joined(separator: "\n"))

    let count = Int(value("log.lines") ?? "") ?? 0
    let lines = appLog()
    for line in lines.dropFirst(min(count, lines.count)) where line.contains("ERROR") || line.contains("\"level\":\"error\"") {
        record("LOGERR \(line.prefix(400))")
    }
    setValue("log.lines", "\(lines.count)")

    guard let pid = livePid() else {
        if value("closed") == nil { record("CRASH the process is gone") }
        return
    }
    let usage = shell(["ps", "-o", "rss=,%cpu=", "-p", "\(pid)"]).out.split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    if usage.count == 2 { append("\(stamp("HH:mm:ss"))\t\((Int(usage[0]) ?? 0) / 1024)\t\(usage[1])\t\(command)", to: "memory.tsv") }
}

func appLog() -> [String] {
    guard let folder = support?.appendingPathComponent("diagnostics"), let all = files.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
    let logs = all.compactMap { $0 as? URL }.filter { ["log", "jsonl", "txt"].contains($0.pathExtension) && !$0.path.contains("/crashes/") }
    return logs.sorted { $0.path < $1.path }.flatMap { url in
        ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
}

/// Lets the page come to rest: the same tree twice.
func settle(_ pid: pid_t) {
    var last = ""
    for _ in 0 ..< 12 {
        usleep(250_000)
        let now = describe(tree(pid))
        if now == last { return }
        last = now
    }
}

// MARK: - Commands

switch command {
case "start":
    if livePid() != nil { fail("a run is open: kq stop") }
    let app = options["app"] ?? "/Applications/Kinolune.app"
    guard files.fileExists(atPath: app + "/Contents/MacOS/Kinolune") else { fail("no app at \(app)") }
    guard AXIsProcessTrusted() else { fail("allow the terminal in System Settings, Privacy & Security, Accessibility") }
    guard CGPreflightScreenCaptureAccess() else { fail("allow the terminal in System Settings, Privacy & Security, Screen Recording") }
    let folder = root.appendingPathComponent("runs/\(stamp("yyyyMMdd-HHmmss"))")
    try! files.createDirectory(at: folder, withIntermediateDirectories: true)
    try? files.removeItem(at: currentLink)
    try! files.createSymbolicLink(at: currentLink, withDestinationURL: folder)
    // `run` was read before the run existed: go on in a new process.
    setValue("app", app, in: folder)
    isolatedHome(folder.appendingPathComponent("home"))
    if let profile = options["profile"] {
        let to = folder.appendingPathComponent("home/Library/Application Support/app.kinolune")
        try? files.createDirectory(at: to, withIntermediateDirectories: true)
        // The library and the preferences only: no accounts, no paired devices.
        shell(["sqlite3", "file:\(profile)/kinolune-core.db?mode=ro", ".backup '\(to.path)/kinolune-core.db'"])
        try? files.copyItem(atPath: profile + "/preferences.json", toPath: to.path + "/preferences.json")
    }
    let next = shell([CommandLine.arguments[0], "launch"] + (options["front"] == nil ? [] : ["--front"]))
    print(next.out, terminator: "")
    print("run: \(folder.path)")
    exit(next.code)
case "launch", "restart":
    if command == "restart" {
        setValue("closed", "yes")
        quit()
    }
    launch()
    if let run { try? files.removeItem(at: run.appendingPathComponent("closed")) }
    record("\(command) pid \(value("pid") ?? "?") \(Bundle(path: value("app") ?? "")?.infoDictionary?["CFBundleShortVersionString"] ?? "")")
case "stop":
    guard let run else { fail("no open run") }
    health()
    setValue("closed", "yes")
    quit()
    let log = (try? String(contentsOf: run.appendingPathComponent("run.log"), encoding: .utf8)) ?? ""
    let lines = log.split(separator: "\n")
    let memory = (value("memory.tsv") ?? "").split(separator: "\n").compactMap { Int($0.split(separator: "\t")[1]) }
    let report = """
    # Run \(run.lastPathComponent)
    - steps: \(lines.count)
    - CRASH: \(lines.filter { $0.contains(" CRASH ") }.count), LOGERR: \(lines.filter { $0.contains(" LOGERR ") }.count), FAIL: \(lines.filter { $0.contains(" FAIL ") }.count)
    - memory, MB: first \(memory.first ?? 0), most \(memory.max() ?? 0), last \(memory.last ?? 0)
    """
    setValue("report.md", report)
    try? files.removeItem(at: currentLink)
    print(report)
    print("the profile of the user was not touched; the one of the test: \(run.path)/home")
case "status":
    let pid = needPid()
    print("pid \(pid), " + shell(["ps", "-o", "etime=,rss=,%cpu=", "-p", "\(pid)"]).out.trimmingCharacters(in: .whitespacesAndNewlines) + " (time, KB, % CPU)")
    health()
case "tree":
    let text = describe(tree(needPid(), all: options["all"] != nil))
    print(text)
case "texts":
    let text = tree(needPid(), all: options["all"] != nil).map(\.label).filter { !$0.isEmpty }.joined(separator: "\n")
    if let name = words.first, let run {
        let folder = run.appendingPathComponent("texts")
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        setValue("\(name).txt", text, in: folder)
    }
    print(text)
case "find":
    print(describe(find(words.joined(separator: " "), in: tree(needPid(), all: true))))
case "click":
    let pid = needPid()
    let text = words.joined(separator: " ")
    var item = target(text, pid)
    if let window = window(pid), !frame(window).contains(CGPoint(x: item.frame.midX, y: item.frame.midY)) {
        AXUIElementPerformAction(item.element, "AXScrollToVisible" as CFString)
        settle(pid)
        item = target(text, pid)
    }
    let byMouse = options["mouse"] != nil || options["right"] != nil || options["double"] != nil || !item.actions.contains(kAXPressAction)
    record("click \"\(item.label)\" [\(byMouse ? "mouse" : "press")]")
    if byMouse {
        inFront(pid) {
            mouse(CGPoint(x: item.frame.midX, y: item.frame.midY), right: options["right"] != nil, double: options["double"] != nil)
        }
    } else {
        AXUIElementPerformAction(item.element, kAXPressAction as CFString)
    }
    settle(pid)
    health()
case "clickxy":
    let pid = needPid()
    guard words.count == 2, let x = Double(words[0]), let y = Double(words[1]), let window = window(pid) else { fail("clickxy <x> <y>") }
    record("clickxy \(x) \(y)")
    inFront(pid) { mouse(CGPoint(x: frame(window).minX + x, y: frame(window).minY + y), right: options["right"] != nil, double: options["double"] != nil) }
    settle(pid)
    health()
case "type":
    let pid = needPid()
    record("type \"\(words.joined(separator: " "))\"")
    type(words.joined(separator: " "), pid)
    settle(pid)
    health()
case "key":
    let pid = needPid()
    record("key \(words.joined(separator: " "))")
    inFront(pid) { for word in words { press(word, pid) } }
    settle(pid)
    health()
case "scroll":
    let pid = needPid()
    let amount = Int32(words.dropFirst().first ?? "5") ?? 5
    guard let window = window(pid) else { fail("no window") }
    var point = CGPoint(x: frame(window).midX, y: frame(window).midY)
    if let at = options["at"] {
        let item = target(at, pid)
        point = CGPoint(x: item.frame.midX, y: item.frame.midY)
    }
    record("scroll \(words.first ?? "down") \(amount)")
    inFront(pid) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        for _ in 0 ..< amount {
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: words.first == "up" ? 120 : -120, wheel2: 0, wheel3: 0)?
                .post(tap: .cghidEventTap)
            usleep(40000)
        }
    }
    settle(pid)
    health()
case "wait":
    let pid = needPid()
    let text = words.joined(separator: " ")
    let gone = options["gone"] != nil
    let started = Date()
    let deadline = started.addingTimeInterval(Double(options["timeout"] ?? "20") ?? 20)
    while find(text, in: tree(pid)).isEmpty != gone {
        if livePid() == nil { health(); exit(1) }
        if Date() > deadline {
            shoot("wait")
            fail("wait \"\(text)\"\(gone ? " gone" : "") for \(Int(-started.timeIntervalSinceNow)) s")
        }
        usleep(300_000)
    }
    record(String(format: "wait \"%@\"%@ ok %.1f s", text, gone ? " gone" : "", -started.timeIntervalSinceNow))
    health()
case "shot":
    guard let path = shoot(words.first ?? "shot") else { fail("no screenshot") }
    print(path)
case "note":
    guard words.count >= 2 else { fail("note P0|P1|P2 <title>") }
    let path = shoot("note") ?? "-"
    append("## [\(words[0])] \(words.dropFirst().joined(separator: " "))\n- steps: \(options["steps"] ?? "-")\n- expected: \(options["expected"] ?? "-")\n- actual: \(options["actual"] ?? "-")\n- screenshot: \(path)\n", to: "findings.md")
    record("note \(words.joined(separator: " "))")
case "logs":
    print(appLog().suffix(Int(options["tail"] ?? "40") ?? 40).joined(separator: "\n"))
default:
    print("kq start [--app path] [--profile dir] | stop | restart | status | tree [--all] | texts [name] | find <text> | click <text> [--role r] [--index n] [--mouse] [--right] [--double] | clickxy x y | type <text> [--index n] [--clear] | key <keys> | scroll up|down [n] [--at text] | wait <text> [--timeout s] [--gone] | shot [name] | note P1 <title> --steps --expected --actual | logs [--tail n]")
}
