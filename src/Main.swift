import AppKit
import ApplicationServices
import Foundation

private let sketchybarStatePath = "/tmp/automactile.state"
private let cmdNotificationName = Notification.Name("com.automactile.cmd")

private struct CliArgs {
    var configPath: String? = nil
    var checkOnly = false
    var showHelp = false
    var selfTest = false
    var switchCmd: (Int, Int)? = nil
    var cycleLayoutDisplay: Int? = nil
    var actionCmd: String? = nil
}

private func parseArgs() -> CliArgs {
    var out = CliArgs()
    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--check": out.checkOnly = true
        case "--self-test": out.selfTest = true
        case "-h", "--help": out.showHelp = true
        case "-c", "--config":
            if i + 1 < args.count {
                out.configPath = args[i + 1]
                i += 1
            }
        case "--workspace":
            if i + 2 < args.count, let disp = Int(args[i + 1]), let ws = Int(args[i + 2]) {
                out.switchCmd = (disp, ws)
                i += 2
            }
        case "--cycle-layout":
            if i + 1 < args.count, let disp = Int(args[i + 1]) {
                out.cycleLayoutDisplay = disp
                i += 1
            }
        case "--cmd":
            if i + 1 < args.count {
                out.actionCmd = args[i + 1]
                i += 1
            }
        default: break
        }
        i += 1
    }
    return out
}

private func parseNamedAction(_ name: String) -> HotkeyAction? {
    switch name.lowercased() {
    case "focus_left": return .focus(.left)
    case "focus_down": return .focus(.down)
    case "focus_up": return .focus(.up)
    case "focus_right": return .focus(.right)
    case "swap_left": return .swap(.left)
    case "swap_down": return .swap(.down)
    case "swap_up": return .swap(.up)
    case "swap_right": return .swap(.right)
    case "resize_left": return .resize(.left)
    case "resize_down": return .resize(.down)
    case "resize_up": return .resize(.up)
    case "resize_right": return .resize(.right)
    case "cycle_layout": return .cycleLayout
    case "layout_fibonacci": return .setLayout(.fibonacci)
    case "layout_horizontal": return .setLayout(.horizontal)
    case "layout_vertical": return .setLayout(.vertical)
    case "layout_stacking": return .setLayout(.stacking)
    case "layout_floating": return .setLayout(.floating)
    case "toggle_float": return .toggleFloat
    case "toggle_monocle": return .toggleMonocle
    case "close_window": return .closeWindow
    case "reload_config": return .reloadConfig
    case "toggle_pause": return .togglePause
    default:
        if name.hasPrefix("workspace_"), let n = Int(name.dropFirst("workspace_".count)), (1...9).contains(n) {
            return .switchWorkspace(n - 1)
        }
        if name.hasPrefix("move_to_workspace_"), let n = Int(name.dropFirst("move_to_workspace_".count)), (1...9).contains(n) {
            return .moveToWorkspace(n - 1)
        }
        return nil
    }
}

private func printHelp() {
    print("""
    AutoMacTile - Fast, minimal Hyprland-inspired tiling window manager for macOS

    Usage:
      automactile [OPTIONS]

    Options:
      -c, --config <PATH>            Use a custom TOML configuration file
      --check                        Validate config, Accessibility, monitors, and hotkeys without tiling
      --self-test                    Run built-in unit self-checks for layout, animator, config, and WM state
      --workspace <DISPLAY> <1..9>   Switch a running AutoMacTile display to workspace 1..9
      --cycle-layout <DISPLAY>       Cycle tiling layout on a running AutoMacTile display
      --cmd <ACTION>                 Trigger a WM action (e.g. toggle_float, swap_right, layout_stacking)
      -h, --help                     Show this help message

    Default config location: ~/.config/automactile/config.toml
    Default quit hotkey:     Alt+Shift+Q (Option+Shift+Q) or Menu Bar -> Quit AutoMacTile
    """)
}

