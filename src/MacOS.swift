import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSGetWindowBounds")
private func CGSGetWindowBounds(_ cid: Int32, _ wid: CGWindowID, _ rect: UnsafeMutablePointer<CGRect>) -> Int32

@_silgen_name("CGSMoveWindow")
private func CGSMoveWindow(_ cid: Int32, _ wid: CGWindowID, _ point: UnsafePointer<CGPoint>) -> Int32

public struct MonitorInfo: Equatable {
    public var id: UInt32
    public var arrangementID: Int
    public var name: String
    public var monitorRect: Rect
    public var workArea: Rect
    public var isPrimary: Bool
    public var isVertical: Bool
    public var refreshHz: UInt32
}

public struct WindowMeta {
    public var appName: String
    public var bundleID: String
    public var title: String
}

public enum WindowEligibility: Equatable {
    case ignore
    case float
    case tile
}

public enum WmWinEvent {
    case show(WinID)
    case hide(WinID)
    case destroy(WinID)
    case foreground(WinID)
    case minimizeStart(WinID)
    case minimizeEnd(WinID)
    case moveSizeStart(WinID)
    case moveSizeChanged(WinID)
    case moveSizeEnd(WinID)
}

public struct PlacementLanding {
    public var id: WinID
    public var target: Rect
    public var actual: Rect?
}

public struct TrayState {
    public var summary: String
    public var activeWorkspace: Int
    public var activeLayout: LayoutMode
    public var activeIsVertical: Bool
    public var paused: Bool
}

public protocol Platform: AnyObject {
    func enumerateMonitors() -> [MonitorInfo]
    func enumerateVisibleWindows() -> [WinID]
    func isWindowValid(_ id: WinID) -> Bool
    func isWindowVisible(_ id: WinID) -> Bool
    func isMinimized(_ id: WinID) -> Bool
    func isFullscreen(_ id: WinID, monitorRect: Rect) -> Bool
    func getVisualRect(_ id: WinID) -> Rect?
    func getWindowMinSize(_ id: WinID) -> MinSize
    func getWindowMeta(_ id: WinID) -> WindowMeta
    func classifyWindow(_ id: WinID, config: Config) -> WindowEligibility
    func getForegroundWindow() -> WinID?
    func getCursorPos() -> (Int32, Int32)?
    func monitorIDForWindow(_ id: WinID) -> UInt32?
    func focusWindow(_ id: WinID)
    func raiseWindow(_ id: WinID)
    func raiseIfDifferentApp(_ id: WinID, relativeTo activeID: WinID)
    func closeWindow(_ id: WinID)
    func applyZOrder(frontToBack: [WinID])
    func applyWindowRectsSync(_ placements: [(WinID, Rect, Bool)])
    func enqueueWindowRects(_ placements: [(WinID, Rect, Bool)])
    func cancelPlacement(_ id: WinID)
    func cancelAllPlacements()
    func isPlacing() -> Bool
    func parkWindow(_ id: WinID, at point: (Int32, Int32), restoreRect: Rect)
    func unparkWindow(_ id: WinID, to rect: Rect?)
    func setBorderOverlay(id: WinID, rect: Rect?, color: BorderColor, width: Float)
    func clearBorderOverlay(id: WinID)
    func clearAllBorderOverlays()
    func restoreAllParkedWindows()
}

/// Computes an outer display corner `(right - 1, bottom - 1)` with no display below or to the right
/// so parked windows stay off-screen without spilling onto any adjacent monitor.
public func computeParkPoint(monitors: [MonitorInfo]) -> (Int32, Int32) {
    guard !monitors.isEmpty else { return (0, 0) }
    // Prefer a monitor whose bottom-right corner has no display below it or immediately to its right
    // (within 80px above its bottom edge, accounting for WindowServer titlebar clamping).
    let safe = monitors.filter { m in
        !monitors.contains { other in
            guard other.id != m.id else { return false }
            let below = other.monitorRect.top >= m.monitorRect.bottom - 2
                && other.monitorRect.right > m.monitorRect.right - 2
            let toRight = other.monitorRect.left >= m.monitorRect.right - 2
                && other.monitorRect.bottom > m.monitorRect.bottom - 80
            return below || toRight
        }
    }
    let pool = safe.isEmpty ? monitors : safe
    let corner = pool.max { a, b in
        if a.monitorRect.bottom != b.monitorRect.bottom {
            return a.monitorRect.bottom < b.monitorRect.bottom
        }
        return a.monitorRect.right < b.monitorRect.right
    }!
    return (corner.monitorRect.right - 1, corner.monitorRect.bottom - 1)
}

// MARK: - Single-Instance Lock

public final class SingleInstanceGuard {
    private var fd: Int32 = -1

    public init?() {
        let path = "/tmp/automactile.\(getuid()).lock"
        let openFd = open(path, O_CREAT | O_RDWR, 0o600)
        guard openFd >= 0 else { return nil }
        if flock(openFd, LOCK_EX | LOCK_NB) != 0 {
            close(openFd)
            return nil
        }
        self.fd = openFd
    }

    deinit {
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
        }
    }
}

// MARK: - Accessibility Helpers

private func axCopyAttribute<T>(_ element: AXUIElement, _ attr: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
    return value as? T
}

private func axGetCGPoint(_ element: AXUIElement, _ attr: String) -> CGPoint? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
          let val = value, CFGetTypeID(val) == AXValueGetTypeID()
    else { return nil }
    var pt = CGPoint.zero
    guard AXValueGetValue(val as! AXValue, .cgPoint, &pt) else { return nil }
    return pt
}

private func axGetCGSize(_ element: AXUIElement, _ attr: String) -> CGSize? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
          let val = value, CFGetTypeID(val) == AXValueGetTypeID()
    else { return nil }
    var sz = CGSize.zero
    guard AXValueGetValue(val as! AXValue, .cgSize, &sz) else { return nil }
    return sz
}

private func axSetCGPoint(_ element: AXUIElement, _ attr: String, _ pt: CGPoint) -> Bool {
    var p = pt
    guard let val = AXValueCreate(.cgPoint, &p) else { return false }
    return AXUIElementSetAttributeValue(element, attr as CFString, val) == .success
}

