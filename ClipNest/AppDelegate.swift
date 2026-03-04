import Cocoa
import SwiftUI

struct ClipboardStore: Codable {
    var clipboardHistory: [String: [String]]
    var appOrder: [String]
    var pinnedItems: [String]

    init(clipboardHistory: [String: [String]], appOrder: [String], pinnedItems: [String] = []) {
        self.clipboardHistory = clipboardHistory
        self.appOrder = appOrder
        self.pinnedItems = pinnedItems
    }

    enum CodingKeys: String, CodingKey {
        case clipboardHistory, appOrder, pinnedItems
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clipboardHistory = try c.decode([String: [String]].self, forKey: .clipboardHistory)
        appOrder = try c.decode([String].self, forKey: .appOrder)
        pinnedItems = (try c.decodeIfPresent([String].self, forKey: .pinnedItems)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clipboardHistory, forKey: .clipboardHistory)
        try c.encode(appOrder, forKey: .appOrder)
        try c.encode(pinnedItems, forKey: .pinnedItems)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var clipboardTimer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount

    private let maxItemsPerApp = 50
    private let maxApps = 10
    private let maxMenuItemsPerApp = 5
    private let titleMaxLength = 40

    private var storage: [String: [String]] = [:]
    private var appOrder: [String] = []
    private var pinnedItems: [String] = []
    private let storageLock = NSLock()

    private var clipboardPanel: NSPanel?
    private var keyMonitorGlobal: Any?
    private var keyMonitorLocal: Any?
    private var clickMonitor: Any?

    private let shortcutLoggingEnabled = true

    private var persistenceURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent("ClipNest").appendingPathComponent("history.json")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadFromDisk()
        setupStatusBar()
        startClipboardPolling()
        registerGlobalShortcut()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = keyMonitorGlobal {
            NSEvent.removeMonitor(monitor)
            keyMonitorGlobal = nil
        }
        if let monitor = keyMonitorLocal {
            NSEvent.removeMonitor(monitor)
            keyMonitorLocal = nil
        }
        removeClickMonitor()
        clipboardTimer?.invalidate()
        clipboardTimer = nil
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    private func loadFromDisk() {
        guard let url = persistenceURL else { return }
        do {
            let data = try Data(contentsOf: url)
            let store = try JSONDecoder().decode(ClipboardStore.self, from: data)
            storageLock.lock()
            storage = store.clipboardHistory
            appOrder = store.appOrder
            pinnedItems = store.pinnedItems
            storageLock.unlock()
        } catch {
            storageLock.lock()
            storage = [:]
            appOrder = []
            pinnedItems = []
            storageLock.unlock()
        }
    }

    private func saveToDisk() {
        storageLock.lock()
        let store = ClipboardStore(clipboardHistory: storage, appOrder: appOrder, pinnedItems: pinnedItems)
        storageLock.unlock()
        guard let url = persistenceURL else { return }
        do {
            let dir = url.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            let data = try JSONEncoder().encode(store)
            try data.write(to: url)
        } catch { }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem?.button?.title = ""
        if let image = NSImage(named: "MenuIcon") {
            image.isTemplate = true
            image.size = NSSize(width: 16, height: 16)
            statusItem?.button?.image = image
        }
        statusMenu = NSMenu()
        statusMenu?.delegate = self
        statusItem?.menu = statusMenu
    }

    private func startClipboardPolling() {
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        clipboardTimer?.tolerance = 0.1
        RunLoop.main.add(clipboardTimer!, forMode: .common)
    }

    private func checkClipboard() {
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        guard let string = pasteboard.string(forType: .string), !string.isEmpty else { return }

        let appName = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown"
        addClipboardItem(string, forApp: appName)
    }