private func runCheck(cfg: Config, cfgURL: URL, warn: String?) {
    // Initialize AppKit screens without launching a full event loop.
    _ = NSApplication.shared
    print("AutoMacTile diagnostic check")
    print("  Config path:    \(cfgURL.path)")
    if let w = warn {
        print("  Config note:    \(w)")
    } else {
        print("  Config state:   OK")
    }
    let trusted = AXIsProcessTrusted()
    print("  Accessibility:  \(trusted ? "GRANTED" : "NOT GRANTED (enable in System Settings -> Privacy & Security -> Accessibility)")")
    print("  Settings:       default_layout=\(cfg.defaultLayout.rawValue), gaps=(\(cfg.innerGap), \(cfg.outerGap)), bar_height=\(cfg.barHeight), sketchybar=\(cfg.sketchybar), tray_icon=\(cfg.trayIcon), animations=\(cfg.animations.enabled) (\(cfg.animations.fps)fps)")

    let platform = MacPlatform()
    let monitors = platform.enumerateMonitors()
    print("  Monitors (\(monitors.count)):")
    for (i, m) in monitors.enumerated() {
        let orient = m.isVertical ? "VERTICAL (locked to vertical tiling)" : "landscape"
        let primary = m.isPrimary ? " [primary]" : ""
        print("    [\(i)] display=\(m.arrangementID) \(m.name) \(m.workArea.width)x\(m.workArea.height) @ \(m.refreshHz)Hz at (\(m.workArea.left),\(m.workArea.top)) - \(orient)\(primary)")
    }
    print("  Park corner:    \(computeParkPoint(monitors: monitors))")
    print("  Hotkeys parsed: \(cfg.buildHotkeys().count)")
}

private final class AppRunner: NSObject, NSApplicationDelegate {
    let cfgURL: URL
    let initialConfig: Config
    let instanceGuard: SingleInstanceGuard

    private var platform: MacPlatform!
    private var wm: WindowManager!
    private var hotkeys: HotkeyManager!
    private var statusBar: StatusBarController!
    private var animTimer: DispatchSourceTimer?
    private var trustPollTimer: DispatchSourceTimer?
    private var sketchyDebounce: DispatchWorkItem?
    private var lastSketchyState = ""
    private var sigSources: [DispatchSourceSignal] = []

    init(config: Config, cfgURL: URL, instanceGuard: SingleInstanceGuard) {
        self.initialConfig = config
        self.cfgURL = cfgURL
        self.instanceGuard = instanceGuard
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        if !trusted {
            fputs("AutoMacTile: Accessibility permission is required. Waiting for access in System Settings -> Privacy & Security -> Accessibility...\n", stderr)
        }

        platform = MacPlatform()
        let monitors = platform.enumerateMonitors()
        wm = WindowManager(config: initialConfig, monitorInfos: monitors, platform: platform)

        statusBar = StatusBarController { [weak self] cmd in
            self?.handleMenuCommand(cmd)
        }

        hotkeys = HotkeyManager { [weak self] action in
            self?.handleHotkeyAction(action)
        }
        _ = hotkeys.register(initialConfig.buildHotkeys())

        platform.onWinEvent = { [weak self] ev in
            guard let self else { return }
            self.wm.handleWinEvent(ev)
            self.postTick()
        }
        platform.onPlacementLanded = { [weak self] landing in
            guard let self else { return }
            self.wm.handlePlacementLanded(landing)
            self.postTick()
        }
        platform.onDisplayChange = { [weak self] in
            guard let self else { return }
            self.wm.onDisplayChange()
            self.postTick()
            self.pushSketchyBar(reload: true)
        }

        DistributedNotificationCenter.default().addObserver(
            forName: cmdNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleDistributedCmd(note.userInfo)
        }

        platform.startObserving()
        wm.adoptExistingWindows()
        syncStatusBar()
        pushSketchyBar(reload: true)
        installSignalHandlers()

        if !trusted {
            startAccessibilityWaiter()
        }
    }