private func axSetCGSize(_ element: AXUIElement, _ attr: String, _ sz: CGSize) -> Bool {
    var s = sz
    guard let val = AXValueCreate(.cgSize, &s) else { return false }
    return AXUIElementSetAttributeValue(element, attr as CFString, val) == .success
}

private func axIsSettable(_ element: AXUIElement, _ attr: String) -> Bool {
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, attr as CFString, &settable) == .success && settable.boolValue
}

private func axGetWindowID(_ element: AXUIElement) -> WinID? {
    var wid: CGWindowID = 0
    guard _AXUIElementGetWindow(element, &wid) == .success, wid != 0 else { return nil }
    return wid
}

private func axGetRect(_ element: AXUIElement) -> Rect? {
    guard let pt = axGetCGPoint(element, kAXPositionAttribute),
          let sz = axGetCGSize(element, kAXSizeAttribute),
          sz.width > 0, sz.height > 0
    else { return nil }
    let l = Int32(pt.x.rounded())
    let t = Int32(pt.y.rounded())
    return Rect(left: l, top: t, right: l + Int32(sz.width.rounded()), bottom: t + Int32(sz.height.rounded()))
}

private func axSetRect(_ element: AXUIElement, appElement: AXUIElement, rect: Rect, thorough: Bool) {
    let enhancedAttr = "AXEnhancedUserInterface" as CFString
    var enhancedVal: CFTypeRef?
    let wasEnhanced = AXUIElementCopyAttributeValue(appElement, enhancedAttr, &enhancedVal) == .success
        && (enhancedVal as? Bool == true)
    if wasEnhanced {
        AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanFalse)
    }

    let pos = CGPoint(x: Double(rect.left), y: Double(rect.top))
    let size = CGSize(width: Double(max(rect.width, 1)), height: Double(max(rect.height, 1)))
    if thorough {
        // Set size -> position -> size so cross-monitor moves never stay clamped to the source display.
        _ = axSetCGSize(element, kAXSizeAttribute, size)
        _ = axSetCGPoint(element, kAXPositionAttribute, pos)
        if let actual = axGetCGSize(element, kAXSizeAttribute),
           abs(actual.width - size.width) > 2 || abs(actual.height - size.height) > 2 {
            _ = axSetCGSize(element, kAXSizeAttribute, size)
        }
    } else {
        _ = axSetCGPoint(element, kAXPositionAttribute, pos)
        _ = axSetCGSize(element, kAXSizeAttribute, size)
    }

    if wasEnhanced {
        AXUIElementSetAttributeValue(appElement, enhancedAttr, kCFBooleanTrue)
    }
}

// MARK: - Parallel Per-Window Placement Dispatcher

private final class PlacementDispatcher {
    private struct Request {
        var element: AXUIElement
        var appElement: AXUIElement
        var rect: Rect
        var isFinal: Bool
        var gen: UInt64
    }

    private final class Slot {
        var pending: Request?
        var gen: UInt64 = 0
        var busy = false
    }

    private let lock = NSLock()
    private var slots: [WinID: Slot] = [:]
    private let onFrameApplied: (WinID) -> Void
    private let onLanded: (PlacementLanding) -> Void
    private let queue = DispatchQueue(label: "automactile.placement", qos: .userInteractive, attributes: .concurrent)

    init(onFrameApplied: @escaping (WinID) -> Void, onLanded: @escaping (PlacementLanding) -> Void) {
        self.onFrameApplied = onFrameApplied
        self.onLanded = onLanded
    }

    func enqueue(id: WinID, element: AXUIElement, appElement: AXUIElement, rect: Rect, isFinal: Bool) {
        lock.lock()
        let slot = slots[id] ?? {
            let s = Slot()
            slots[id] = s
            return s
        }()
        slot.gen &+= 1
        let gen = slot.gen
        slot.pending = Request(element: element, appElement: appElement, rect: rect, isFinal: isFinal, gen: gen)
        let shouldLaunch = !slot.busy
        if shouldLaunch { slot.busy = true }
        lock.unlock()

        if shouldLaunch {
            queue.async { [weak self] in self?.drainSlot(id: id, slot: slot) }
        }
    }

    private func drainSlot(id: WinID, slot: Slot) {
        while true {
            lock.lock()
            guard let req = slot.pending else {
                slot.busy = false
                lock.unlock()
                return
            }
            slot.pending = nil
            lock.unlock()

            axSetRect(req.element, appElement: req.appElement, rect: req.rect, thorough: req.isFinal)
            DispatchQueue.main.async { [weak self] in self?.onFrameApplied(id) }

            if req.isFinal {
                lock.lock()
                let stillLatest = (slot.gen == req.gen)
                lock.unlock()
                if stillLatest {
                    let actual = axGetRect(req.element)
                    let landing = PlacementLanding(id: id, target: req.rect, actual: actual)
                    DispatchQueue.main.async { [weak self] in self?.onLanded(landing) }
                }
            }
        }
    }

    func cancel(_ id: WinID) {
        lock.lock()
        if let slot = slots[id] {
            slot.gen &+= 1
            slot.pending = nil
        }
        lock.unlock()
    }

    func cancelAll() {
        lock.lock()
        for slot in slots.values {
            slot.gen &+= 1
            slot.pending = nil
        }
        lock.unlock()
    }

    func isBusy() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return slots.values.contains { $0.busy || $0.pending != nil }
    }
}

// MARK: - Native Click-Through Window Border Overlays (WindowServer-direct move via CGS)

private final class BorderOverlayPool {
    private struct Entry {
        var window: NSWindow
        var borderWID: UInt32
        var pad: CGFloat
        var lastRect: CGRect
        var color: BorderColor
        var movedViaCGS: Bool
    }

    private let cid = CGSMainConnectionID()
    private var entries: [WinID: Entry] = [:]