    private func addClipboardItem(_ string: String, forApp appName: String) {
        storageLock.lock()
        defer { storageLock.unlock() }

        if var items = storage[appName] {
            if items.first == string { return }
            items.insert(string, at: 0)
            if items.count > maxItemsPerApp {
                items = Array(items.prefix(maxItemsPerApp))
            }
            storage[appName] = items
        } else {
            if appOrder.count >= maxApps {
                if let oldest = appOrder.last {
                    storage.removeValue(forKey: oldest)
                    appOrder.removeLast()
                }
            }
            storage[appName] = [string]
            appOrder.insert(appName, at: 0)
            DispatchQueue.main.async { [weak self] in self?.saveToDisk() }
            return
        }

        if let idx = appOrder.firstIndex(of: appName) {
            appOrder.remove(at: idx)
        }
        appOrder.insert(appName, at: 0)
        DispatchQueue.main.async { [weak self] in self?.saveToDisk() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        guard let menu = statusMenu else { return }
        menu.removeAllItems()

        storageLock.lock()
        let pinned = pinnedItems
        let snapshot: [(String, [String])] = appOrder.compactMap { appName in
            guard let items = storage[appName], !items.isEmpty else { return nil }
            let filtered = items.filter { !pinned.contains($0) }
            guard !filtered.isEmpty else { return nil }
            return (appName, Array(filtered.prefix(maxMenuItemsPerApp)))
        }
        storageLock.unlock()

        if !pinned.isEmpty {
            let pinHeader = NSMenuItem(title: "Pinned", action: nil, keyEquivalent: "")
            pinHeader.isEnabled = false
            menu.addItem(pinHeader)
            for item in pinned.prefix(maxMenuItemsPerApp) {
                let title = "📌 " + truncate(item, to: titleMaxLength - 2)
                let menuItem = NSMenuItem(title: title, action: #selector(copyItemTapped(_:)), keyEquivalent: "")
                menuItem.representedObject = item
                menuItem.target = self
                menu.addItem(menuItem)
            }
            menu.addItem(NSMenuItem.separator())
        }

        for (appName, items) in snapshot {
            let headerItem = NSMenuItem(title: appName, action: nil, keyEquivalent: "")
            headerItem.isEnabled = false
            menu.addItem(headerItem)
            for item in items {
                let title = truncate(item, to: titleMaxLength)
                let menuItem = NSMenuItem(title: title, action: #selector(copyItemTapped(_:)), keyEquivalent: "")
                menuItem.representedObject = item
                menuItem.target = self
                menu.addItem(menuItem)
            }
            menu.addItem(NSMenuItem.separator())
        }

        if !snapshot.isEmpty {
            let clearItem = NSMenuItem(title: "Clear All", action: #selector(clearAllTapped), keyEquivalent: "")
            clearItem.target = self
            menu.addItem(clearItem)
            menu.addItem(NSMenuItem.separator())
        }

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitTapped), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func truncate(_ string: String, to length: Int) -> String {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= length { return trimmed }
        return String(trimmed.prefix(length)) + "…"
    }

    @objc private func copyItemTapped(_ sender: NSMenuItem) {
        guard let string = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        lastChangeCount = NSPasteboard.general.changeCount
    }

    @objc private func clearAllTapped() {
        storageLock.lock()
        storage.removeAll()
        appOrder.removeAll()
        pinnedItems.removeAll()
        storageLock.unlock()
        DispatchQueue.main.async { [weak self] in self?.saveToDisk() }
    }

    private func pinItem(_ string: String) {
        storageLock.lock()
        defer { storageLock.unlock() }
        guard !pinnedItems.contains(string) else { return }
        pinnedItems.append(string)
        DispatchQueue.main.async { [weak self] in self?.saveToDisk() }
    }

    private func unpinItem(_ string: String) {
        storageLock.lock()
        defer { storageLock.unlock() }
        pinnedItems.removeAll { $0 == string }
        DispatchQueue.main.async { [weak self] in self?.saveToDisk() }
    }

    @objc private func quitTapped() {
        NSApplication.shared.terminate(nil)
    }

    private func registerGlobalShortcut() {
        if shortcutLoggingEnabled { print("[ClipNest] registerGlobalShortcut() called") }
        let showPanel: () -> Void = { [weak self] in
            if self?.shortcutLoggingEnabled == true { print("[ClipNest] showClipboardPanel() scheduled") }
            DispatchQueue.main.async { [weak self] in
                self?.showClipboardPanel()
            }
        }

        keyMonitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.shortcutLoggingEnabled == true { print("[ClipNest] Global keyDown: chars=\(event.charactersIgnoringModifiers ?? ""), modifiers=\(event.modifierFlags.rawValue)") }
            let hasCmd = event.modifierFlags.contains(.command)
            let hasShift = event.modifierFlags.contains(.shift)
            let isV = (event.charactersIgnoringModifiers ?? "").lowercased() == "v"
            if self?.shortcutLoggingEnabled == true, hasCmd || hasShift || isV { print("[ClipNest] Global: command=\(hasCmd), shift=\(hasShift), isV=\(isV)") }
            guard hasCmd, hasShift, isV else { return }
            if self?.shortcutLoggingEnabled == true { print("[ClipNest] Global: Cmd+Shift+V matched, showing panel") }
            showPanel()
        }
        if keyMonitorGlobal == nil {
            if shortcutLoggingEnabled { print("[ClipNest] Global monitor is nil: grant Accessibility (and optionally Input Monitoring) in System Settings → Privacy & Security") }
        } else if shortcutLoggingEnabled {
            print("[ClipNest] Global monitor installed (Cmd+Shift+V will work when another app is focused)")
        }

        keyMonitorLocal = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let hasCmd = event.modifierFlags.contains(.command)
            let hasShift = event.modifierFlags.contains(.shift)
            let isV = (event.charactersIgnoringModifiers ?? "").lowercased() == "v"
            guard hasCmd, hasShift, isV else { return event }
            if self?.shortcutLoggingEnabled == true { print("[ClipNest] Local: Cmd+Shift+V matched, showing panel") }
            showPanel()
            return nil
        }
    }

    private func showClipboardPanel() {
        if shortcutLoggingEnabled { print("[ClipNest] showClipboardPanel() executing") }
        storageLock.lock()
        let pinned = pinnedItems
        let snapshot: [(String, [String])] = appOrder.compactMap { appName in
            guard let items = storage[appName], !items.isEmpty else { return nil }
            return (appName, items)
        }
        storageLock.unlock()

        if clipboardPanel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                styleMask: [.titled, .closable, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.titlebarAppearsTransparent = true
            panel.title = ""
            panel.backgroundColor = .clear
            panel.isOpaque = false
            clipboardPanel = panel
        }

        guard let panel = clipboardPanel else { return }

        let onSelect: (String) -> Void = { [weak self] string in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
            self?.lastChangeCount = NSPasteboard.general.changeCount
            self?.closeClipboardPanel()
        }

        let onPin: (String) -> Void = { [weak self] string in self?.pinItem(string) }
        let onUnpin: (String) -> Void = { [weak self] string in self?.unpinItem(string) }
        let onClose: () -> Void = { [weak self] in self?.closeClipboardPanel() }

        let hosting = NSHostingView(rootView: ClipboardPanelView(
            items: snapshot,
            pinnedItems: pinned,
            onSelect: onSelect,
            onPin: onPin,
            onUnpin: onUnpin,
            onClose: onClose
        ))
        hosting.frame = panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 420, height: 480)
        hosting.autoresizingMask = NSView.AutoresizingMask([NSView.AutoresizingMask.width, NSView.AutoresizingMask.height])
        panel.contentView?.subviews.forEach { $0.removeFromSuperview() }
        panel.contentView?.addSubview(hosting)

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            let x = frame.midX - panel.frame.width / 2
            let y = frame.midY - panel.frame.height / 2
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.orderFront(nil)
        addClickMonitor()
    }

    private func closeClipboardPanel() {
        clipboardPanel?.orderOut(nil)
        removeClickMonitor()
    }

    private func addClickMonitor() {
        removeClickMonitor()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self = self, let panel = self.clipboardPanel, panel.isVisible else { return }
            let location = NSEvent.mouseLocation
            if !panel.frame.contains(location) {
                DispatchQueue.main.async { [weak self] in
                    self?.closeClipboardPanel()
                }
            }
        }
    }

    private func removeClickMonitor() {
        if let monitor = clickMonitor {
            NSEvent.removeMonitor(monitor)
            clickMonitor = nil
        }
    }
}
