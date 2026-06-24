import Cocoa
import ApplicationServices

let vscodeBundleIDs: Set<String> = [
    "com.microsoft.VSCode",
    "com.microsoft.VSCodeInsiders",
    "com.visualstudio.code.oss"
]

// The Claude Code VS Code extension renders permission prompts as a button
// titled exactly "1 Yes" (with "2 ..." / "3 No" siblings). Matching this
// specific button title is far more reliable than scanning chat text, since
// ordinary conversation content never contains a real AXButton with this title.
let yesButtonPattern = #"^1\s+Yes\b"#

final class PromptWatcherApp: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var toggleMenuItem: NSMenuItem?
    var timer: Timer?
    var isRunning = false
    var lastPressTime: [pid_t: Date] = [:]

    let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/PromptWatcher.log")

    func applicationDidFinishLaunching(_ notification: Notification) {
        requestAccessibilityPermission()
        setupStatusItem()
        log("PromptWatcher launched")
    }

    func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeRetainedValue() as String
        let opts: [String: Any] = [key: true]
        AXIsProcessTrustedWithOptions(opts as CFDictionary)
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.title = "⏸"

        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Start Watching", action: #selector(toggleWatching), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        toggleMenuItem = toggleItem

        menu.addItem(NSMenuItem.separator())
        let logItem = NSMenuItem(title: "Open Log", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let dumpItem = NSMenuItem(title: "Dump AX Tree (debug)", action: #selector(dumpAXTree), keyEquivalent: "")
        dumpItem.target = self
        menu.addItem(dumpItem)

        let liveDumpItem = NSMenuItem(title: "Live Dump for 20s (debug)", action: #selector(startLiveDump), keyEquivalent: "")
        liveDumpItem.target = self
        menu.addItem(liveDumpItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc func toggleWatching() {
        isRunning.toggle()
        if isRunning {
            statusItem.button?.title = "▶"
            toggleMenuItem?.title = "Stop Watching"
            log("Watching started")
            timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                self?.poll()
            }
        } else {
            statusItem.button?.title = "⏸"
            toggleMenuItem?.title = "Start Watching"
            log("Watching stopped")
            timer?.invalidate()
            timer = nil
        }
    }

    @objc func openLog() {
        NSWorkspace.shared.open(logURL)
    }

    @objc func startLiveDump() {
        log("=== LIVE DUMP START (every 1s for 20s) ===")
        var tick = 0
        var liveTimer: Timer?
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            tick += 1
            self?.performAXDump(tag: "tick \(tick)", budget: 12000)
            if tick >= 20 {
                t.invalidate()
                self?.log("=== LIVE DUMP END ===")
            }
        }
        _ = liveTimer
    }

    @objc func dumpAXTree() {
        performAXDump(tag: "manual", budget: 60000)
    }

    func performAXDump(tag: String, budget budgetSize: Int = 60000) {
        guard AXIsProcessTrusted() else {
            log("Dump requested but accessibility permission not granted")
            return
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            guard let bid = $0.bundleIdentifier else { return false }
            return vscodeBundleIDs.contains(bid)
        }
        log("=== AX TREE DUMP START [\(tag)] ===")
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            guard let window = copyAttribute(axApp, kAXFocusedWindowAttribute as String) else { continue }
            let title = (copyAttribute(window as! AXUIElement, kAXTitleAttribute as String) as? String) ?? "window"
            log("--- [\(tag)] pid \(app.processIdentifier) focused window: \(title) ---")
            var budget = budgetSize
            let lines = dumpRoles(from: window as! AXUIElement, depth: 0, budget: &budget)
            log(lines.joined(separator: "\n"))
            log("(nodes remaining in budget: \(budget) / \(budgetSize))")
        }
        log("=== AX TREE DUMP END [\(tag)] ===")
    }

    func dumpRoles(from element: AXUIElement, depth: Int, budget: inout Int) -> [String] {
        guard depth < 40, budget > 0 else { return [] }
        budget -= 1

        let role = (copyAttribute(element, kAXRoleAttribute as String) as? String) ?? "?"
        let roleDesc = (copyAttribute(element, kAXRoleDescriptionAttribute as String) as? String) ?? ""
        let value = (copyAttribute(element, kAXValueAttribute as String) as? String) ?? ""
        let title = (copyAttribute(element, kAXTitleAttribute as String) as? String) ?? ""
        let desc = (copyAttribute(element, kAXDescriptionAttribute as String) as? String) ?? ""

        var lines: [String] = []
        if !value.isEmpty || !title.isEmpty || !desc.isEmpty || !roleDesc.isEmpty {
            let indent = String(repeating: "  ", count: depth)
            let v = value.isEmpty ? "" : " VALUE=\"\(String(value.prefix(80)).replacingOccurrences(of: "\n", with: "\\n"))\""
            let t = title.isEmpty ? "" : " TITLE=\"\(title.prefix(60))\""
            let d = desc.isEmpty ? "" : " DESC=\"\(desc.prefix(60))\""
            lines.append("\(indent)[\(role)/\(roleDesc)]\(t)\(d)\(v)")
        }

        if let children = copyAttribute(element, kAXChildrenAttribute as String) as? [AXUIElement] {
            for child in children {
                if budget <= 0 { break }
                lines.append(contentsOf: dumpRoles(from: child, depth: depth + 1, budget: &budget))
            }
        }
        return lines
    }

    @objc func quit() {
        NSApplication.shared.terminate(nil)
    }

    func log(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
        } else {
            try? data.write(to: logURL)
        }
    }

    func poll() {
        guard AXIsProcessTrusted() else {
            log("Accessibility permission not granted yet; skipping poll")
            return
        }
        let pollStart = Date()
        defer {
            let elapsed = Date().timeIntervalSince(pollStart)
            if elapsed > 0.5 {
                log("Poll took \(String(format: "%.2f", elapsed))s (slower than expected)")
            }
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            guard let bid = $0.bundleIdentifier else { return false }
            return vscodeBundleIDs.contains(bid)
        }
        for app in apps {
            if let lastPress = lastPressTime[app.processIdentifier],
               Date().timeIntervalSince(lastPress) < 3 {
                continue // cooldown: let the UI settle after pressing before scanning again
            }

            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            guard let windows = copyAttribute(axApp, kAXWindowsAttribute as String) as? [AXUIElement] else { continue }

            for (idx, window) in windows.enumerated() {
                let title = (copyAttribute(window, kAXTitleAttribute as String) as? String) ?? "window\(idx)"
                var budget = 60000
                guard let yesButton = findYesButton(in: window, depth: 0, budget: &budget) else { continue }

                lastPressTime[app.processIdentifier] = Date()
                log("Found '1 Yes' button in '\(title)' (pid \(app.processIdentifier)); pressing it")
                let result = AXUIElementPerformAction(yesButton, kAXPressAction as CFString)
                log("AXPress result: \(result.rawValue)")
                break // one match per app per poll tick is enough
            }
        }
    }

    // Searches children in reverse order: chat panels append newest content
    // last, so the prompt (if any) is almost always near the end of the tree.
    // Checking newest-first means a typical match is found after inspecting
    // only a handful of nodes instead of walking the entire chat history.
    func findYesButton(in element: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        guard depth < 60, budget > 0 else { return nil }
        budget -= 1

        if let role = copyAttribute(element, kAXRoleAttribute as String) as? String, role == "AXButton",
           let title = copyAttribute(element, kAXTitleAttribute as String) as? String,
           title.range(of: yesButtonPattern, options: .regularExpression) != nil {
            return element
        }

        if let children = copyAttribute(element, kAXChildrenAttribute as String) as? [AXUIElement] {
            for child in children.reversed() {
                if budget <= 0 { break }
                if let found = findYesButton(in: child, depth: depth + 1, budget: &budget) {
                    return found
                }
            }
        }
        return nil
    }

    func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return err == .success ? value : nil
    }
}

let app = NSApplication.shared
let delegate = PromptWatcherApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