    func update(id: WinID, rect: Rect?, color: BorderColor, width: Float) {
        guard case .rgb(let r, let g, let b) = color else {
            remove(id: id)
            return
        }
        // Prefer live WindowServer bounds so borders never drift ahead of or behind the compositor.
        var cgsBounds = CGRect.zero
        let targetBounds: CGRect
        if CGSGetWindowBounds(cid, id, &cgsBounds) == 0 && cgsBounds.width > 0 && cgsBounds.height > 0 {
            targetBounds = cgsBounds
        } else if let rect {
            targetBounds = CGRect(
                x: CGFloat(rect.left),
                y: CGFloat(rect.top),
                width: CGFloat(max(rect.width, 1)),
                height: CGFloat(max(rect.height, 1))
            )
        } else {
            remove(id: id)
            return
        }

        let pad = CGFloat(width)
        if var existing = entries[id], existing.color == color, existing.pad == pad, existing.lastRect.size == targetBounds.size {
            if existing.lastRect.origin != targetBounds.origin {
                var pt = CGPoint(x: targetBounds.origin.x - pad, y: targetBounds.origin.y - pad)
                _ = CGSMoveWindow(cid, existing.borderWID, &pt)
                existing.lastRect = targetBounds
                existing.movedViaCGS = true
                entries[id] = existing
            }
            existing.window.order(.above, relativeTo: Int(id))
            return
        }

        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let nsRect = NSRect(
            x: targetBounds.origin.x - pad,
            y: primaryH - targetBounds.maxY - pad,
            width: targetBounds.width + pad * 2,
            height: targetBounds.height + pad * 2
        )

        let win: NSWindow
        if let existing = entries[id] {
            win = existing.window
        } else {
            win = NSWindow(contentRect: nsRect, styleMask: .borderless, backing: .buffered, defer: false)
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
            win.ignoresMouseEvents = true
            win.level = .normal
            win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            let view = NSView(frame: NSRect(origin: .zero, size: nsRect.size))
            view.wantsLayer = true
            view.autoresizingMask = [.width, .height]
            win.contentView = view
        }

        if let view = win.contentView {
            view.frame = NSRect(origin: .zero, size: nsRect.size)
            if let layer = view.layer {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.frame = view.bounds
                layer.borderColor = NSColor(
                    srgbRed: CGFloat(r) / 255.0,
                    green: CGFloat(g) / 255.0,
                    blue: CGFloat(b) / 255.0,
                    alpha: 0.95
                ).cgColor
                layer.borderWidth = pad
                layer.cornerRadius = 11.0
                CATransaction.commit()
            }
        }

        win.setFrame(nsRect, display: true)
        win.order(.above, relativeTo: Int(id))
        entries[id] = Entry(
            window: win,
            borderWID: UInt32(win.windowNumber),
            pad: pad,
            lastRect: targetBounds,
            color: color,
            movedViaCGS: false
        )
    }

    /// Ultra-fast 10us sync directly from WindowServer (zero target-app AX IPC, zero AppKit redraw on move).
    @discardableResult
    func syncFromWindowServer(id: WinID) -> Bool {
        guard var entry = entries[id] else { return false }
        var bounds = CGRect.zero
        guard CGSGetWindowBounds(cid, id, &bounds) == 0, bounds.width > 0, bounds.height > 0 else { return false }
        if bounds == entry.lastRect { return false }

        if bounds.size == entry.lastRect.size {
            var pt = CGPoint(x: bounds.origin.x - entry.pad, y: bounds.origin.y - entry.pad)
            _ = CGSMoveWindow(cid, entry.borderWID, &pt)
            entry.lastRect = bounds
            entry.movedViaCGS = true
            entries[id] = entry
        } else {
            let primaryH = NSScreen.screens.first?.frame.height ?? 0
            let nsRect = NSRect(
                x: bounds.origin.x - entry.pad,
                y: primaryH - bounds.maxY - entry.pad,
                width: bounds.width + entry.pad * 2,
                height: bounds.height + entry.pad * 2
            )
            if let view = entry.window.contentView {
                view.frame = NSRect(origin: .zero, size: nsRect.size)
                if let layer = view.layer {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    layer.frame = view.bounds
                    CATransaction.commit()
                }
            }
            entry.window.setFrame(nsRect, display: true)
            entry.window.order(.above, relativeTo: Int(id))
            entry.lastRect = bounds
            entry.movedViaCGS = false
            entries[id] = entry
        }
        return true
    }

    func syncAllFromWindowServer() {
        for id in Array(entries.keys) {
            _ = syncFromWindowServer(id: id)
        }
    }

    func commitAppKitFrames() {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        for id in Array(entries.keys) {
            guard var entry = entries[id], entry.movedViaCGS else { continue }
            let nsRect = NSRect(
                x: entry.lastRect.origin.x - entry.pad,
                y: primaryH - entry.lastRect.maxY - entry.pad,
                width: entry.lastRect.width + entry.pad * 2,
                height: entry.lastRect.height + entry.pad * 2
            )
            entry.window.setFrame(nsRect, display: false)
            entry.window.order(.above, relativeTo: Int(id))
            entry.movedViaCGS = false
            entries[id] = entry
        }
    }

    func remove(id: WinID) {
        if let entry = entries.removeValue(forKey: id) {
            entry.window.orderOut(nil)
        }
    }

    func clearAll() {
        for entry in entries.values { entry.window.orderOut(nil) }
        entries.removeAll()
    }
}

// MARK: - Carbon Global Hotkey Manager (0% idle CPU, works during Secure Input, resize key-repeat)

public final class HotkeyManager {
    private static let signature: OSType = 0x414D544C // 'AMTL'
    private var refs: [EventHotKeyRef] = []
    private var specByID: [UInt32: HotkeySpec] = [:]
    private var handlerRef: EventHandlerRef?
    private var repeatTimer: DispatchSourceTimer?
    private var activeRepeatID: UInt32?
    private let onAction: (HotkeyAction) -> Void

    public init(onAction: @escaping (HotkeyAction) -> Void) {
        self.onAction = onAction
        installHandler()
    }

    deinit {
        stopRepeat()
        unregisterAll()
        if let h = handlerRef { RemoveEventHandler(h) }
    }