    private func startAccessibilityWaiter() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self, AXIsProcessTrusted() else { return }
            self.trustPollTimer?.cancel()
            self.trustPollTimer = nil
            self.platform.startObserving()
            self.wm.adoptExistingWindows()
            self.syncStatusBar()
            self.pushSketchyBar(reload: false)
        }
        t.resume()
        trustPollTimer = t
    }

    private func handleDistributedCmd(_ info: [AnyHashable: Any]?) {
        guard let info, let action = info["action"] as? String else { return }
        switch action {
        case "workspace":
            if let disp = info["display"] as? Int, let ws = info["ws"] as? Int, (1...WORKSPACE_COUNT).contains(ws) {
                wm.switchWorkspaceOnDisplay(arrangementID: disp, targetWS: ws - 1)
                postTick()
            }
        case "cycle_layout":
            if let disp = info["display"] as? Int {
                wm.cycleLayoutOnDisplay(arrangementID: disp)
                postTick()
            }
        case "cmd":
            if let name = info["name"] as? String, let act = parseNamedAction(name) {
                handleHotkeyAction(act)
            }
        default:
            break
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAnimTimer()
        trustPollTimer?.cancel()
        hotkeys?.unregisterAll()
        wm?.shutdown()
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.quitCleanly()
            }
            src.resume()
            sigSources.append(src)
        }
    }

    private func quitCleanly() {
        stopAnimTimer()
        hotkeys?.unregisterAll()
        wm?.shutdown()
        NSApp.terminate(nil)
    }

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .reloadConfig:
            reloadConfig()
        case .togglePause:
            wm.togglePause()
            postTick()
        case .launch(let idx):
            if idx < wm.config.launch.count {
                let b = wm.config.launch[idx]
                launchApp(command: b.command, args: b.args)
                // Finite post-launch sweeps catch remote-IPC windows (Zen --new-window, code -n)
                // even if the app suppresses AXWindowCreated; 0% idle CPU once settled.
                for delayMs in [250, 650, 1400] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                        guard let self else { return }
                        self.wm.adoptNewVisibleWindows()
                        self.postTick()
                    }
                }
            }
        default:
            if wm.handleAction(action) {
                quitCleanly()
                return
            }
            postTick()
        }
    }

    private func handleMenuCommand(_ cmd: StatusBarController.MenuCommand) {
        switch cmd {
        case .setLayout(let mode):
            if !wm.paused { wm.setLayout(mode) }
            postTick()
        case .togglePause:
            wm.togglePause()
            postTick()
        case .retileAll:
            if !wm.paused { wm.retileAll(animate: true) }
            postTick()
        case .openConfig:
            openFileInDefaultApp(cfgURL)
        case .reloadConfig:
            reloadConfig()
        case .quit:
            quitCleanly()
        }
    }

    private func reloadConfig() {
        switch loadConfig(from: cfgURL) {
        case .success(let newCfg):
            let count = hotkeys.register(newCfg.buildHotkeys())
            wm.reloadWM(newCfg)
            fputs("AutoMacTile: reloaded config and \(count) hotkeys.\n", stderr)
            postTick()
        case .failure(let err):
            fputs("AutoMacTile config error: \(err.message)\n", stderr)
        }
    }

    private func postTick() {
        if let notice = wm.takeNotice() {
            fputs("AutoMacTile: \(notice)\n", stderr)
        }
        syncAnimTimer()
        if !wm.isAnimating && !wm.isPlacing {
            syncStatusBar()
            scheduleSketchyBarPush()
        }
    }

    private func syncStatusBar() {
        statusBar.sync(enabled: wm.config.trayIcon, state: wm.trayState())
    }

    private func scheduleSketchyBarPush() {
        guard wm.config.sketchybar else { return }
        sketchyDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pushSketchyBar(reload: false)
        }
        sketchyDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25), execute: item)
    }

    private func pushSketchyBar(reload: Bool) {
        guard wm.config.sketchybar else { return }
        let state = wm.sketchybarStateText()
        if !reload && state == lastSketchyState { return }
        lastSketchyState = state
        // ponytail: atomic file + sketchybar --trigger avoids running an IPC socket daemon.
        try? state.write(toFile: sketchybarStatePath, atomically: true, encoding: .utf8)
        let args = reload ? "--reload" : "--trigger automactile_update"
        launchApp(command: "sketchybar", args: args)
    }

    private func syncAnimTimer() {
        if wm.isAnimating {
            if animTimer == nil {
                let intervalUs = wm.animationIntervalUs()
                let t = DispatchSource.makeTimerSource(queue: .main)
                t.schedule(deadline: .now() + .microseconds(Int(intervalUs)), repeating: .microseconds(Int(intervalUs)), leeway: .milliseconds(1))
                t.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.wm.tickAnimations()
                    if !self.wm.isAnimating {
                        self.stopAnimTimer()
                        self.syncStatusBar()
                        self.scheduleSketchyBarPush()
                    }
                }
                t.resume()
                animTimer = t
            }
        } else {
            stopAnimTimer()
        }
    }

    private func stopAnimTimer() {
        animTimer?.cancel()
        animTimer = nil
    }
}

