import Cocoa
import ApplicationServices
import CoreGraphics

let vscodeBundleIDs: Set<String> = [
    "com.microsoft.VSCode",
    "com.microsoft.VSCodeInsiders",
    "com.visualstudio.code.oss"
]

// Keywords that must appear near a numbered list before we treat it as an
// interactive prompt. This cuts down false positives from ordinary numbered
// lists in markdown/code that happen to sit in the visible text.
let promptKeywords = [
    "do you want", "proceed", "allow", "approve", "permission",
    "yes", "no", "continue", "confirm"
]

final class PromptWatcherApp: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var toggleMenuItem: NSMenuItem?
    var timer: Timer?
    var isRunning = false
    var lastHandledHash: [String: Int] = [:]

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
        let apps = NSWorkspace.shared.runningApplications.filter {
            guard let bid = $0.bundleIdentifier else { return false }
            return vscodeBundleIDs.contains(bid)
        }
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            guard let windows = copyAttribute(axApp, kAXWindowsAttribute as String) as? [AXUIElement] else { continue }
            for (idx, window) in windows.enumerated() {
                let title = (copyAttribute(window, kAXTitleAttribute as String) as? String) ?? "window\(idx)"
                var budget = 4000
                let text = collectText(from: window, depth: 0, budget: &budget)
                let tail = String(text.suffix(2500))
                guard promptDetected(in: tail) else { continue }

                let key = "\(app.processIdentifier)_\(title)"
                let hash = tail.hashValue
                if lastHandledHash[key] == hash {
                    continue
                }
                lastHandledHash[key] = hash
                handlePrompt(app: app, window: window, title: title, snippet: String(tail.suffix(300)))
            }
        }
    }

    func promptDetected(in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"(?m)^\s*1[\.\)]\s+.+$[\s\S]{0,300}?^\s*2[\.\)]\s+.+$"#
        ) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        guard regex.firstMatch(in: text, options: [], range: range) != nil else { return false }

        let lower = text.lowercased()
        return promptKeywords.contains { lower.contains($0) }
    }

    func handlePrompt(app: NSRunningApplication, window: AXUIElement, title: String, snippet: String) {
        log("Prompt detected in '\(title)' (pid \(app.processIdentifier)).\n--- snippet ---\n\(snippet)\n---------------")
        app.activate(options: [.activateIgnoringOtherApps])
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.sendDigitOne()
            self?.log("Sent '1' keystroke to '\(title)'")
        }
    }

    func sendDigitOne() {
        let virtualKeyOne: CGKeyCode = 18 // kVK_ANSI_1
        let src = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: src, virtualKey: virtualKeyOne, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: src, virtualKey: virtualKeyOne, keyDown: false)
        keyDown?.post(tap: .cgSessionEventTap)
        keyUp?.post(tap: .cgSessionEventTap)
    }

    func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return err == .success ? value : nil
    }

    func collectText(from element: AXUIElement, depth: Int, budget: inout Int) -> String {
        guard depth < 60, budget > 0 else { return "" }
        budget -= 1

        var pieces: [String] = []
        if let value = copyAttribute(element, kAXValueAttribute as String) as? String, !value.isEmpty {
            pieces.append(value)
        }
        if let title = copyAttribute(element, kAXTitleAttribute as String) as? String, !title.isEmpty {
            pieces.append(title)
        }
        if let desc = copyAttribute(element, kAXDescriptionAttribute as String) as? String, !desc.isEmpty {
            pieces.append(desc)
        }

        if let children = copyAttribute(element, kAXChildrenAttribute as String) as? [AXUIElement] {
            for child in children {
                if budget <= 0 { break }
                let childText = collectText(from: child, depth: depth + 1, budget: &budget)
                if !childText.isEmpty {
                    pieces.append(childText)
                }
            }
        }
        return pieces.joined(separator: "\n")
    }
}

let app = NSApplication.shared
let delegate = PromptWatcherApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