    private func installHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr, hkID.signature == HotkeyManager.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let kind = GetEventKind(event)
            if kind == UInt32(kEventHotKeyPressed) {
                mgr.handlePress(id: hkID.id)
            } else if kind == UInt32(kEventHotKeyReleased) {
                mgr.handleRelease(id: hkID.id)
            }
            return noErr
        }, eventTypes.count, &eventTypes, selfPtr, &handlerRef)
    }

    @discardableResult
    public func register(_ specs: [HotkeySpec]) -> Int {
        stopRepeat()
        unregisterAll()
        var registered = 0
        for spec in specs {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: Self.signature, id: spec.id)
            let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let r = ref {
                refs.append(r)
                specByID[spec.id] = spec
                registered += 1
            }
        }
        return registered
    }

    public func unregisterAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        specByID.removeAll()
    }

    private func handlePress(id: UInt32) {
        stopRepeat()
        guard let spec = specByID[id] else { return }
        onAction(spec.action)
        if spec.allowRepeat {
            activeRepeatID = id
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .milliseconds(220), repeating: .milliseconds(50))
            t.setEventHandler { [weak self] in
                guard let self, self.activeRepeatID == id, let s = self.specByID[id] else { return }
                self.onAction(s.action)
            }
            t.resume()
            repeatTimer = t
        }
    }

    private func handleRelease(id: UInt32) {
        if activeRepeatID == id { stopRepeat() }
    }

    private func stopRepeat() {
        activeRepeatID = nil
        repeatTimer?.cancel()
        repeatTimer = nil
    }
}

// MARK: - Native Menu Bar Status Item

public final class StatusBarController: NSObject {
    public enum MenuCommand {
        case setLayout(LayoutMode)
        case togglePause
        case retileAll
        case openConfig
        case reloadConfig
        case quit
    }

    private var statusItem: NSStatusItem?
    private let onCommand: (MenuCommand) -> Void
    private var lastState = TrayState(summary: "1·Fib", activeWorkspace: 1, activeLayout: .fibonacci, activeIsVertical: false, paused: false)

    public init(onCommand: @escaping (MenuCommand) -> Void) {
        self.onCommand = onCommand
        super.init()
    }

    public func sync(enabled: Bool, state: TrayState) {
        lastState = state
        if !enabled {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
            return
        }
        let item = statusItem ?? {
            let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            i.button?.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
            statusItem = i
            return i
        }()
        item.button?.title = state.summary
        item.menu = buildMenu(state: state)
    }