// MARK: - Built-In Self-Check (`--self-test`)

private final class MockPlatform: Platform {
    var monitors: [MonitorInfo]
    var rects: [WinID: Rect] = [:]
    var valid: Set<WinID> = []
    var parked: Set<WinID> = []
    var focusCalls: [WinID] = []

    init(monitors: [MonitorInfo]) { self.monitors = monitors }
    func enumerateMonitors() -> [MonitorInfo] { monitors }
    func enumerateVisibleWindows() -> [WinID] { Array(valid) }
    func isWindowValid(_ id: WinID) -> Bool { valid.contains(id) }
    func isWindowVisible(_ id: WinID) -> Bool { valid.contains(id) && !parked.contains(id) }
    func isMinimized(_ id: WinID) -> Bool { false }
    func isFullscreen(_ id: WinID, monitorRect: Rect) -> Bool { false }
    func getVisualRect(_ id: WinID) -> Rect? { rects[id] }
    func getWindowMinSize(_ id: WinID) -> MinSize { .default }
    func getWindowMeta(_ id: WinID) -> WindowMeta { WindowMeta(appName: "Mock", bundleID: "mock", title: "") }
    func classifyWindow(_ id: WinID, config: Config) -> WindowEligibility { .tile }
    func getForegroundWindow() -> WinID? { focusCalls.last }
    func getCursorPos() -> (Int32, Int32)? { nil }
    func monitorIDForWindow(_ id: WinID) -> UInt32? { monitors.first?.id }
    func focusWindow(_ id: WinID) { focusCalls.append(id) }
    func raiseWindow(_ id: WinID) {}
    func raiseIfDifferentApp(_ id: WinID, relativeTo activeID: WinID) {}
    func closeWindow(_ id: WinID) {}
    func applyZOrder(frontToBack: [WinID]) {}
    func applyWindowRectsSync(_ placements: [(WinID, Rect, Bool)]) { for (id, r, _) in placements { rects[id] = r } }
    func enqueueWindowRects(_ placements: [(WinID, Rect, Bool)]) { for (id, r, _) in placements { rects[id] = r } }
    func cancelPlacement(_ id: WinID) {}
    func cancelAllPlacements() {}
    func isPlacing() -> Bool { false }
    func parkWindow(_ id: WinID, at point: (Int32, Int32), restoreRect: Rect) { parked.insert(id) }
    func unparkWindow(_ id: WinID, to rect: Rect?) { parked.remove(id); if let r = rect { rects[id] = r } }
    func setBorderOverlay(id: WinID, rect: Rect?, color: BorderColor, width: Float) {}
    func clearBorderOverlay(id: WinID) {}
    func clearAllBorderOverlays() {}
    func restoreAllParkedWindows() { parked.removeAll() }
}