    private func buildMenu(state: TrayState) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let header = NSMenuItem(
            title: "AutoMacTile — WS \(state.activeWorkspace) (\(state.activeLayout.rawValue))\(state.paused ? " [PAUSED]" : "")",
            action: nil, keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let modes: [(String, LayoutMode, Bool)] = [
            ("Fibonacci", .fibonacci, !state.activeIsVertical),
            ("Horizontal", .horizontal, !state.activeIsVertical),
            ("Vertical", .vertical, true),
            ("Stacking (Accordion)", .stacking, true),
            ("Floating", .floating, true),
        ]
        for (idx, (title, mode, allowed)) in modes.enumerated() {
            let item = NSMenuItem(title: title, action: #selector(layoutClicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            item.state = (state.activeLayout == mode) ? .on : .off
            item.isEnabled = allowed && !state.paused
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let pauseItem = NSMenuItem(title: state.paused ? "Resume Tiling" : "Pause Tiling", action: #selector(pauseClicked), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let retileItem = NSMenuItem(title: "Retile All", action: #selector(retileClicked), keyEquivalent: "")
        retileItem.target = self
        retileItem.isEnabled = !state.paused
        menu.addItem(retileItem)

        menu.addItem(.separator())
        let openCfg = NSMenuItem(title: "Open Config File", action: #selector(openConfigClicked), keyEquivalent: "")
        openCfg.target = self
        menu.addItem(openCfg)

        let reloadCfg = NSMenuItem(title: "Reload WM & Config", action: #selector(reloadConfigClicked), keyEquivalent: "")
        reloadCfg.target = self
        menu.addItem(reloadCfg)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit AutoMacTile", action: #selector(quitClicked), keyEquivalent: "")
        quitItem.target = self
        menu.addItem(quitItem)
        return menu
    }

    @objc private func layoutClicked(_ sender: NSMenuItem) {
        let all: [LayoutMode] = [.fibonacci, .horizontal, .vertical, .stacking, .floating]
        if sender.tag >= 0 && sender.tag < all.count { onCommand(.setLayout(all[sender.tag])) }
    }
    @objc private func pauseClicked() { onCommand(.togglePause) }
    @objc private func retileClicked() { onCommand(.retileAll) }
    @objc private func openConfigClicked() { onCommand(.openConfig) }
    @objc private func reloadConfigClicked() { onCommand(.reloadConfig) }
    @objc private func quitClicked() { onCommand(.quit) }
}

// MARK: - Live macOS Platform Bridge

public final class MacPlatform: Platform {
    private struct AXWindowRecord {
        var id: WinID
        var element: AXUIElement
        var appElement: AXUIElement
        var pid: pid_t
        var appName: String
        var bundleID: String
    }

    private let ownPid = ProcessInfo.processInfo.processIdentifier
    private var windows: [WinID: AXWindowRecord] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var observedWindowIDs: Set<WinID> = []
    private var parkedRestoreRects: [WinID: Rect] = [:]
    private var selfMoveUntil: [WinID: Double] = [:]
    private var draggingWin: WinID?
    private var dragSawMouseDown = false
    private var lastDragEventAt: Double = 0
    private var dragPollTimer: DispatchSourceTimer?
    private var mouseDragMonitor: Any?
    private var mouseUpMonitor: Any?
    private var startedWorkspaceObservers = false

    private let borders = BorderOverlayPool()
    private var dispatcher: PlacementDispatcher!

    public var onWinEvent: ((WmWinEvent) -> Void)?
    public var onPlacementLanded: ((PlacementLanding) -> Void)?
    public var onDisplayChange: (() -> Void)?

    public init() {
        self.dispatcher = PlacementDispatcher(
            onFrameApplied: { [weak self] id in
                self?.borders.syncFromWindowServer(id: id)
            },
            onLanded: { [weak self] landing in
                self?.borders.syncFromWindowServer(id: landing.id)
                self?.borders.commitAppKitFrames()
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self] in
                    self?.borders.syncFromWindowServer(id: landing.id)
                    self?.borders.commitAppKitFrames()
                }
                self?.onPlacementLanded?(landing)
            }
        )
    }

    public func startObserving() {
        if !startedWorkspaceObservers {
            startedWorkspaceObservers = true
            // 0% idle CPU: fires ONLY while dragging with left mouse button held, syncing borders at full 120Hz+ input rate.
            mouseDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
                self?.borders.syncAllFromWindowServer()
            }
            mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                guard let self else { return }
                self.borders.syncAllFromWindowServer()
                self.borders.commitAppKitFrames()
                if let id = self.draggingWin {
                    self.dragPollTimer?.cancel()
                    self.dragPollTimer = nil
                    self.dragSawMouseDown = false
                    self.draggingWin = nil
                    self.onWinEvent?(.moveSizeEnd(id))
                }
            }
            let wsNC = NSWorkspace.shared.notificationCenter
            wsNC.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.attachObserver(for: app)
                // Slow-starting Gecko (Zen) and Electron (VS Code) apps often create their first window >150ms after launch.
                for delayMs in [150, 500, 1200] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                        guard let self, !app.isTerminated else { return }
                        self.attachObserver(for: app)
                        self.scanAppWindows(app, emitShow: true)
                    }
                }
            }
            wsNC.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.detachObserver(pid: app.processIdentifier)
            }
            wsNC.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                if app.processIdentifier == self.ownPid { return }
                self.attachObserver(for: app)
                self.pruneAllDeadWindows()
                self.scanAppWindows(app, emitShow: true)
                if let fg = self.focusedWindowOf(app: app) {
                    self.onWinEvent?(.foreground(fg))
                } else {
                    self.onWinEvent?(.foreground(0))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                    guard let self, !app.isTerminated else { return }
                    self.scanAppWindows(app, emitShow: true)
                }
            }
            wsNC.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if let fg = self.getForegroundWindow() {
                    self.onWinEvent?(.foreground(fg))
                } else {
                    self.onWinEvent?(.foreground(0))
                }
            }
            wsNC.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let ids = self.windows.values.filter { $0.pid == app.processIdentifier }.map(\.id)
                for id in ids { self.onWinEvent?(.hide(id)) }
            }
            wsNC.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { [weak self] n in
                guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self.scanAppWindows(app, emitShow: true)
            }
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.onDisplayChange?()
            }
        }

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != ownPid {
            attachObserver(for: app)
        }
    }

    private func attachObserver(for app: NSRunningApplication, attempt: Int = 0) {
        let pid = app.processIdentifier
        guard pid != ownPid, app.activationPolicy == .regular, !app.isTerminated, observers[pid] == nil else { return }

        var obs: AXObserver?
        let cb: AXObserverCallback = { _, element, notif, refcon in
            guard let refcon else { return }
            let platform = Unmanaged<MacPlatform>.fromOpaque(refcon).takeUnretainedValue()
            platform.handleAXNotification(element: element, notification: notif as String)
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let observer = obs else {
            scheduleAttachRetry(app: app, attempt: attempt)
            return
        }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.08)

        let appNotifs = [
            kAXWindowCreatedNotification,
            kAXFocusedWindowChangedNotification,
            kAXMainWindowChangedNotification,
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var registeredCount = 0
        for n in appNotifs {
            let err = AXObserverAddNotification(observer, appEl, n as CFString, selfPtr)
            if err == .success || err == .notificationAlreadyRegistered {
                registeredCount += 1
            }
        }
        // If the launching app's AX server isn't ready yet, retry instead of caching a dead observer.
        if registeredCount == 0 {
            scheduleAttachRetry(app: app, attempt: attempt)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer

        // Attach window-level observers to any already-registered windows for this app.
        for rec in windows.values where rec.pid == pid {
            observeWindowElement(rec)
        }
    }

    private func scheduleAttachRetry(app: NSRunningApplication, attempt: Int) {
        let delays = [300, 900, 2000]
        guard attempt < delays.count else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delays[attempt])) { [weak self] in
            guard let self, !app.isTerminated, self.observers[app.processIdentifier] == nil else { return }
            self.attachObserver(for: app, attempt: attempt + 1)
            self.scanAppWindows(app, emitShow: true)
        }
    }

    /// macOS AX delivers Destroyed/Moved/Resized/Miniaturized reliably only on the window element itself.
    private func observeWindowElement(_ rec: AXWindowRecord) {
        guard !observedWindowIDs.contains(rec.id), let observer = observers[rec.pid] else { return }
        observedWindowIDs.insert(rec.id)
        let winNotifs = [
            kAXUIElementDestroyedNotification,
            kAXWindowMovedNotification,
            kAXWindowResizedNotification,
            kAXWindowMiniaturizedNotification,
            kAXWindowDeminiaturizedNotification,
        ]
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        for n in winNotifs {
            AXObserverAddNotification(observer, rec.element, n as CFString, selfPtr)
        }
    }

    private func detachObserver(pid: pid_t) {
        if let obs = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        let deadIDs = windows.values.filter { $0.pid == pid }.map(\.id)
        for id in deadIDs {
            windows.removeValue(forKey: id)
            observedWindowIDs.remove(id)
            parkedRestoreRects.removeValue(forKey: id)
            onWinEvent?(.destroy(id))
        }
    }

    /// Authoritative WindowServer liveness check (never fooled by flaky Gecko/Electron AX trees).
    private func cgWindowState(_ id: WinID) -> (exists: Bool, onscreen: Bool) {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let first = info.first else {
            return (false, false)
        }
        let onscreen = (first[kCGWindowIsOnscreen as String] as? Int ?? 0) != 0
        return (true, onscreen)
    }

    private func pruneDeadWindows(forPid pid: pid_t) {
        let tracked = windows.values.filter { $0.pid == pid }.map(\.id)
        guard !tracked.isEmpty else { return }
        if NSRunningApplication(processIdentifier: pid)?.isTerminated ?? true {
            detachObserver(pid: pid)
            return
        }
        var axLiveIDs: Set<WinID>? = nil
        for id in tracked {
            let st = cgWindowState(id)
            // WindowServer guarantees any onscreen window of a running process is alive.
            if st.exists && st.onscreen { continue }
            if st.exists && isMinimized(id) { continue }
            if st.exists {
                if axLiveIDs == nil {
                    let appEl = AXUIElementCreateApplication(pid)
                    AXUIElementSetMessagingTimeout(appEl, 0.08)
                    if let axWins: [AXUIElement] = axCopyAttribute(appEl, kAXWindowsAttribute) {
                        axLiveIDs = Set(axWins.compactMap(axGetWindowID))
                    } else {
                        axLiveIDs = []
                    }
                }
                if axLiveIDs?.contains(id) == true { continue }
            }
            windows.removeValue(forKey: id)
            observedWindowIDs.remove(id)
            parkedRestoreRects.removeValue(forKey: id)
            onWinEvent?(.destroy(id))
        }
    }

    private func pruneAllDeadWindows() {
        let pids = Set(windows.values.map(\.pid))
        for pid in pids { pruneDeadWindows(forPid: pid) }
    }

    private func handleAXNotification(element: AXUIElement, notification: String) {
        switch notification {
        case kAXWindowCreatedNotification:
            if let id = registerWindowElement(element) {
                onWinEvent?(.show(id))
                // Some Electron/Gecko windows populate size/subrole slightly after creation.
                for delayMs in [80, 300] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                        guard let self, self.windows[id] != nil else { return }
                        self.onWinEvent?(.show(id))
                    }
                }
            }
        case kAXUIElementDestroyedNotification:
            if let id = axGetWindowID(element) ?? findWindowID(matching: element) {
                let st = cgWindowState(id)
                // Ignore spurious child/wrapper AX destroy notifications while the window itself is live on-screen (e.g. Gecko/Zen).
                if st.exists && (st.onscreen || isMinimized(id)) { return }
                windows.removeValue(forKey: id)
                observedWindowIDs.remove(id)
                parkedRestoreRects.removeValue(forKey: id)
                onWinEvent?(.destroy(id))
            } else {
                var pid: pid_t = 0
                if AXUIElementGetPid(element, &pid) == .success && pid != 0 {
                    pruneDeadWindows(forPid: pid)
                } else {
                    pruneAllDeadWindows()
                }
            }
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            if let id = registerWindowElement(element) {
                var pid: pid_t = 0
                if AXUIElementGetPid(element, &pid) == .success && pid != 0 {
                    pruneDeadWindows(forPid: pid)
                }
                onWinEvent?(.foreground(id))
            } else {
                // Closing an app's last window emits FocusedWindowChanged with the app element.
                var pid: pid_t = 0
                if AXUIElementGetPid(element, &pid) == .success && pid != 0 {
                    pruneDeadWindows(forPid: pid)
                }
            }
        case kAXWindowMiniaturizedNotification:
            if let id = axGetWindowID(element) ?? findWindowID(matching: element) {
                onWinEvent?(.minimizeStart(id))
            }
        case kAXWindowDeminiaturizedNotification:
            if let id = registerWindowElement(element) {
                onWinEvent?(.minimizeEnd(id))
            }
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            guard let id = axGetWindowID(element) ?? findWindowID(matching: element) else { return }
            // Always sync border to live WindowServer bounds even during WM-initiated swaps/resizes.
            _ = borders.syncFromWindowServer(id: id)
            let now = monotonicSeconds()
            let mouseDown = (NSEvent.pressedMouseButtons & 1) != 0
            if !mouseDown, let guardUntil = selfMoveUntil[id], now < guardUntil { return }
            lastDragEventAt = now
            if mouseDown { dragSawMouseDown = true }
            if draggingWin == nil {
                draggingWin = id
                dragSawMouseDown = mouseDown
                onWinEvent?(.moveSizeStart(id))
                startDragReleaseWatcher(for: id)
            }
            if draggingWin == id {
                onWinEvent?(.moveSizeChanged(id))
            }
        default:
            break
        }
    }

    private func startDragReleaseWatcher(for id: WinID) {
        dragPollTimer?.cancel()
        // ponytail: 30ms poll only while user drags a window (handles both mouse button and 3-finger drag).
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(30), repeating: .milliseconds(30))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let mouseDown = (NSEvent.pressedMouseButtons & 1) != 0
            if mouseDown { self.dragSawMouseDown = true }
            let finished = self.dragSawMouseDown
                ? !mouseDown
                : (monotonicSeconds() - self.lastDragEventAt) >= 0.12
            if finished {
                self.dragPollTimer?.cancel()
                self.dragPollTimer = nil
                self.dragSawMouseDown = false
                self.borders.syncAllFromWindowServer()
                self.borders.commitAppKitFrames()
                if self.draggingWin == id {
                    self.draggingWin = nil
                    self.onWinEvent?(.moveSizeEnd(id))
                }
            }
        }
        t.resume()
        dragPollTimer = t
    }

    private func findWindowID(matching element: AXUIElement) -> WinID? {
        for (id, rec) in windows where CFEqual(rec.element, element) { return id }
        return nil
    }

    private func registerWindowElement(_ element: AXUIElement) -> WinID? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != ownPid else { return nil }
        guard let wid = axGetWindowID(element) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.08)
        if var existing = windows[wid] {
            if !CFEqual(existing.element, element) {
                existing.element = element
                windows[wid] = existing
                observedWindowIDs.remove(wid)
            }
            observeWindowElement(existing)
            return wid
        }
        guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
        attachObserver(for: app)
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.08)
        let rec = AXWindowRecord(
            id: wid,
            element: element,
            appElement: appEl,
            pid: pid,
            appName: app.localizedName ?? "",
            bundleID: app.bundleIdentifier ?? ""
        )
        windows[wid] = rec
        observeWindowElement(rec)
        return wid
    }

    private func scanAppWindows(_ app: NSRunningApplication, emitShow: Bool) {
        let pid = app.processIdentifier
        guard pid != ownPid, app.activationPolicy == .regular, !app.isTerminated, !app.isHidden else { return }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.08)
        guard let axWins: [AXUIElement] = axCopyAttribute(appEl, kAXWindowsAttribute) else { return }
        for el in axWins {
            if let id = registerWindowElement(el), emitShow {
                onWinEvent?(.show(id))
            }
        }
    }

    private func focusedWindowOf(app: NSRunningApplication) -> WinID? {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, 0.08)
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &val) == .success,
              let v = val, CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        return registerWindowElement(v as! AXUIElement)
    }

    // MARK: Platform Protocol

    public func enumerateMonitors() -> [MonitorInfo] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        let primaryH = primary.frame.height

        var out: [MonitorInfo] = []
        for (idx, screen) in screens.enumerated() {
            let did = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let f = screen.frame
            let vf = screen.visibleFrame
            let monRect = Rect(
                left: Int32(f.minX.rounded()),
                top: Int32((primaryH - f.maxY).rounded()),
                right: Int32(f.maxX.rounded()),
                bottom: Int32((primaryH - f.minY).rounded())
            )
            let workArea = Rect(
                left: Int32(vf.minX.rounded()),
                top: Int32((primaryH - vf.maxY).rounded()),
                right: Int32(vf.maxX.rounded()),
                bottom: Int32((primaryH - vf.minY).rounded())
            )
            let hz = UInt32(max(screen.maximumFramesPerSecond, 60))
            out.append(MonitorInfo(
                id: did,
                arrangementID: idx + 1,
                name: screen.localizedName,
                monitorRect: monRect,
                workArea: workArea,
                isPrimary: screen == primary,
                isVertical: workArea.isVertical,
                refreshHz: hz
            ))
        }
        out.sort { a, b in
            if a.workArea.left != b.workArea.left { return a.workArea.left < b.workArea.left }
            return a.workArea.top < b.workArea.top
        }
        return out
    }

    public func enumerateVisibleWindows() -> [WinID] {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != ownPid && !app.isHidden {
            attachObserver(for: app)
            scanAppWindows(app, emitShow: false)
        }

        // Order front-to-back using CGWindowListCopyWindowInfo (layer 0 = normal app windows).
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return Array(windows.keys)
        }
        var ordered: [WinID] = []
        var seen = Set<WinID>()
        for entry in infoList {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let num = entry[kCGWindowNumber as String] as? UInt32,
                  windows[num] != nil, !seen.contains(num)
            else { continue }
            seen.insert(num)
            ordered.append(num)
        }
        return ordered
    }

    public func isWindowValid(_ id: WinID) -> Bool {
        guard let rec = windows[id] else { return false }
        if NSRunningApplication(processIdentifier: rec.pid)?.isTerminated ?? true {
            return false
        }
        let st = cgWindowState(id)
        if !st.exists { return false }
        if st.onscreen { return true }
        return isMinimized(id)
    }

    public func isWindowVisible(_ id: WinID) -> Bool {
        guard let rec = windows[id] else { return false }
        if NSRunningApplication(processIdentifier: rec.pid)?.isHidden ?? true { return false }
        return !isMinimized(id) && isWindowValid(id)
    }

    public func isMinimized(_ id: WinID) -> Bool {
        guard let rec = windows[id] else { return false }
        let minimized: Bool? = axCopyAttribute(rec.element, kAXMinimizedAttribute)
        return minimized ?? false
    }

    public func isFullscreen(_ id: WinID, monitorRect: Rect) -> Bool {
        guard let rec = windows[id] else { return false }
        let fs: Bool? = axCopyAttribute(rec.element, "AXFullScreen")
        if fs == true { return true }
        // Only treat rect-based fullscreen as borderless fullscreen if the monitor has a menu bar/dock inset.
        guard let r = axGetRect(rec.element),
              let mon = enumerateMonitors().first(where: { $0.monitorRect == monitorRect }),
              mon.workArea != monitorRect
        else { return false }
        return r.left <= monitorRect.left && r.top <= monitorRect.top
            && r.right >= monitorRect.right && r.bottom >= monitorRect.bottom
    }

    public func getVisualRect(_ id: WinID) -> Rect? {
        guard let rec = windows[id] else { return nil }
        return axGetRect(rec.element)
    }

    public func getWindowMinSize(_ id: WinID) -> MinSize {
        guard let rec = windows[id] else { return .default }
        if let sz = axGetCGSize(rec.element, "AXMinimumSize") {
            let w = min(max(Int32(sz.width.rounded()), 120), 1400)
            let h = min(max(Int32(sz.height.rounded()), 80), 1000)
            return MinSize(w: w, h: h)
        }
        return .default
    }

    public func getWindowMeta(_ id: WinID) -> WindowMeta {
        guard let rec = windows[id] else { return WindowMeta(appName: "", bundleID: "", title: "") }
        let title: String = axCopyAttribute(rec.element, kAXTitleAttribute) ?? ""
        return WindowMeta(appName: rec.appName, bundleID: rec.bundleID, title: title)
    }

    public func classifyWindow(_ id: WinID, config: Config) -> WindowEligibility {
        guard let rec = windows[id] else { return .ignore }
        if NSRunningApplication(processIdentifier: rec.pid)?.isHidden ?? true { return .ignore }
        let role: String = axCopyAttribute(rec.element, kAXRoleAttribute) ?? ""
        let subrole: String = axCopyAttribute(rec.element, kAXSubroleAttribute) ?? ""
        guard role == kAXWindowRole, subrole == kAXStandardWindowSubrole else { return .ignore }
        if (axCopyAttribute(rec.element, kAXMinimizedAttribute) as Bool?) == true { return .ignore }
        if (axCopyAttribute(rec.element, "AXFullScreen") as Bool?) == true { return .ignore }
        guard let r = axGetRect(rec.element), r.width > 50, r.height > 50 else { return .ignore }

        let meta = getWindowMeta(id)
        if config.shouldIgnore(appName: meta.appName, bundleID: meta.bundleID) { return .ignore }
        if config.shouldFloat(appName: meta.appName, title: meta.title) { return .float }

        let canMove = axIsSettable(rec.element, kAXPositionAttribute)
        let canSize = axIsSettable(rec.element, kAXSizeAttribute)
        guard canMove && canSize else { return .ignore }
        return .tile
    }

    public func getForegroundWindow() -> WinID? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPid else { return nil }
        return focusedWindowOf(app: app)
    }

    public func getCursorPos() -> (Int32, Int32)? {
        guard let primaryH = NSScreen.screens.first?.frame.height else { return nil }
        let loc = NSEvent.mouseLocation
        return (Int32(loc.x.rounded()), Int32((primaryH - loc.y).rounded()))
    }

    public func monitorIDForWindow(_ id: WinID) -> UInt32? {
        guard let r = getVisualRect(id) else { return nil }
        let mons = enumerateMonitors()
        let park = computeParkPoint(monitors: mons)
        // If a multi-window app (like Zen/Firefox) cascaded a new window near the park corner,
        // return nil so WindowManager opens it on the currently active monitor.
        if abs(r.left - park.0) <= 60 && abs(r.top - park.1) <= 60 { return nil }
        let (cx, cy) = r.center
        return mons.first(where: { $0.monitorRect.containsPoint(cx, cy) })?.id
    }

    public func focusWindow(_ id: WinID) {
        guard let rec = windows[id] else { return }
        AXUIElementSetAttributeValue(rec.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(rec.element, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: rec.pid)?.activate()
    }

    public func raiseWindow(_ id: WinID) {
        guard let rec = windows[id] else { return }
        AXUIElementPerformAction(rec.element, kAXRaiseAction as CFString)
    }

    public func raiseIfDifferentApp(_ id: WinID, relativeTo activeID: WinID) {
        guard let rec = windows[id], let active = windows[activeID], rec.pid != active.pid else { return }
        AXUIElementPerformAction(rec.element, kAXRaiseAction as CFString)
    }

    public func closeWindow(_ id: WinID) {
        guard let rec = windows[id] else { return }
        let pid = rec.pid
        var closeBtn: CFTypeRef?
        if AXUIElementCopyAttributeValue(rec.element, kAXCloseButtonAttribute as CFString, &closeBtn) == .success,
           let btn = closeBtn, CFGetTypeID(btn) == AXUIElementGetTypeID() {
            AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString)
            // Safety net for apps that hide/pool a closed window without emitting AXUIElementDestroyed.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                self?.pruneDeadWindows(forPid: pid)
            }
        }
    }

    public func applyZOrder(frontToBack: [WinID]) {
        for id in frontToBack.reversed() {
            if let rec = windows[id] {
                AXUIElementPerformAction(rec.element, kAXRaiseAction as CFString)
            }
        }
    }

    private func markSelfMoved(_ id: WinID) {
        selfMoveUntil[id] = monotonicSeconds() + 0.30
    }

    public func applyWindowRectsSync(_ placements: [(WinID, Rect, Bool)]) {
        for (id, rect, thorough) in placements {
            guard let rec = windows[id] else { continue }
            markSelfMoved(id)
            axSetRect(rec.element, appElement: rec.appElement, rect: rect, thorough: thorough)
        }
    }

    public func enqueueWindowRects(_ placements: [(WinID, Rect, Bool)]) {
        for (id, rect, isFinal) in placements {
            guard let rec = windows[id] else { continue }
            markSelfMoved(id)
            dispatcher.enqueue(id: id, element: rec.element, appElement: rec.appElement, rect: rect, isFinal: isFinal)
        }
    }

    public func cancelPlacement(_ id: WinID) { dispatcher.cancel(id) }
    public func cancelAllPlacements() { dispatcher.cancelAll() }
    public func isPlacing() -> Bool { dispatcher.isBusy() }

    public func parkWindow(_ id: WinID, at point: (Int32, Int32), restoreRect: Rect) {
        guard let rec = windows[id] else { return }
        parkedRestoreRects[id] = restoreRect
        markSelfMoved(id)
        _ = axSetCGPoint(rec.element, kAXPositionAttribute, CGPoint(x: Double(point.0), y: Double(point.1)))
    }

    public func unparkWindow(_ id: WinID, to rect: Rect?) {
        let saved = parkedRestoreRects.removeValue(forKey: id)
        guard let rec = windows[id], let target = rect ?? saved else { return }
        markSelfMoved(id)
        axSetRect(rec.element, appElement: rec.appElement, rect: target, thorough: true)
    }

    public func setBorderOverlay(id: WinID, rect: Rect?, color: BorderColor, width: Float) {
        borders.update(id: id, rect: rect, color: color, width: width)
    }

    public func clearBorderOverlay(id: WinID) { borders.remove(id: id) }
    public func clearAllBorderOverlays() { borders.clearAll() }

    public func restoreAllParkedWindows() {
        let snapshot = parkedRestoreRects
        parkedRestoreRects.removeAll()
        for (id, rect) in snapshot {
            if let rec = windows[id] {
                axSetRect(rec.element, appElement: rec.appElement, rect: rect, thorough: true)
            }
        }
    }
}

// MARK: - App Launcher & File Opener

public func openFileInDefaultApp(_ url: URL) {
    NSWorkspace.shared.open(url)
}

public func launchApp(command: String, args: String) {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    let argList = splitShellArgs(args).map { ($0 as NSString).expandingTildeInPath }
    let expandedCmd = (trimmed as NSString).expandingTildeInPath
    let execPath = resolveExecutable(expandedCmd) ?? expandedCmd

    DispatchQueue.global(qos: .userInitiated).async {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: execPath)
        proc.arguments = argList
        var env = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/Applications/Visual Studio Code.app/Contents/Resources/app/bin:/usr/bin:/bin"
        env["PATH"] = (env["PATH"].map { "\($0):\(extraPath)" }) ?? extraPath
        proc.environment = env
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }
}

private func resolveExecutable(_ cmd: String) -> String? {
    if cmd.contains("/") {
        return FileManager.default.isExecutableFile(atPath: cmd) ? cmd : nil
    }
    let dirs = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/Applications/Visual Studio Code.app/Contents/Resources/app/bin",
        "/usr/bin",
        "/bin",
        "/usr/sbin",
        "/sbin",
    ]
    for dir in dirs {
        let full = "\(dir)/\(cmd)"
        if FileManager.default.isExecutableFile(atPath: full) { return full }
    }
    return nil
}

private func splitShellArgs(_ raw: String) -> [String] {
    var out: [String] = []
    var cur = ""
    var inSingle = false
    var inDouble = false
    var escaped = false
    for ch in raw {
        if escaped { cur.append(ch); escaped = false; continue }
        if ch == "\\" && !inSingle { escaped = true; continue }
        if ch == "'" && !inDouble { inSingle.toggle(); continue }
        if ch == "\"" && !inSingle { inDouble.toggle(); continue }
        if ch.isWhitespace && !inSingle && !inDouble {
            if !cur.isEmpty { out.append(cur); cur = "" }
        } else {
            cur.append(ch)
        }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
}