private func runSelfTest() {
    func check(_ cond: @autoclosure () -> Bool, _ msg: String) {
        if !cond() {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    let landscape = Rect(left: 0, top: 0, right: 1920, bottom: 1080)
    let portrait = Rect(left: 0, top: 0, right: 1080, bottom: 1920)
    let mins4 = Array(repeating: MinSize.default, count: 4)

    // 1. Layout: Fibonacci dwindle, linear water-filling, vertical monitor lock, stacking accordion & z-order
    let fib = computeLayout(workArea: landscape, requestedMode: .fibonacci, mins: mins4, ratios: [], outerGap: 0, innerGap: 0, accordionPadding: 30, isVerticalMonitor: false)
    check(fib.overflow.isEmpty && fib.placements.count == 4, "fibonacci 4-window count")
    check(fib.placements[0].rect == Rect(left: 0, top: 0, right: 960, bottom: 1080), "fibonacci tile 0")
    check(fib.placements[1].rect == Rect(left: 960, top: 0, right: 1920, bottom: 540), "fibonacci tile 1")
    check(fib.placements[2].rect == Rect(left: 960, top: 540, right: 1440, bottom: 1080), "fibonacci tile 2")
    check(fib.placements[3].rect == Rect(left: 1440, top: 540, right: 1920, bottom: 1080), "fibonacci tile 3")

    check(LayoutMode.horizontal.resolved(isVerticalMonitor: true) == .vertical, "vertical lock blocks horizontal")
    check(LayoutMode.fibonacci.resolved(isVerticalMonitor: true) == .vertical, "vertical lock blocks fibonacci")
    check(LayoutMode.stacking.resolved(isVerticalMonitor: true) == .stacking, "vertical lock allows stacking")
    check(LayoutMode.floating.resolved(isVerticalMonitor: true) == .floating, "vertical lock allows floating")
    check(LayoutMode.vertical.cycled(isVerticalMonitor: true) == .stacking, "vertical cycle 1")
    check(LayoutMode.stacking.cycled(isVerticalMonitor: true) == .floating, "vertical cycle 2")
    check(LayoutMode.floating.cycled(isVerticalMonitor: true) == .vertical, "vertical cycle 3")
    check(stackZOrder(count: 5, focusedIdx: 2) == [2, 1, 3, 0, 4], "stackZOrder fan")

    // Water-filling linear layout + overflow
    let wideMins = Array(repeating: MinSize(w: 600, h: 300), count: 4)
    let lin = computeLayout(workArea: landscape, requestedMode: .horizontal, mins: wideMins, ratios: [], outerGap: 8, innerGap: 8, accordionPadding: 30, isVerticalMonitor: false)
    check(lin.placements.count == 3 && lin.overflow == [3], "horizontal min-size overflow")

    // Spatial neighbor lookup
    let neighbor = findNeighbor(origin: fib.placements[0].rect, candidates: [(1, fib.placements[1].rect), (2, fib.placements[2].rect)], dir: .right)
    check(neighbor != nil, "findNeighbor finds right neighbor")

    // 2. Animator: Bezier ease-out, mid-flight retarget, open scale, early settle
    let bez = CubicBezier((0.05, 0.9, 0.1, 1.0))
    check(bez.sample(0) == 0 && bez.sample(1) == 1 && bez.sample(0.5) > 0.85, "cubic bezier ease-out")
    let anim = Animator(config: AnimationConfig())
    let a = Rect(left: 0, top: 0, right: 960, bottom: 1080)
    let b = Rect(left: 960, top: 0, right: 1920, bottom: 1080)
    let c = Rect(left: 0, top: 540, right: 1920, bottom: 1080)
    check(anim.scheduleMove(id: 1, currentVisual: a, target: b, now: 1.0) == nil, "scheduleMove queues")
    let mid = anim.step(now: 1.06)
    check(mid.count == 1 && mid[0].1.left > a.left && mid[0].1.left < b.left, "mid-flight interpolation")
    check(anim.scheduleMove(id: 1, currentVisual: a, target: c, now: 1.06) == nil, "retarget mid-flight")
    let end = anim.step(now: 1.30)
    check(end.count == 1 && end[0].1 == c && end[0].2 == true && !anim.isActive, "animation finishes exact")

    // 3. Config: embedded TOML parses cleanly, hotkeys & borders & rules
    guard case .success(let cfg) = parseConfigTOML(defaultConfigTOML) else {
        check(false, "defaultConfigTOML parse failed")
        return
    }
    check(cfg.defaultLayout == .fibonacci && cfg.innerGap == 8 && cfg.launch.count == 5, "default TOML values")
    check(cfg.buildHotkeys().count == 51, "51 default hotkeys (got \(cfg.buildHotkeys().count))")
    check(cfg.activeBorder == .rgb(0x33, 0xCC, 0xFF) && cfg.floatingBorder == .rgb(0xFF, 0x99, 0x33), "border colors")
    check(cfg.shouldIgnore(appName: "Raycast.app", bundleID: "") && cfg.shouldFloat(appName: "Calculator", title: "Calculator"), "rules")
    check(parseHotkey("Alt+Shift+Comma") != nil && parseHotkey("Opt+Enter") != nil, "hotkey parser")

    // 4. WM state: vertical monitor lock, overflow routing, open-order predecessor, floating pop/restore, monitor rescue & park point
    let m1 = MonitorInfo(id: 1, arrangementID: 1, name: "Main", monitorRect: landscape, workArea: landscape, isPrimary: true, isVertical: false, refreshHz: 60)
    let m2 = MonitorInfo(id: 2, arrangementID: 2, name: "Side", monitorRect: Rect(left: 1920, top: 0, right: 3000, bottom: 1920), workArea: portrait, isPrimary: false, isVertical: true, refreshHz: 120)
    check(computeParkPoint(monitors: [m1, m2]) == (2999, 1919), "outer corner park point")
    let mLeftLow = MonitorInfo(id: 3, arrangementID: 2, name: "Left", monitorRect: Rect(left: -1440, top: -460, right: 0, bottom: 1460), workArea: Rect(left: -1440, top: -460, right: 0, bottom: 1460), isPrimary: false, isVertical: true, refreshHz: 60)
    let mRight = MonitorInfo(id: 4, arrangementID: 1, name: "Right", monitorRect: Rect(left: 0, top: 0, right: 2560, bottom: 1440), workArea: Rect(left: 0, top: 0, right: 2560, bottom: 1440), isPrimary: true, isVertical: false, refreshHz: 120)
    check(computeParkPoint(monitors: [mLeftLow, mRight]) == (2559, 1439), "avoids spilling onto adjacent right monitor")

    // bar_height reserves top SketchyBar area even on negative-Y monitors
    var barCfg = cfg
    barCfg.barHeight = 36
    let barWM = WindowManager(config: barCfg, monitorInfos: [mLeftLow, mRight], platform: MockPlatform(monitors: [mLeftLow, mRight]))
    check(barWM.monitors[0].info.workArea.top == -424 && barWM.monitors[1].info.workArea.top == 36, "bar_height top reservation")
    check(barWM.sketchybarStateText().contains("M|2|1|Ver|0|0") && barWM.sketchybarStateText().contains("M|1|1|Fib|1|0"), "sketchybar state format")

    let mock = MockPlatform(monitors: [m1, m2])
    let wm = WindowManager(config: cfg, monitorInfos: [m1, m2], platform: mock)
    check(wm.monitors[0].effectiveLayout(0) == .fibonacci && wm.monitors[1].effectiveLayout(0) == .vertical, "vertical monitor init lock")

    // Overflow routing when switching to Horizontal
    for h: WinID in 101...105 {
        mock.valid.insert(h)
        mock.rects[h] = Rect(left: 0, top: 0, right: 600, bottom: 400)
        wm.minSizes[h] = MinSize(w: 516, h: 300)
        wm.monitors[0].workspaces[0].tiled.append(h)
        wm.monitors[0].workspaces[0].recordOpen(h)
    }
    wm.activeMon = 0
    wm.setLayout(.horizontal)
    check(wm.monitors[0].workspaces[0].tiled.count == 3, "horizontal kept 3 windows")
    check(wm.monitors[0].workspaces[1].tiled == [104, 105], "overflowed 2 windows to WS 2")
    check(wm.hiddenByWM.contains(104) && wm.hiddenByWM.contains(105), "overflow windows parked")

    // Pop-to-floating restores slot & remembers custom rect
    wm.monitors[0].workspaces[0].layout = .fibonacci
    wm.focusedID = 102
    wm.toggleFloat()
    check(wm.monitors[0].workspaces[0].tiled == [101, 103] && wm.monitors[0].workspaces[0].floating == [102], "popped 102 to float")
    check(wm.savedTileSlots[102] == 1, "saved slot 1")
    let customRect = Rect(left: 150, top: 140, right: 1050, bottom: 740)
    wm.animator.cancel(102)
    mock.rects[102] = customRect
    wm.floatingRects[102] = customRect
    wm.toggleFloat()
    check(wm.monitors[0].workspaces[0].tiled == [101, 102, 103], "restored slot 1")
    wm.toggleFloat()
    check(wm.floatingRects[102] == customRect, "remembered custom float rect")

    // Open-order predecessor ignores tile swaps
    var ws = Workspace(defaultLayout: .fibonacci, isVerticalMonitor: false)
    for h: WinID in [1, 2, 3] { ws.tiled.append(h); ws.recordOpen(h) }
    ws.tiled.swapAt(0, 2)
    check(ws.predecessorInOpenOrder(3, isEligible: { _ in true }) == 2, "open-order predecessor ignores swap")
    check(ws.predecessorInOpenOrder(1, isEligible: { _ in true }) == 3, "oldest falls back to newest")

    // Monitor disconnect rescue & rotation lock
    wm.monitors[1].workspaces[2].tiled.append(999)
    mock.valid.insert(999)
    let rotatedM1 = MonitorInfo(id: 1, arrangementID: 1, name: "Main", monitorRect: portrait, workArea: portrait, isPrimary: true, isVertical: true, refreshHz: 60)
    wm.reconcileMonitors([rotatedM1])
    check(wm.monitors.count == 1 && wm.monitors[0].effectiveLayout(0) == .vertical, "rotated monitor locked vertical")
    check(wm.monitors[0].workspaces[2].tiled.contains(999), "disconnected monitor window rescued")

    // adoptNewVisibleWindows adopts unseen windows, tiles them, and brings them to front
    mock.valid.insert(555)
    mock.rects[555] = Rect(left: 100, top: 100, right: 700, bottom: 500)
    let beforeFocusCount = mock.focusCalls.count
    wm.adoptNewVisibleWindows()
    check(wm.findWindow(555) != nil, "adoptNewVisibleWindows adopts new window")
    check(mock.focusCalls.count > beforeFocusCount && mock.focusCalls.last == 555, "newly opened window is focused/raised")

    // Dead ghost windows are automatically pruned on retile / new window show
    mock.valid.remove(555)
    wm.retileAll(animate: false)
    check(wm.findWindow(555) == nil, "dead ghost window pruned on retile")

    // Shutdown restores all parked windows
    wm.shutdown()
    check(mock.parked.isEmpty, "shutdown unparks all windows")

    print("AutoMacTile self-test: ALL PASSED")
}

// MARK: - Entry Point

@main
struct AutoMacTileMain {
    static func main() {
        let cliArgs = parseArgs()
        if cliArgs.showHelp {
            printHelp()
            exit(0)
        }
        if cliArgs.selfTest {
            runSelfTest()
            exit(0)
        }
        if let (disp, ws) = cliArgs.switchCmd {
            DistributedNotificationCenter.default().postNotificationName(
                cmdNotificationName, object: nil,
                userInfo: ["action": "workspace", "display": disp, "ws": ws],
                deliverImmediately: true
            )
            exit(0)
        }
        if let disp = cliArgs.cycleLayoutDisplay {
            DistributedNotificationCenter.default().postNotificationName(
                cmdNotificationName, object: nil,
                userInfo: ["action": "cycle_layout", "display": disp],
                deliverImmediately: true
            )
            exit(0)
        }
        if let name = cliArgs.actionCmd {
            guard parseNamedAction(name) != nil else {
                fputs("Unknown action: \(name)\n", stderr)
                exit(1)
            }
            DistributedNotificationCenter.default().postNotificationName(
                cmdNotificationName, object: nil,
                userInfo: ["action": "cmd", "name": name],
                deliverImmediately: true
            )
            exit(0)
        }

        let (loadedCfg, cfgURL, cfgWarn) = loadOrCreateConfig(explicitPath: cliArgs.configPath)

        if cliArgs.checkOnly {
            runCheck(cfg: loadedCfg, cfgURL: cfgURL, warn: cfgWarn)
            exit(0)
        }

        guard let instanceGuard = SingleInstanceGuard() else {
            fputs("AutoMacTile is already running.\n", stderr)
            exit(0)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let runner = AppRunner(config: loadedCfg, cfgURL: cfgURL, instanceGuard: instanceGuard)
        app.delegate = runner
        app.run()
    }
}
