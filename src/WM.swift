import Foundation

public let WORKSPACE_COUNT = 9

private let recentFocusLossWindow: Double = 0.30
private let closeFocusGuardWindow: Double = 0.15
private let workspaceSwitchGuardWindow: Double = 0.25

private struct PendingFocus {
    var id: WinID
    var at: Double
    var retriesLeft: Int
}

public struct Workspace {
    public var tiled: [WinID] = []
    public var minimized: Set<WinID> = []
    public var floating: [WinID] = []
    public var openOrder: [WinID] = []
    public var layout: LayoutMode
    public var ratios: [Float] = []
    public var lastFocused: WinID? = nil
    public var monocle: WinID? = nil

    public init(defaultLayout: LayoutMode, isVerticalMonitor: Bool) {
        self.layout = defaultLayout.resolved(isVerticalMonitor: isVerticalMonitor)
    }

    public mutating func recordOpen(_ id: WinID) {
        if !openOrder.contains(id) { openOrder.append(id) }
    }

    public func predecessorInOpenOrder(_ id: WinID, isEligible: (WinID) -> Bool) -> WinID? {
        if let idx = openOrder.firstIndex(of: id) {
            if let prev = openOrder[..<idx].reversed().first(where: isEligible) {
                return prev
            }
        }
        return openOrder.reversed().first(where: { $0 != id && isEligible($0) })
    }

    public func mostRecentlyOpened(isEligible: (WinID) -> Bool) -> WinID? {
        openOrder.reversed().first(where: isEligible)
    }

    public func activeTiled() -> [WinID] {
        tiled.filter { !minimized.contains($0) }
    }

    public func allWindows() -> [WinID] {
        tiled + floating
    }

    public func contains(_ id: WinID) -> Bool {
        tiled.contains(id) || floating.contains(id)
    }

    @discardableResult
    public mutating func removeWindow(_ id: WinID) -> Bool {
        var removed = false
        if let pos = tiled.firstIndex(of: id) {
            tiled.remove(at: pos)
            ratios.removeAll()
            removed = true
        }
        if let pos = floating.firstIndex(of: id) {
            floating.remove(at: pos)
            removed = true
        }
        openOrder.removeAll { $0 == id }
        minimized.remove(id)
        if monocle == id { monocle = nil }
        if lastFocused == id { lastFocused = nil }
        return removed
    }
}

public struct MonitorState {
    public var info: MonitorInfo
    public var workspaces: [Workspace]
    public var activeWS: Int = 0

    public init(info: MonitorInfo, defaultLayout: LayoutMode) {
        self.info = info
        self.workspaces = (0..<WORKSPACE_COUNT).map { _ in
            Workspace(defaultLayout: defaultLayout, isVerticalMonitor: info.isVertical)
        }
    }

    public var activeWorkspace: Workspace {
        get { workspaces[activeWS] }
        set { workspaces[activeWS] = newValue }
    }

    public func effectiveLayout(_ wsIdx: Int) -> LayoutMode {
        workspaces[wsIdx].layout.resolved(isVerticalMonitor: info.isVertical)
    }

    public mutating func clampVerticalLayouts() {
        if info.isVertical {
            for i in 0..<workspaces.count {
                workspaces[i].layout = workspaces[i].layout.resolved(isVerticalMonitor: true)
            }
        }
    }
}

public struct WindowLoc: Equatable {
    public var monIdx: Int
    public var wsIdx: Int
    public var isFloating: Bool
}

private enum RetileMode {
    case animate
    case instantSync
    case instantParallel
}

public final class WindowManager {
    public var config: Config
    public var monitors: [MonitorState]
    public var activeMon: Int
    public var focusedID: WinID? = nil
    public var paused: Bool = false

    public let platform: Platform
    public let animator: Animator

    public var hiddenByWM: Set<WinID> = []
    public var minSizes: [WinID: MinSize] = [:]
    public var floatingRects: [WinID: Rect] = [:]
    public var savedTileSlots: [WinID: Int] = [:]

    private var savedRestoreRects: [WinID: Rect] = [:]
    private var draggingID: WinID? = nil
    private var dragStartRect: Rect? = nil
    private var prevFocused: (WinID, Double)? = nil
    private var pendingFocus: PendingFocus? = nil
    private var lastWorkspaceSwitchAt: Double = 0
    private var pendingNotice: String? = nil

    public init(config: Config, monitorInfos: [MonitorInfo], platform: Platform) {
        self.config = config
        self.platform = platform
        self.monitors = monitorInfos.map { info in
            MonitorState(info: Self.withBarHeight(info, barHeight: config.barHeight), defaultLayout: config.defaultLayout)
        }
        self.activeMon = monitorInfos.firstIndex(where: \.isPrimary) ?? 0
        self.animator = Animator(config: config.animations)
    }

    private static func withBarHeight(_ info: MonitorInfo, barHeight: Int32) -> MonitorInfo {
        guard barHeight > 0 else { return info }
        var out = info
        let minTop = out.monitorRect.top + barHeight
        if out.workArea.top < minTop && minTop < out.workArea.bottom - 100 {
            out.workArea.top = minTop
        }
        return out
    }

    /// Pipe-delimited snapshot for SketchyBar (`/tmp/automactile.state`).
    public func sketchybarStateText() -> String {
        var lines: [String] = []
        let activeIdx = min(activeMon, max(monitors.count - 1, 0))
        for (monIdx, mon) in monitors.enumerated() {
            let disp = mon.info.arrangementID
            let wsNum = mon.activeWS + 1
            let layout = mon.effectiveLayout(mon.activeWS).shortName
            let isAct = (monIdx == activeIdx) ? 1 : 0
            let isPaused = paused ? 1 : 0
            lines.append("M|\(disp)|\(wsNum)|\(layout)|\(isAct)|\(isPaused)")
            for (wsIdx, ws) in mon.workspaces.enumerated() {
                for id in ws.allWindows() {
                    let meta = platform.getWindowMeta(id)
                    let key = meta.bundleID.isEmpty ? meta.appName : meta.bundleID
                    lines.append("W|\(disp)|\(wsIdx + 1)|\(key)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public func switchWorkspaceOnDisplay(arrangementID: Int, targetWS: Int) {
        guard !paused, let monIdx = monitors.firstIndex(where: { $0.info.arrangementID == arrangementID }) else { return }
        switchWorkspaceOnMonitor(monIdx, targetWS: targetWS, newlyOpened: nil)
    }

    public func cycleLayoutOnDisplay(arrangementID: Int) {
        guard !paused, let monIdx = monitors.firstIndex(where: { $0.info.arrangementID == arrangementID }) else { return }
        let next = monitors[monIdx].activeWorkspace.layout.cycled(isVerticalMonitor: monitors[monIdx].info.isVertical)
        applyWorkspaceLayout(monIdx: monIdx, next: next)
    }

    public func takeNotice() -> String? {
        defer { pendingNotice = nil }
        return pendingNotice
    }

    public var isAnimating: Bool { animator.isActive }
    public var isPlacing: Bool { platform.isPlacing() }

    public func animationIntervalUs() -> UInt64 {
        var maxHz: UInt32 = 0
        for id in animator.activeIDs {
            if let loc = findWindow(id) {
                maxHz = max(maxHz, monitors[loc.monIdx].info.refreshHz)
            }
        }
        if maxHz == 0 && !monitors.isEmpty {
            maxHz = monitors[min(activeMon, monitors.count - 1)].info.refreshHz
        }
        let monHz = min(max(maxHz > 1 ? maxHz : 60, 30), 240)
        let effFps = min(animator.targetFPS, monHz)
        return max(1_000_000 / UInt64(effFps), 4_000)
    }

    public func trayState() -> TrayState {
        guard !monitors.isEmpty else {
            return TrayState(
                summary: paused ? "1·\(config.defaultLayout.shortName) ⏸" : "1·\(config.defaultLayout.shortName)",
                activeWorkspace: 1,
                activeLayout: config.defaultLayout,
                activeIsVertical: false,
                paused: paused
            )
        }
        let activeIdx = min(activeMon, monitors.count - 1)
        let activeM = monitors[activeIdx]
        let activeWSNum = activeM.activeWS + 1
        let activeLayout = activeM.effectiveLayout(activeM.activeWS)
        let pauseTag = paused ? " ⏸" : ""

        let summary: String
        if monitors.count == 1 || !config.monitorBadges {
            summary = "\(activeWSNum)·\(activeLayout.shortName)\(pauseTag)"
        } else {
            let parts = monitors.enumerated().map { (i, m) -> String in
                let mark = (i == activeIdx) ? "*" : ""
                let lm = m.effectiveLayout(m.activeWS).shortName
                return "\(m.activeWS + 1):\(lm)\(mark)"
            }
            summary = parts.joined(separator: " │ ") + pauseTag
        }

        return TrayState(
            summary: summary,
            activeWorkspace: activeWSNum,
            activeLayout: activeLayout,
            activeIsVertical: activeM.info.isVertical,
            paused: paused
        )
    }

    private func cancelWindowAnim(_ id: WinID) {
        animator.cancel(id)
        platform.cancelPlacement(id)
    }

    private func cancelAllAnims() {
        animator.cancelAll()
        platform.cancelAllPlacements()
    }

    // MARK: Startup & Adoption

    public func adoptExistingWindows() {
        adoptUnmanagedVisibleWindows()
        if let fg = platform.getForegroundWindow(), let loc = findWindow(fg) {
            setFocusState(fg, loc: loc)
        }
        retileAll(animate: false)
        refreshAllBorders()
    }

    /// Discovers any newly opened visible windows that did not trigger an AXWindowCreated notification
    /// (e.g. Gecko/Zen remote `--new-window` or Electron `code -n`) and tiles them immediately.
    public func adoptNewVisibleWindows() {
        guard !paused && !monitors.isEmpty else { return }
        for id in platform.enumerateVisibleWindows() {
            if findWindow(id) == nil && !hiddenByWM.contains(id) {
                onWindowShow(id)
            }
        }
    }

    private func adoptUnmanagedVisibleWindows() {
        guard !monitors.isEmpty else { return }
        let existing = platform.enumerateVisibleWindows()
        var adopted: [(Int, WinID)] = []

        for id in existing {
            if findWindow(id) != nil || hiddenByWM.contains(id) || platform.isMinimized(id) { continue }
            let eligibility = platform.classifyWindow(id, config: config)
            if eligibility == .ignore { continue }
            let monIdx = monitorIndexForWindow(id)
            if platform.isFullscreen(id, monitorRect: monitors[monIdx].info.monitorRect) { continue }

            switch eligibility {
            case .tile:
                monitors[monIdx].activeWorkspace.tiled.append(id)
                _ = ensureMinSize(id)
                adopted.append((monIdx, id))
            case .float:
                monitors[monIdx].activeWorkspace.floating.append(id)
                adopted.append((monIdx, id))
            case .ignore:
                break
            }
        }

        // Front-to-back enumeration -> seed openOrder bottom-to-top so frontmost is newest.
        for (monIdx, id) in adopted.reversed() {
            monitors[monIdx].activeWorkspace.recordOpen(id)
        }
    }

    // MARK: Animation & Landing

    public func tickAnimations() {
        guard animator.isActive else { return }
        let updates = animator.step(now: monotonicSeconds())
        guard !updates.isEmpty else { return }
        platform.enqueueWindowRects(updates)
    }

    public func handlePlacementLanded(_ landing: PlacementLanding) {
        guard !animator.isAnimating(landing.id), let actual = landing.actual else { return }
        verifyPlacedMinSizes([(landing.id, landing.target, actual)])
        updateBorderForWindow(landing.id, rectOverride: actual)
    }

    // MARK: Window Lifecycle Events

    public func handleWinEvent(_ ev: WmWinEvent) {
        switch ev {
        case .show(let id): onWindowShow(id)
        case .hide(let id): onWindowHide(id)
        case .destroy(let id): onWindowDestroy(id)
        case .foreground(let id): onForegroundChange(id)
        case .minimizeStart(let id): onMinimizeStart(id)
        case .minimizeEnd(let id): onMinimizeEnd(id)
        case .moveSizeStart(let id): onMoveSizeStart(id)
        case .moveSizeChanged(let id): onMoveSizeChanged(id)
        case .moveSizeEnd(let id): onMoveSizeEnd(id)
        }
    }

    public func handleAction(_ action: HotkeyAction) -> Bool {
        switch action {
        case .quit: return true
        case .togglePause:
            togglePause()
            return false
        case .reloadConfig:
            return false
        default: break
        }

        guard !paused && !monitors.isEmpty else { return false }

        if action != .closeWindow {
            pendingFocus = nil
            prevFocused = nil
        }

        switch action {
        case .focus(let dir): focusDirection(dir)
        case .swap(let dir): swapDirection(dir)
        case .resize(let dir): resizeFocused(dir)
        case .focusMonitor(let delta): focusMonitorDelta(delta)
        case .moveMonitor(let delta): moveWindowMonitorDelta(delta)
        case .cycleLayout: cycleLayout()
        case .setLayout(let mode): setLayout(mode)
        case .toggleFloat: toggleFloat()
        case .toggleMonocle: toggleMonocle()
        case .closeWindow: closeFocusedWindow()
        case .switchWorkspace(let ws): switchWorkspace(ws)
        case .moveToWorkspace(let ws): moveFocusedToWorkspace(ws)
        case .reloadConfig, .togglePause, .quit, .launch: break
        }
        return false
    }

    public func togglePause() {
        paused.toggle()
        if paused {
            pendingFocus = nil
            prevFocused = nil
            cancelAllAnims()
            platform.clearAllBorderOverlays()
        } else {
            retileAll(animate: true)
            refreshAllBorders()
        }
    }

    public func reloadWM(_ newCfg: Config) {
        config = newCfg
        animator.updateConfig(config.animations)
        if !config.animations.enabled { platform.cancelAllPlacements() }
        minSizes.removeAll()
        pendingFocus = nil
        prevFocused = nil

        let freshMonitors = platform.enumerateMonitors()
        if !freshMonitors.isEmpty { reconcileMonitors(freshMonitors) }

        var toUnmanage: [WinID] = []
        var toFloat: [(Int, Int, WinID)] = []
        for (monIdx, mon) in monitors.enumerated() {
            for (wsIdx, ws) in mon.workspaces.enumerated() {
                for id in ws.tiled {
                    if !platform.isWindowValid(id) { toUnmanage.append(id); continue }
                    let meta = platform.getWindowMeta(id)
                    if config.shouldIgnore(appName: meta.appName, bundleID: meta.bundleID) {
                        toUnmanage.append(id)
                    } else if config.shouldFloat(appName: meta.appName, title: meta.title) {
                        toFloat.append((monIdx, wsIdx, id))
                    }
                }
                for id in ws.floating {
                    if !platform.isWindowValid(id) { toUnmanage.append(id); continue }
                    let meta = platform.getWindowMeta(id)
                    if config.shouldIgnore(appName: meta.appName, bundleID: meta.bundleID) {
                        toUnmanage.append(id)
                    }
                }
            }
        }

        for id in toUnmanage {
            cancelWindowAnim(id)
            floatingRects.removeValue(forKey: id)
            savedTileSlots.removeValue(forKey: id)
            platform.clearBorderOverlay(id: id)
            if let loc = findWindow(id) {
                monitors[loc.monIdx].workspaces[loc.wsIdx].removeWindow(id)
            }
            if hiddenByWM.remove(id) != nil {
                platform.unparkWindow(id, to: savedRestoreRects.removeValue(forKey: id))
            }
            if focusedID == id { focusedID = nil }
        }

        for (monIdx, wsIdx, id) in toFloat {
            savedTileSlots.removeValue(forKey: id)
            if let pos = monitors[monIdx].workspaces[wsIdx].tiled.firstIndex(of: id) {
                monitors[monIdx].workspaces[wsIdx].tiled.remove(at: pos)
                monitors[monIdx].workspaces[wsIdx].minimized.remove(id)
                if monitors[monIdx].workspaces[wsIdx].monocle == id {
                    monitors[monIdx].workspaces[wsIdx].monocle = nil
                }
                monitors[monIdx].workspaces[wsIdx].ratios.removeAll()
                if !monitors[monIdx].workspaces[wsIdx].floating.contains(id) {
                    monitors[monIdx].workspaces[wsIdx].floating.append(id)
                }
            }
        }

        adoptUnmanagedVisibleWindows()
        if !paused {
            if let fg = platform.getForegroundWindow(), let loc = findWindow(fg) {
                setFocusState(fg, loc: loc)
            }
            retileAll(animate: true)
            refreshAllBorders()
        }
    }

    public func retileAll(animate: Bool) {
        for monIdx in 0..<monitors.count {
            retileMonitor(monIdx, newlyOpened: nil, animate: animate)
        }
    }

    public func onDisplayChange() {
        let fresh = platform.enumerateMonitors()
        guard !fresh.isEmpty else { return }
        cancelAllAnims()
        reconcileMonitors(fresh)
        minSizes.removeAll()
        // Repark hidden windows to the new outer display corner.
        let parkPt = computeParkPoint(monitors: monitors.map(\.info))
        for id in hiddenByWM {
            let fallback = savedRestoreRects[id] ?? monitors[0].info.workArea.inset(config.outerGap)
            platform.parkWindow(id, at: parkPt, restoreRect: fallback)
        }
        if !paused {
            retileAll(animate: false)
            refreshAllBorders()
        }
    }

    public func reconcileMonitors(_ fresh: [MonitorInfo]) {
        var oldMonitors = monitors
        monitors = []
        var newMonitors: [MonitorState] = []
        newMonitors.reserveCapacity(fresh.count)

        for rawInfo in fresh {
            let info = Self.withBarHeight(rawInfo, barHeight: config.barHeight)
            let matchedIdx = oldMonitors.firstIndex(where: { $0.info.id == info.id || $0.info.name == info.name })
            var state: MonitorState
            if let idx = matchedIdx {
                state = oldMonitors.remove(at: idx)
                state.info = info
                state.clampVerticalLayouts()
            } else {
                state = MonitorState(info: info, defaultLayout: config.defaultLayout)
            }
            state.clampVerticalLayouts()
            newMonitors.append(state)
        }

        let fallbackIdx = newMonitors.firstIndex(where: { $0.info.isPrimary }) ?? 0
        let parkPt = computeParkPoint(monitors: newMonitors.map(\.info))

        for removed in oldMonitors {
            for wsIdx in 0..<WORKSPACE_COUNT {
                let wasActive = (wsIdx == removed.activeWS)
                let dstActive = (wsIdx == newMonitors[fallbackIdx].activeWS)
                let srcWS = removed.workspaces[wsIdx]

                for id in srcWS.tiled {
                    if !newMonitors[fallbackIdx].workspaces[wsIdx].contains(id) {
                        newMonitors[fallbackIdx].workspaces[wsIdx].tiled.append(id)
                        if srcWS.minimized.contains(id) {
                            newMonitors[fallbackIdx].workspaces[wsIdx].minimized.insert(id)
                        }
                    }
                    syncRescuedVisibility(id: id, wasActive: wasActive, dstActive: dstActive, fallbackArea: newMonitors[fallbackIdx].info.workArea, parkPt: parkPt)
                }
                for id in srcWS.floating {
                    if !newMonitors[fallbackIdx].workspaces[wsIdx].contains(id) {
                        newMonitors[fallbackIdx].workspaces[wsIdx].floating.append(id)
                    }
                    syncRescuedVisibility(id: id, wasActive: wasActive, dstActive: dstActive, fallbackArea: newMonitors[fallbackIdx].info.workArea, parkPt: parkPt)
                }
                for id in srcWS.openOrder where newMonitors[fallbackIdx].workspaces[wsIdx].contains(id) {
                    newMonitors[fallbackIdx].workspaces[wsIdx].recordOpen(id)
                }
                for id in srcWS.tiled { newMonitors[fallbackIdx].workspaces[wsIdx].recordOpen(id) }
                for id in srcWS.floating { newMonitors[fallbackIdx].workspaces[wsIdx].recordOpen(id) }
            }
        }

        monitors = newMonitors
        if activeMon >= monitors.count { activeMon = fallbackIdx }
    }

    private func syncRescuedVisibility(id: WinID, wasActive: Bool, dstActive: Bool, fallbackArea: Rect, parkPt: (Int32, Int32)) {
        if wasActive && !dstActive {
            let restore = platform.getVisualRect(id) ?? fallbackArea.inset(config.outerGap)
            savedRestoreRects[id] = restore
            hiddenByWM.insert(id)
            platform.clearBorderOverlay(id: id)
            platform.parkWindow(id, at: parkPt, restoreRect: restore)
        } else if !wasActive && dstActive {
            hiddenByWM.remove(id)
            platform.unparkWindow(id, to: savedRestoreRects.removeValue(forKey: id) ?? fallbackArea.inset(config.outerGap))
        }
    }

    public func shutdown() {
        cancelAllAnims()
        platform.clearAllBorderOverlays()
        hiddenByWM.removeAll()
        savedRestoreRects.removeAll()
        platform.restoreAllParkedWindows()
    }

    // MARK: Private Event Handlers

    private func onWindowShow(_ id: WinID) {
        guard !paused && !hiddenByWM.contains(id) && !monitors.isEmpty else { return }

        if let loc = findWindow(id) {
            if monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.remove(id) != nil,
               monitors[loc.monIdx].activeWS == loc.wsIdx {
                if loc.isFloating {
                    platform.raiseWindow(id)
                } else {
                    retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
                }
            }
            return
        }

        if platform.isMinimized(id) { return }
        let eligibility = platform.classifyWindow(id, config: config)
        if eligibility == .ignore { return }

        let monIdx = monitorIndexForWindow(id)
        if platform.isFullscreen(id, monitorRect: monitors[monIdx].info.monitorRect) { return }

        let wsIdx = monitors[monIdx].activeWS
        pruneDeadWindows(monIdx: monIdx, wsIdx: wsIdx)
        pendingFocus = nil

        switch eligibility {
        case .tile:
            _ = ensureMinSize(id)
            if !canFitWindow(monIdx: monIdx, wsIdx: wsIdx, extraID: id) {
                if let dstWS = findNextWorkspaceThatFits(monIdx: monIdx, startWS: wsIdx, id: id) {
                    monitors[monIdx].workspaces[dstWS].monocle = nil
                    monitors[monIdx].workspaces[dstWS].ratios.removeAll()
                    monitors[monIdx].workspaces[dstWS].tiled.append(id)
                    monitors[monIdx].workspaces[dstWS].recordOpen(id)
                    monitors[monIdx].workspaces[dstWS].lastFocused = id
                    pendingNotice = "Workspace \(wsIdx + 1) full — moved new window to WS \(dstWS + 1)"
                    switchWorkspaceOnMonitor(monIdx, targetWS: dstWS, newlyOpened: id)
                    return
                }
                monitors[monIdx].workspaces[wsIdx].floating.append(id)
                monitors[monIdx].workspaces[wsIdx].recordOpen(id)
                monitors[monIdx].workspaces[wsIdx].lastFocused = id
                pendingNotice = "All 9 workspaces full — opened window floating"
                setFocusState(id, loc: WindowLoc(monIdx: monIdx, wsIdx: wsIdx, isFloating: true))
                return
            }

            monitors[monIdx].workspaces[wsIdx].monocle = nil
            let insertPos = focusedID
                .flatMap { fg in monitors[monIdx].workspaces[wsIdx].tiled.firstIndex(of: fg) }
                .map { $0 + 1 } ?? monitors[monIdx].workspaces[wsIdx].tiled.count
            monitors[monIdx].workspaces[wsIdx].tiled.insert(id, at: insertPos)
            monitors[monIdx].workspaces[wsIdx].recordOpen(id)
            monitors[monIdx].workspaces[wsIdx].ratios.removeAll()
            monitors[monIdx].workspaces[wsIdx].lastFocused = id

            activeMon = monIdx
            retileMonitor(monIdx, newlyOpened: id, animate: true)
            platform.focusWindow(id)
            setFocusState(id, loc: WindowLoc(monIdx: monIdx, wsIdx: wsIdx, isFloating: false))

        case .float:
            monitors[monIdx].workspaces[wsIdx].floating.append(id)
            monitors[monIdx].workspaces[wsIdx].recordOpen(id)
            monitors[monIdx].workspaces[wsIdx].lastFocused = id
            platform.focusWindow(id)
            setFocusState(id, loc: WindowLoc(monIdx: monIdx, wsIdx: wsIdx, isFloating: true))

        case .ignore:
            break
        }
    }

    private func onWindowHide(_ id: WinID) {
        if hiddenByWM.contains(id) || platform.isMinimized(id) { return }
        if platform.isWindowValid(id) && platform.isWindowVisible(id) { return }
        removeManagedWindow(id)
    }

    private func onWindowDestroy(_ id: WinID) {
        hiddenByWM.remove(id)
        savedRestoreRects.removeValue(forKey: id)
        removeManagedWindow(id)
    }

    private func removeManagedWindow(_ id: WinID) {
        guard let loc = findWindow(id) else { return }
        cancelWindowAnim(id)
        minSizes.removeValue(forKey: id)
        floatingRects.removeValue(forKey: id)
        savedTileSlots.removeValue(forKey: id)
        platform.clearBorderOverlay(id: id)
        if draggingID == id {
            draggingID = nil
            dragStartRect = nil
        }

        let now = monotonicSeconds()
        let wasFocused = wasRecentlyFocused(id, now: now)
        if prevFocused?.0 == id { prevFocused = nil }
        if pendingFocus?.id == id { pendingFocus = nil }

        let isActiveWS = (monitors[loc.monIdx].activeWS == loc.wsIdx)
        let nextFocus: WinID?
        if isActiveWS && wasFocused && !paused {
            let ws = monitors[loc.monIdx].workspaces[loc.wsIdx]
            nextFocus = ws.predecessorInOpenOrder(id) { self.isFocusCandidate(ws: ws, id: $0) }
        } else {
            nextFocus = nil
        }

        monitors[loc.monIdx].workspaces[loc.wsIdx].removeWindow(id)

        if isActiveWS && !paused {
            if !loc.isFloating {
                retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
            }
            if wasFocused {
                focusReplacementOnMonitor(loc.monIdx, preferred: nextFocus, guardCloseRace: true)
            }
        } else if focusedID == id {
            focusedID = nil
        }
    }

    private func onForegroundChange(_ id: WinID) {
        guard !paused else { return }
        let now = monotonicSeconds()
        if id == 0 {
            if let prev = focusedID {
                focusedID = nil
                prevFocused = (prev, now)
                updateBorderForWindow(prev, rectOverride: nil)
            }
            return
        }

        // If the user focused a parked window via Cmd+Tab / Spotlight / Dock, switch straight to its workspace.
        if hiddenByWM.contains(id) {
            if now - lastWorkspaceSwitchAt > workspaceSwitchGuardWindow, let loc = findWindow(id) {
                switchWorkspaceOnMonitor(loc.monIdx, targetWS: loc.wsIdx, newlyOpened: nil)
                platform.focusWindow(id)
                setFocusState(id, loc: loc)
            }
            return
        }

        if var pending = pendingFocus {
            let isNewEligible = (findWindow(id) == nil && platform.classifyWindow(id, config: config) != .ignore)
            if id == pending.id || isNewEligible {
                pendingFocus = nil
            } else if now - pending.at <= closeFocusGuardWindow
                && platform.isWindowValid(pending.id)
                && platform.isWindowVisible(pending.id)
                && !platform.isMinimized(pending.id) {
                if platform.getForegroundWindow() == pending.id { return }
                if pending.retriesLeft > 0 {
                    pending.retriesLeft -= 1
                    pendingFocus = pending
                    platform.focusWindow(pending.id)
                    return
                }
                pendingFocus = nil
            } else {
                pendingFocus = nil
            }
        }

        if let prev = focusedID, prev != id, !hiddenByWM.contains(prev), findWindow(prev) != nil,
           !platform.isWindowValid(prev) {
            removeManagedWindow(prev)
            if pendingFocus != nil { return }
        }

        if findWindow(id) == nil {
            onWindowShow(id)
        }

        if let loc = findWindow(id) {
            if let prev = focusedID, prev != id {
                prevFocused = (prev, now)
            }
            setFocusState(id, loc: loc)
        } else if let prev = focusedID {
            focusedID = nil
            prevFocused = (prev, now)
            updateBorderForWindow(prev, rectOverride: nil)
        }
    }

    private func onMinimizeStart(_ id: WinID) {
        guard !paused, let loc = findWindow(id) else { return }
        let isActiveWS = (monitors[loc.monIdx].activeWS == loc.wsIdx)
        let wasFocused = wasRecentlyFocused(id, now: monotonicSeconds())
        let nextFocus: WinID?
        if isActiveWS && wasFocused {
            let ws = monitors[loc.monIdx].workspaces[loc.wsIdx]
            nextFocus = ws.predecessorInOpenOrder(id) { self.isFocusCandidate(ws: ws, id: $0) }
        } else {
            nextFocus = nil
        }

        cancelWindowAnim(id)
        platform.clearBorderOverlay(id: id)
        monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.insert(id)

        if isActiveWS {
            if !loc.isFloating { retileMonitor(loc.monIdx, newlyOpened: nil, animate: true) }
            if wasFocused {
                if prevFocused?.0 == id { prevFocused = nil }
                focusReplacementOnMonitor(loc.monIdx, preferred: nextFocus, guardCloseRace: true)
            }
        }
    }

    private func onMinimizeEnd(_ id: WinID) {
        guard !paused else { return }
        if let loc = findWindow(id) {
            if monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.remove(id) != nil,
               monitors[loc.monIdx].activeWS == loc.wsIdx {
                if loc.isFloating {
                    platform.raiseWindow(id)
                } else {
                    retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
                }
                setFocusState(id, loc: loc)
            }
        } else {
            onWindowShow(id)
        }
    }

    private func onMoveSizeStart(_ id: WinID) {
        guard !paused, let loc = findWindow(id) else { return }
        cancelWindowAnim(id)
        let isFreeMoving = loc.isFloating || monitors[loc.monIdx].effectiveLayout(loc.wsIdx) == .floating
        if isFreeMoving {
            if let live = platform.getVisualRect(id) {
                updateBorderForWindow(id, rectOverride: live)
            }
        } else {
            platform.clearBorderOverlay(id: id)
            draggingID = id
            dragStartRect = platform.getVisualRect(id)
        }
    }

    private func onMoveSizeChanged(_ id: WinID) {
        // WindowServer-direct CGS border sync already ran on main; avoid AX IPC per drag pixel.
        _ = id
    }

    private func onMoveSizeEnd(_ id: WinID) {
        let wasDragging = (draggingID == id)
        let startRect = dragStartRect
        dragStartRect = nil
        if wasDragging { draggingID = nil }
        guard !paused, let loc = findWindow(id) else { return }
        guard monitors[loc.monIdx].activeWS == loc.wsIdx else { return }

        if loc.isFloating {
            if let r = platform.getVisualRect(id) { floatingRects[id] = r }
            let dropPt = platform.getCursorPos() ?? platform.getVisualRect(id)?.center
            if let (px, py) = dropPt {
                let dstMon = monitorIndexForPoint(px, py)
                if dstMon != loc.monIdx {
                    transferFloatingWindow(id, from: loc.monIdx, to: dstMon, reposition: false)
                    return
                }
            }
            updateBorderForWindow(id, rectOverride: nil)
            return
        }

        if monitors[loc.monIdx].effectiveLayout(loc.wsIdx) == .floating {
            let dropPt = platform.getCursorPos() ?? platform.getVisualRect(id)?.center
            if let (px, py) = dropPt {
                let dstMon = monitorIndexForPoint(px, py)
                if dstMon != loc.monIdx {
                    transferTiledWindow(id, from: loc.monIdx, to: dstMon, dropPt: (px, py))
                    return
                }
            }
            updateBorderForWindow(id, rectOverride: nil)
            return
        }

        if platform.isFullscreen(id, monitorRect: monitors[loc.monIdx].info.monitorRect) { return }

        let endRect = platform.getVisualRect(id)
        let dropPt = platform.getCursorPos() ?? endRect?.center

        if let (px, py) = dropPt {
            let dstMon = monitorIndexForPoint(px, py)
            if dstMon != loc.monIdx {
                transferTiledWindow(id, from: loc.monIdx, to: dstMon, dropPt: (px, py))
                return
            }

            let wasMoved: Bool
            if let s = startRect, let e = endRect {
                let sizeChanged = abs(s.width - e.width) > 16 || abs(s.height - e.height) > 16
                wasMoved = !sizeChanged
            } else {
                wasMoved = true
            }

            if wasMoved {
                let targetSlots = computeActiveRects(loc.monIdx)
                if let (dropID, _) = targetSlots.first(where: { $0.0 != id && $0.1.containsPoint(px, py) }),
                   let a = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: id),
                   let b = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: dropID) {
                    monitors[loc.monIdx].activeWorkspace.tiled.swapAt(a, b)
                }
            }
        }

        retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
    }

    // MARK: Directional Focus, Swap, Resize, Monitors

    private static func stackStep(isVertical: Bool, dir: Direction) -> Int? {
        if isVertical {
            switch dir {
            case .up: return -1
            case .down: return 1
            case .left, .right: return nil
            }
        } else {
            switch dir {
            case .left: return -1
            case .right: return 1
            case .up, .down: return nil
            }
        }
    }

    private func focusDirection(_ dir: Direction) {
        let originID = currentFocusedManaged()

        if let origin = originID, let loc = findWindow(origin) {
            let mon = monitors[loc.monIdx]
            if !loc.isFloating && mon.activeWS == loc.wsIdx && mon.effectiveLayout(loc.wsIdx) == .stacking {
                let active = mon.activeWorkspace.activeTiled()
                if let idx = active.firstIndex(of: origin), let step = Self.stackStep(isVertical: mon.info.isVertical, dir: dir) {
                    let next = idx + step
                    if next >= 0 && next < active.count {
                        let target = active[next]
                        platform.focusWindow(target)
                        setFocusState(target, loc: loc)
                        return
                    }
                }
                let otherMons = monitors.enumerated().filter { $0.offset != loc.monIdx }.map { ($0.offset, $0.element.info.workArea) }
                if let nextMon = findNeighbor(origin: mon.info.workArea, candidates: otherMons, dir: dir) {
                    activeMon = nextMon
                    focusFallbackOnMonitor(nextMon)
                }
                return
            }
        }

        let allCandidates = collectAllVisibleWindowRects()
        if let origin = originID, let (_, originRect) = allCandidates.first(where: { $0.0 == origin }) {
            let others = allCandidates.filter { $0.0 != origin }
            if let target = findNeighbor(origin: originRect, candidates: others, dir: dir),
               let loc = findWindow(target) {
                platform.focusWindow(target)
                setFocusState(target, loc: loc)
                return
            }
        }

        let curMon = resolveActiveMonitor()
        let otherMons = monitors.enumerated().filter { $0.offset != curMon }.map { ($0.offset, $0.element.info.workArea) }
        if let nextMon = findNeighbor(origin: monitors[curMon].info.workArea, candidates: otherMons, dir: dir) {
            activeMon = nextMon
            focusFallbackOnMonitor(nextMon)
        }
    }

    private func swapDirection(_ dir: Direction) {
        guard let id = currentFocusedManaged(), let loc = findWindow(id),
              monitors[loc.monIdx].activeWS == loc.wsIdx else { return }

        if loc.isFloating {
            moveFloatingDirection(id, loc: loc, dir: dir)
            return
        }

        if monitors[loc.monIdx].effectiveLayout(loc.wsIdx) == .stacking {
            let isVert = monitors[loc.monIdx].info.isVertical
            let active = monitors[loc.monIdx].activeWorkspace.activeTiled()
            if let idx = active.firstIndex(of: id), let step = Self.stackStep(isVertical: isVert, dir: dir) {
                let next = idx + step
                if next >= 0 && next < active.count {
                    let neighbor = active[next]
                    if let a = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: id),
                       let b = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: neighbor) {
                        monitors[loc.monIdx].activeWorkspace.tiled.swapAt(a, b)
                        retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
                    }
                    return
                }
            }
            let otherMons = monitors.enumerated().filter { $0.offset != loc.monIdx }.map { ($0.offset, $0.element.info.workArea) }
            if let dstMon = findNeighbor(origin: monitors[loc.monIdx].info.workArea, candidates: otherMons, dir: dir) {
                transferTiledWindow(id, from: loc.monIdx, to: dstMon, dropPt: nil)
            }
            return
        }

        let slots = computeActiveRects(loc.monIdx)
        guard let (_, originRect) = slots.first(where: { $0.0 == id }) else { return }
        let intra = slots.filter { $0.0 != id }

        if let neighbor = findNeighbor(origin: originRect, candidates: intra, dir: dir),
           let a = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: id),
           let b = monitors[loc.monIdx].activeWorkspace.tiled.firstIndex(of: neighbor) {
            monitors[loc.monIdx].activeWorkspace.tiled.swapAt(a, b)
            retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
            return
        }

        let otherMons = monitors.enumerated().filter { $0.offset != loc.monIdx }.map { ($0.offset, $0.element.info.workArea) }
        if let dstMon = findNeighbor(origin: monitors[loc.monIdx].info.workArea, candidates: otherMons, dir: dir) {
            transferTiledWindow(id, from: loc.monIdx, to: dstMon, dropPt: nil)
        }
    }

    private func resizeFocused(_ dir: Direction) {
        guard let id = currentFocusedManaged(), let loc = findWindow(id),
              monitors[loc.monIdx].activeWS == loc.wsIdx else { return }

        if loc.isFloating {
            resizeFloatingDirection(id, loc: loc, dir: dir)
            return
        }

        let active = monitors[loc.monIdx].activeWorkspace.activeTiled()
        guard let focusedIdx = active.firstIndex(of: id) else { return }
        let mins = active.map { minSizeOf($0) }
        let mon = monitors[loc.monIdx]
        if mon.activeWorkspace.monocle != nil { return }

        var ratios = mon.activeWorkspace.ratios
        let changed = adjustRatio(
            workArea: mon.info.workArea,
            requestedMode: mon.activeWorkspace.layout,
            isVerticalMonitor: mon.info.isVertical,
            mins: mins,
            focusedIdx: focusedIdx,
            ratios: &ratios,
            outerGap: config.outerGap,
            innerGap: config.innerGap,
            dir: dir,
            step: config.resizeStep
        )
        if changed {
            monitors[loc.monIdx].activeWorkspace.ratios = ratios
            retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
        }
    }

    private func focusMonitorDelta(_ delta: Int) {
        guard monitors.count >= 2 else { return }
        let cur = resolveActiveMonitor()
        let next = ((cur + delta) % monitors.count + monitors.count) % monitors.count
        activeMon = next
        focusFallbackOnMonitor(next)
    }

    private func moveWindowMonitorDelta(_ delta: Int) {
        guard monitors.count >= 2,
              let id = currentFocusedManaged(),
              let loc = findWindow(id),
              monitors[loc.monIdx].activeWS == loc.wsIdx else { return }
        let dst = ((loc.monIdx + delta) % monitors.count + monitors.count) % monitors.count
        if dst == loc.monIdx { return }
        if loc.isFloating {
            transferFloatingWindow(id, from: loc.monIdx, to: dst, reposition: true)
        } else {
            transferTiledWindow(id, from: loc.monIdx, to: dst, dropPt: nil)
        }
    }

    // MARK: Floating Window Move/Resize/Transfer & Pop-to-Floating

    private func moveFloatingDirection(_ id: WinID, loc: WindowLoc, dir: Direction) {
        guard let cur = animator.targetRect(id) ?? platform.getVisualRect(id) else { return }
        let workArea = monitors[loc.monIdx].info.workArea
        let (target, atEdge) = stepFloatingMove(cur: cur, workArea: workArea, dir: dir, stepFrac: config.resizeStep)

        if atEdge {
            let otherMons = monitors.enumerated().filter { $0.offset != loc.monIdx }.map { ($0.offset, $0.element.info.workArea) }
            if let dstMon = findNeighbor(origin: workArea, candidates: otherMons, dir: dir) {
                transferFloatingWindow(id, from: loc.monIdx, to: dstMon, reposition: true)
                return
            }
        }
        if target != cur {
            floatingRects[id] = target
            let start = platform.getVisualRect(id) ?? cur
            applyFloatingRect(id, start: start, target: target)
        }
    }

    private func resizeFloatingDirection(_ id: WinID, loc: WindowLoc, dir: Direction) {
        let minSize = ensureMinSize(id)
        guard let cur = animator.targetRect(id) ?? platform.getVisualRect(id) else { return }
        let workArea = monitors[loc.monIdx].info.workArea
        let target = stepFloatingResize(cur: cur, workArea: workArea, minSize: minSize, dir: dir, stepFrac: config.resizeStep)
        if target != cur {
            floatingRects[id] = target
            let start = platform.getVisualRect(id) ?? cur
            applyFloatingRect(id, start: start, target: target)
        }
    }

    private func transferFloatingWindow(_ id: WinID, from srcMon: Int, to dstMon: Int, reposition: Bool) {
        let curRect = animator.targetRect(id) ?? platform.getVisualRect(id)
        cancelWindowAnim(id)
        monitors[srcMon].activeWorkspace.removeWindow(id)
        savedTileSlots.removeValue(forKey: id)

        let dstWS = monitors[dstMon].activeWS
        monitors[dstMon].workspaces[dstWS].floating.append(id)
        monitors[dstMon].workspaces[dstWS].recordOpen(id)
        monitors[dstMon].workspaces[dstWS].lastFocused = id
        minSizes.removeValue(forKey: id)
        activeMon = dstMon

        if reposition, let r = curRect {
            let area = monitors[dstMon].info.workArea
            let (cx, cy) = area.center
            let w = max(min(r.width, area.width), 1)
            let h = max(min(r.height, area.height), 1)
            let dest = Rect(left: cx - w / 2, top: cy - h / 2, right: cx - w / 2 + w, bottom: cy - h / 2 + h)
            floatingRects[id] = dest
            applyFloatingRect(id, start: platform.getVisualRect(id) ?? r, target: dest)
            platform.focusWindow(id)
        } else if let r = platform.getVisualRect(id) {
            floatingRects[id] = r
        }

        setFocusState(id, loc: WindowLoc(monIdx: dstMon, wsIdx: dstWS, isFloating: true))
    }

    private func transferTiledWindow(_ id: WinID, from srcMon: Int, to dstMon: Int, dropPt: (Int32, Int32)?) {
        monitors[srcMon].activeWorkspace.removeWindow(id)
        let dstWSIdx = monitors[dstMon].activeWS

        let insertIdx = dropPt.flatMap { (px, py) in
            computeActiveRects(dstMon).firstIndex(where: { $0.1.containsPoint(px, py) })
        }

        monitors[dstMon].workspaces[dstWSIdx].monocle = nil
        monitors[dstMon].workspaces[dstWSIdx].ratios.removeAll()
        if let idx = insertIdx {
            let clamped = min(idx, monitors[dstMon].workspaces[dstWSIdx].tiled.count)
            monitors[dstMon].workspaces[dstWSIdx].tiled.insert(id, at: clamped)
        } else {
            monitors[dstMon].workspaces[dstWSIdx].tiled.append(id)
        }
        monitors[dstMon].workspaces[dstWSIdx].recordOpen(id)
        monitors[dstMon].workspaces[dstWSIdx].lastFocused = id

        minSizes.removeValue(forKey: id)
        _ = ensureMinSize(id)
        activeMon = dstMon

        retileMonitor(srcMon, newlyOpened: nil, animate: true)
        retileMonitor(dstMon, newlyOpened: nil, animate: true)
        platform.focusWindow(id)
        setFocusState(id, loc: WindowLoc(monIdx: dstMon, wsIdx: dstWSIdx, isFloating: false))
    }

    public func cycleLayout() {
        let monIdx = resolveActiveMonitor()
        let mon = monitors[monIdx]
        let next = mon.activeWorkspace.layout.cycled(isVerticalMonitor: mon.info.isVertical)
        applyWorkspaceLayout(monIdx: monIdx, next: next)
    }

    public func setLayout(_ requested: LayoutMode) {
        let monIdx = resolveActiveMonitor()
        let next = requested.resolved(isVerticalMonitor: monitors[monIdx].info.isVertical)
        applyWorkspaceLayout(monIdx: monIdx, next: next)
    }

    private func applyWorkspaceLayout(monIdx: Int, next: LayoutMode) {
        let wasFloating = (monitors[monIdx].effectiveLayout(monitors[monIdx].activeWS) == .floating)
        if next == monitors[monIdx].activeWorkspace.layout && monitors[monIdx].activeWorkspace.monocle == nil {
            return
        }
        monitors[monIdx].activeWorkspace.layout = next
        monitors[monIdx].activeWorkspace.ratios.removeAll()
        monitors[monIdx].activeWorkspace.monocle = nil

        let activeWindows = monitors[monIdx].activeWorkspace.activeTiled()
        if next == .floating {
            for id in activeWindows { cancelWindowAnim(id) }
            refreshMonitorBorders(monIdx)
            return
        }
        for id in activeWindows { animator.cancel(id) }
        if wasFloating { refreshMonitorBorders(monIdx) }
        retileMonitorInner(monIdx, newlyOpened: nil, mode: .instantParallel, depth: 0)
    }

    public func toggleFloat() {
        guard let id = currentFocusedManaged(), let loc = findWindow(id),
              monitors[loc.monIdx].activeWS == loc.wsIdx else { return }
        if monitors[loc.monIdx].effectiveLayout(loc.wsIdx) == .floating { return }

        if loc.isFloating {
            _ = ensureMinSize(id)
            if !canFitWindow(monIdx: loc.monIdx, wsIdx: loc.wsIdx, extraID: id) {
                pendingNotice = "Workspace \(loc.wsIdx + 1) full — kept window floating"
                return
            }
            if let cur = animator.targetRect(id) ?? platform.getVisualRect(id) {
                floatingRects[id] = cur
            }
            cancelWindowAnim(id)
            let savedSlot = savedTileSlots.removeValue(forKey: id)
            monitors[loc.monIdx].workspaces[loc.wsIdx].floating.removeAll { $0 == id }
            monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.remove(id)
            monitors[loc.monIdx].workspaces[loc.wsIdx].monocle = nil
            let insertIdx = savedSlot.map { min($0, monitors[loc.monIdx].workspaces[loc.wsIdx].tiled.count) }
                ?? monitors[loc.monIdx].workspaces[loc.wsIdx].tiled.count
            monitors[loc.monIdx].workspaces[loc.wsIdx].tiled.insert(id, at: insertIdx)
            monitors[loc.monIdx].workspaces[loc.wsIdx].ratios.removeAll()
            retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
            platform.focusWindow(id)
            setFocusState(id, loc: WindowLoc(monIdx: loc.monIdx, wsIdx: loc.wsIdx, isFloating: false))
        } else {
            cancelWindowAnim(id)
            let minSize = ensureMinSize(id)
            let workArea = monitors[loc.monIdx].info.workArea
            let target = computeFloatingTargetRect(
                workArea: workArea, minSize: minSize, outerGap: config.outerGap, saved: floatingRects[id]
            )
            if let pos = monitors[loc.monIdx].workspaces[loc.wsIdx].tiled.firstIndex(of: id) {
                savedTileSlots[id] = pos
                monitors[loc.monIdx].workspaces[loc.wsIdx].tiled.remove(at: pos)
            }
            monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.remove(id)
            if monitors[loc.monIdx].workspaces[loc.wsIdx].monocle == id {
                monitors[loc.monIdx].workspaces[loc.wsIdx].monocle = nil
            }
            monitors[loc.monIdx].workspaces[loc.wsIdx].ratios.removeAll()
            monitors[loc.monIdx].workspaces[loc.wsIdx].floating.append(id)
            floatingRects[id] = target

            retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
            if let cur = platform.getVisualRect(id) {
                applyFloatingRect(id, start: cur, target: target)
            }
            platform.focusWindow(id)
            setFocusState(id, loc: WindowLoc(monIdx: loc.monIdx, wsIdx: loc.wsIdx, isFloating: true))
        }
    }

    public func toggleMonocle() {
        guard let id = currentFocusedManaged(), let loc = findWindow(id),
              !loc.isFloating && monitors[loc.monIdx].activeWS == loc.wsIdx else { return }
        if monitors[loc.monIdx].workspaces[loc.wsIdx].monocle == id {
            monitors[loc.monIdx].workspaces[loc.wsIdx].monocle = nil
        } else {
            monitors[loc.monIdx].workspaces[loc.wsIdx].monocle = id
        }
        retileMonitor(loc.monIdx, newlyOpened: nil, animate: true)
        platform.focusWindow(id)
    }

    private func closeFocusedWindow() {
        if let id = currentFocusedManaged() ?? platform.getForegroundWindow() {
            platform.closeWindow(id)
        }
    }

    // MARK: Workspaces

    public func switchWorkspace(_ targetWS: Int) {
        guard targetWS >= 0 && targetWS < WORKSPACE_COUNT && !monitors.isEmpty else { return }
        switchWorkspaceOnMonitor(resolveActiveMonitor(), targetWS: targetWS, newlyOpened: nil)
    }

    private func switchWorkspaceOnMonitor(_ monIdx: Int, targetWS: Int, newlyOpened: WinID?) {
        guard monIdx < monitors.count && targetWS >= 0 && targetWS < WORKSPACE_COUNT else { return }
        let oldWS = monitors[monIdx].activeWS
        if oldWS == targetWS {
            if let newID = newlyOpened { retileMonitor(monIdx, newlyOpened: newID, animate: true) }
            return
        }

        if let fg = focusedID, monitors[monIdx].workspaces[oldWS].contains(fg) {
            monitors[monIdx].workspaces[oldWS].lastFocused = fg
        }

        pruneDeadWindows(monIdx: monIdx, wsIdx: oldWS)
        pruneDeadWindows(monIdx: monIdx, wsIdx: targetWS)

        let oldWindows = monitors[monIdx].workspaces[oldWS].allWindows()
        let newWindows = monitors[monIdx].workspaces[targetWS].allWindows()
        let newMinimized = monitors[monIdx].workspaces[targetWS].minimized
        let parkPt = computeParkPoint(monitors: monitors.map(\.info))
        let monWorkArea = monitors[monIdx].info.workArea

        for id in oldWindows {
            cancelWindowAnim(id)
            platform.clearBorderOverlay(id: id)
        }

        lastWorkspaceSwitchAt = monotonicSeconds()
        monitors[monIdx].activeWS = targetWS

        // Unpark target workspace windows first (reduces desktop flash).
        for id in newWindows {
            hiddenByWM.remove(id)
            if !newMinimized.contains(id) {
                let restore = savedRestoreRects.removeValue(forKey: id) ?? floatingRects[id]
                platform.unparkWindow(id, to: restore)
            }
        }

        retileMonitor(monIdx, newlyOpened: newlyOpened, animate: newlyOpened != nil)

        // Park old workspace windows cleanly at the outer display corner.
        for id in oldWindows where !monitors[monIdx].workspaces[oldWS].minimized.contains(id) {
            let restore = platform.getVisualRect(id) ?? floatingRects[id] ?? monWorkArea.inset(config.outerGap)
            savedRestoreRects[id] = restore
            hiddenByWM.insert(id)
            platform.parkWindow(id, at: parkPt, restoreRect: restore)
        }

        // Raise any popped floating windows on the newly active workspace so they stay on top of tiles.
        // ponytail: macOS AX cannot set CGWindowLevel without SIP; raising floating windows keeps the layer feel.
        if monitors[monIdx].effectiveLayout(targetWS) != .floating {
            for fh in monitors[monIdx].workspaces[targetWS].floating where !newMinimized.contains(fh) {
                platform.raiseWindow(fh)
            }
        }

        let ws = monitors[monIdx].workspaces[targetWS]
        let focusTarget = newlyOpened.flatMap { platform.isWindowValid($0) ? $0 : nil }
            ?? ws.lastFocused.flatMap { isFocusCandidate(ws: ws, id: $0) ? $0 : nil }
            ?? ws.mostRecentlyOpened { isFocusCandidate(ws: ws, id: $0) }
            ?? ws.activeTiled().first
            ?? ws.floating.first(where: { isFocusCandidate(ws: ws, id: $0) })

        if let target = focusTarget {
            platform.focusWindow(target)
            if let loc = findWindow(target) { setFocusState(target, loc: loc) }
        } else if let prev = focusedID {
            focusedID = nil
            platform.clearBorderOverlay(id: prev)
        }
        refreshMonitorBorders(monIdx)
        activeMon = monIdx
    }

    public func moveFocusedToWorkspace(_ targetWS: Int) {
        guard targetWS >= 0 && targetWS < WORKSPACE_COUNT,
              let id = currentFocusedManaged(),
              let loc = findWindow(id),
              loc.wsIdx != targetWS else { return }

        let nextFocus: WinID?
        if monitors[loc.monIdx].activeWS == loc.wsIdx {
            let ws = monitors[loc.monIdx].workspaces[loc.wsIdx]
            nextFocus = ws.predecessorInOpenOrder(id) { self.isFocusCandidate(ws: ws, id: $0) }
        } else {
            nextFocus = nil
        }

        cancelWindowAnim(id)
        savedTileSlots.removeValue(forKey: id)
        monitors[loc.monIdx].workspaces[loc.wsIdx].removeWindow(id)

        if loc.isFloating {
            monitors[loc.monIdx].workspaces[targetWS].floating.append(id)
        } else {
            monitors[loc.monIdx].workspaces[targetWS].tiled.append(id)
            monitors[loc.monIdx].workspaces[targetWS].ratios.removeAll()
        }
        monitors[loc.monIdx].workspaces[targetWS].recordOpen(id)
        monitors[loc.monIdx].workspaces[targetWS].lastFocused = id

        if monitors[loc.monIdx].activeWS != targetWS {
            let restore = platform.getVisualRect(id) ?? floatingRects[id] ?? monitors[loc.monIdx].info.workArea.inset(config.outerGap)
            savedRestoreRects[id] = restore
            hiddenByWM.insert(id)
            platform.clearBorderOverlay(id: id)
            platform.parkWindow(id, at: computeParkPoint(monitors: monitors.map(\.info)), restoreRect: restore)
        }

        if monitors[loc.monIdx].activeWS == loc.wsIdx {
            if !loc.isFloating { retileMonitor(loc.monIdx, newlyOpened: nil, animate: true) }
            focusReplacementOnMonitor(loc.monIdx, preferred: nextFocus, guardCloseRace: true)
        }
    }

    // MARK: Min Sizes, Layout Placement & Overflow

    private func minSizeOf(_ id: WinID) -> MinSize {
        minSizes[id] ?? .default
    }

    private func ensureMinSize(_ id: WinID) -> MinSize {
        if let cached = minSizes[id] { return cached }
        let m = platform.getWindowMinSize(id)
        minSizes[id] = m
        return m
    }

    public func canFitWindow(monIdx: Int, wsIdx: Int, extraID: WinID) -> Bool {
        let mon = monitors[monIdx]
        var active = mon.workspaces[wsIdx].activeTiled()
        if !active.contains(extraID) { active.append(extraID) }
        let mins = active.map { minSizeOf($0) }
        let res = computeLayout(
            workArea: mon.info.workArea,
            requestedMode: mon.effectiveLayout(wsIdx),
            mins: mins,
            ratios: [],
            outerGap: config.outerGap,
            innerGap: config.innerGap,
            accordionPadding: config.accordionPadding,
            isVerticalMonitor: mon.info.isVertical
        )
        return res.overflow.isEmpty
    }

    private func findNextWorkspaceThatFits(monIdx: Int, startWS: Int, id: WinID) -> Int? {
        for offset in 1..<WORKSPACE_COUNT {
            let cand = (startWS + offset) % WORKSPACE_COUNT
            if canFitWindow(monIdx: monIdx, wsIdx: cand, extraID: id) { return cand }
        }
        return nil
    }

    private func moveOverflowWindows(monIdx: Int, wsIdx: Int, overflowIDs: [WinID]) {
        guard !overflowIDs.isEmpty else { return }
        var movedCount = 0
        var lastDst: Int? = nil
        var floatedCount = 0
        let isActiveWS = (monitors[monIdx].activeWS == wsIdx)
        let parkPt = computeParkPoint(monitors: monitors.map(\.info))
        let monArea = monitors[monIdx].info.workArea

        for id in overflowIDs {
            cancelWindowAnim(id)
            monitors[monIdx].workspaces[wsIdx].removeWindow(id)

            if let dstWS = findNextWorkspaceThatFits(monIdx: monIdx, startWS: wsIdx, id: id) {
                monitors[monIdx].workspaces[dstWS].tiled.append(id)
                monitors[monIdx].workspaces[dstWS].recordOpen(id)
                monitors[monIdx].workspaces[dstWS].ratios.removeAll()
                monitors[monIdx].workspaces[dstWS].lastFocused = id
                if isActiveWS {
                    let restore = platform.getVisualRect(id) ?? monArea.inset(config.outerGap)
                    savedRestoreRects[id] = restore
                    hiddenByWM.insert(id)
                    platform.clearBorderOverlay(id: id)
                    platform.parkWindow(id, at: parkPt, restoreRect: restore)
                }
                if focusedID == id { focusedID = nil }
                movedCount += 1
                lastDst = dstWS
            } else {
                savedTileSlots.removeValue(forKey: id)
                monitors[monIdx].workspaces[wsIdx].floating.append(id)
                monitors[monIdx].workspaces[wsIdx].recordOpen(id)
                floatedCount += 1
            }
        }

        if movedCount > 0, let dst = lastDst {
            pendingNotice = "Workspace \(wsIdx + 1) full — moved \(movedCount) window(s) to WS \(dst + 1)"
        } else if floatedCount > 0 {
            pendingNotice = "All 9 workspaces full — floated \(floatedCount) overflow window(s)"
        }

        if isActiveWS && floatedCount > 0 { refreshMonitorBorders(monIdx) }
        if isActiveWS && focusedID == nil { focusFallbackOnMonitor(monIdx) }
    }

    private func computeActiveRects(_ monIdx: Int) -> [(WinID, Rect)] {
        let mon = monitors[monIdx]
        let ws = mon.activeWorkspace
        let active = ws.activeTiled()
        guard !active.isEmpty else { return [] }
        if let mono = ws.monocle, active.contains(mono) {
            return [(mono, mon.info.workArea.inset(config.outerGap))]
        }
        let mins = active.map { minSizeOf($0) }
        let res = computeLayout(
            workArea: mon.info.workArea,
            requestedMode: mon.effectiveLayout(mon.activeWS),
            mins: mins,
            ratios: ws.ratios,
            outerGap: config.outerGap,
            innerGap: config.innerGap,
            accordionPadding: config.accordionPadding,
            isVerticalMonitor: mon.info.isVertical
        )
        return res.placements.map { (active[$0.index], $0.rect) }
    }

    private func retileMonitor(_ monIdx: Int, newlyOpened: WinID?, animate: Bool) {
        retileMonitorInner(monIdx, newlyOpened: newlyOpened, mode: animate ? .animate : .instantSync, depth: 0)
    }

    private func retileMonitorInner(_ monIdx: Int, newlyOpened: WinID?, mode: RetileMode, depth: Int) {
        guard monIdx < monitors.count else { return }
        let wsIdx = monitors[monIdx].activeWS
        pruneDeadWindows(monIdx: monIdx, wsIdx: wsIdx)
        if monitors[monIdx].effectiveLayout(wsIdx) == .floating { return }
        let active = monitors[monIdx].workspaces[wsIdx].activeTiled()
        guard !active.isEmpty else { return }

        for id in active where minSizes[id] == nil { _ = ensureMinSize(id) }

        let slots: [(WinID, Rect)]
        let mon = monitors[monIdx]
        let ws = mon.workspaces[wsIdx]
        if let mono = ws.monocle {
            slots = active.contains(mono) ? [(mono, mon.info.workArea.inset(config.outerGap))] : []
        } else {
            let mins = active.map { minSizeOf($0) }
            let res = computeLayout(
                workArea: mon.info.workArea,
                requestedMode: mon.effectiveLayout(wsIdx),
                mins: mins,
                ratios: ws.ratios,
                outerGap: config.outerGap,
                innerGap: config.innerGap,
                accordionPadding: config.accordionPadding,
                isVerticalMonitor: mon.info.isVertical
            )
            if !res.overflow.isEmpty {
                let overflowIDs = res.overflow.map { active[$0] }
                moveOverflowWindows(monIdx: monIdx, wsIdx: wsIdx, overflowIDs: overflowIDs)
                if depth < 2 {
                    retileMonitorInner(monIdx, newlyOpened: newlyOpened, mode: mode, depth: depth + 1)
                }
                return
            }
            slots = res.placements.map { (active[$0.index], $0.rect) }
        }
        guard !slots.isEmpty else { return }

        applyStackZOrder(monIdx)

        let now = monotonicSeconds()
        var immediate: [(WinID, Rect, Bool)] = []
        var immediateFinals: [(WinID, Rect)] = []
        var parallelSnap: [(WinID, Rect, Bool)] = []

        for (id, target) in slots {
            if draggingID == id { continue }
            if !platform.isWindowValid(id) || platform.isMinimized(id) { continue }

            switch mode {
            case .instantSync:
                cancelWindowAnim(id)
                immediate.append((id, target, true))
                immediateFinals.append((id, target))
            case .instantParallel:
                animator.cancel(id)
                parallelSnap.append((id, target, true))
            case .animate:
                if newlyOpened == id {
                    platform.cancelPlacement(id)
                    let startRect = animator.scheduleOpen(id: id, target: target, now: now)
                    immediate.append((id, startRect, false))
                } else {
                    let current = animator.isAnimating(id) ? target : (platform.getVisualRect(id) ?? target)
                    if let snap = animator.scheduleMove(id: id, currentVisual: current, target: target, now: now) {
                        platform.cancelPlacement(id)
                        immediate.append((id, snap, true))
                        immediateFinals.append((id, snap))
                    }
                }
            }
        }

        if !parallelSnap.isEmpty {
            platform.enqueueWindowRects(parallelSnap)
            for (id, rect, _) in parallelSnap { updateBorderForWindow(id, rectOverride: rect) }
        }

        if !immediate.isEmpty {
            platform.applyWindowRectsSync(immediate)
            for (id, rect, _) in immediate { updateBorderForWindow(id, rectOverride: rect) }
            if depth == 0 && !immediateFinals.isEmpty {
                let checked = immediateFinals.compactMap { (id, target) -> (WinID, Rect, Rect)? in
                    guard let actual = platform.getVisualRect(id) else { return nil }
                    return (id, target, actual)
                }
                verifyPlacedMinSizes(checked)
            }
        }
    }

    private func applyStackZOrder(_ monIdx: Int) {
        guard monIdx < monitors.count else { return }
        let mon = monitors[monIdx]
        guard mon.effectiveLayout(mon.activeWS) == .stacking else { return }
        let ws = mon.activeWorkspace
        if ws.monocle != nil { return }
        let active = ws.activeTiled()
        guard active.count >= 2 else { return }
        let focusedIdx = focusedID.flatMap { active.firstIndex(of: $0) }
            ?? ws.lastFocused.flatMap { active.firstIndex(of: $0) }
            ?? 0
        let order = stackZOrder(count: active.count, focusedIdx: focusedIdx).map { active[$0] }
        platform.applyZOrder(frontToBack: order)
    }

    private func verifyPlacedMinSizes(_ placed: [(WinID, Rect, Rect)]) {
        var affectedMons: [Int] = []
        for (id, target, actual) in placed {
            if draggingID == id || !platform.isWindowValid(id) || platform.isMinimized(id) { continue }
            let cur = minSizeOf(id)
            var updated = cur
            if actual.width > target.width + 8 { updated.w = max(updated.w, min(actual.width, 1400)) }
            if actual.height > target.height + 8 { updated.h = max(updated.h, min(actual.height, 1000)) }
            if updated != cur {
                minSizes[id] = updated
                if let loc = findWindow(id), !loc.isFloating,
                   monitors[loc.monIdx].activeWS == loc.wsIdx,
                   !affectedMons.contains(loc.monIdx) {
                    affectedMons.append(loc.monIdx)
                }
            }
        }
        for monIdx in affectedMons {
            retileMonitorInner(monIdx, newlyOpened: nil, mode: .instantParallel, depth: 1)
        }
    }

    private func applyFloatingRect(_ id: WinID, start: Rect, target: Rect) {
        if let snap = animator.scheduleMove(id: id, currentVisual: start, target: target, now: monotonicSeconds()) {
            platform.cancelPlacement(id)
            platform.applyWindowRectsSync([(id, snap, true)])
            updateBorderForWindow(id, rectOverride: snap)
        }
    }

    // MARK: Focus, Borders & Lookups

    public func borderColorForLoc(_ loc: WindowLoc, isFocused: Bool) -> BorderColor {
        let wsIsFloating = (monitors[loc.monIdx].effectiveLayout(loc.wsIdx) == .floating)
        if loc.isFloating && !wsIsFloating {
            let floatC = config.floatingBorder
            if isFocused {
                return floatC == .default ? config.activeBorder : floatC
            } else {
                switch floatC {
                case .rgb: return floatC.dimmed()
                case .none: return .none
                case .default: return config.inactiveBorder
                }
            }
        }
        return isFocused ? config.activeBorder : config.inactiveBorder
    }

    public func borderColorFor(_ id: WinID, isFocused: Bool) -> BorderColor {
        if let loc = findWindow(id) { return borderColorForLoc(loc, isFocused: isFocused) }
        return isFocused ? config.activeBorder : config.inactiveBorder
    }

    private func updateBorderForWindow(_ id: WinID, rectOverride: Rect?) {
        guard !paused, !hiddenByWM.contains(id), draggingID != id else {
            platform.clearBorderOverlay(id: id)
            return
        }
        guard let loc = findWindow(id),
              monitors[loc.monIdx].activeWS == loc.wsIdx,
              !monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.contains(id)
        else {
            platform.clearBorderOverlay(id: id)
            return
        }
        let color = borderColorForLoc(loc, isFocused: focusedID == id)
        if case .rgb = color {
            let rect = rectOverride ?? animator.currentRect(id) ?? platform.getVisualRect(id)
            platform.setBorderOverlay(id: id, rect: rect, color: color, width: config.borderWidth)
        } else {
            platform.clearBorderOverlay(id: id)
        }
    }

    private func setFocusState(_ id: WinID, loc: WindowLoc) {
        let prev = focusedID
        focusedID = id
        activeMon = loc.monIdx
        monitors[loc.monIdx].workspaces[loc.wsIdx].lastFocused = id

        if let old = prev, old != id {
            updateBorderForWindow(old, rectOverride: nil)
        }
        updateBorderForWindow(id, rectOverride: nil)

        if !loc.isFloating && monitors[loc.monIdx].activeWS == loc.wsIdx {
            applyStackZOrder(loc.monIdx)
            // Keep popped floating windows from other apps visually above tiled windows.
            if monitors[loc.monIdx].effectiveLayout(loc.wsIdx) != .floating {
                let ws = monitors[loc.monIdx].workspaces[loc.wsIdx]
                for fh in ws.floating where !ws.minimized.contains(fh) {
                    platform.raiseIfDifferentApp(fh, relativeTo: id)
                    updateBorderForWindow(fh, rectOverride: nil)
                }
            }
        }
    }

    private func refreshMonitorBorders(_ monIdx: Int) {
        guard monIdx < monitors.count else { return }
        let ws = monitors[monIdx].activeWorkspace
        for id in ws.tiled { updateBorderForWindow(id, rectOverride: nil) }
        for id in ws.floating { updateBorderForWindow(id, rectOverride: nil) }
    }

    private func refreshAllBorders() {
        for monIdx in 0..<monitors.count { refreshMonitorBorders(monIdx) }
    }

    private func isFocusCandidate(ws: Workspace, id: WinID) -> Bool {
        !ws.minimized.contains(id) && platform.isWindowValid(id) && !platform.isMinimized(id)
    }

    public func wasRecentlyFocused(_ id: WinID, now: Double) -> Bool {
        if focusedID == id { return true }
        if let p = pendingFocus, p.id == id && (now - p.at) <= closeFocusGuardWindow { return true }
        if let (prev, at) = prevFocused, prev == id && (now - at) <= recentFocusLossWindow { return true }
        return false
    }

    public func focusReplacementOnMonitor(_ monIdx: Int, preferred: WinID?, guardCloseRace: Bool) {
        guard monIdx < monitors.count else { return }
        let ws = monitors[monIdx].activeWorkspace
        let next = preferred.flatMap { isFocusCandidate(ws: ws, id: $0) ? $0 : nil }
            ?? ws.lastFocused.flatMap { isFocusCandidate(ws: ws, id: $0) ? $0 : nil }
            ?? ws.mostRecentlyOpened { isFocusCandidate(ws: ws, id: $0) }
            ?? ws.activeTiled().first
            ?? ws.floating.first(where: { isFocusCandidate(ws: ws, id: $0) })

        if let id = next {
            if guardCloseRace {
                pendingFocus = PendingFocus(id: id, at: monotonicSeconds(), retriesLeft: 2)
            }
            platform.focusWindow(id)
            if let loc = findWindow(id) { setFocusState(id, loc: loc) }
        } else if let prev = focusedID {
            if let loc = findWindow(prev),
               loc.monIdx != monIdx,
               monitors[loc.monIdx].activeWS == loc.wsIdx,
               !monitors[loc.monIdx].workspaces[loc.wsIdx].minimized.contains(prev) {
                return
            }
            focusedID = nil
            platform.clearBorderOverlay(id: prev)
        }
    }

    private func focusFallbackOnMonitor(_ monIdx: Int) {
        focusReplacementOnMonitor(monIdx, preferred: nil, guardCloseRace: false)
    }

    private func currentFocusedManaged() -> WinID? {
        if let id = focusedID, findWindow(id) != nil { return id }
        if let fg = platform.getForegroundWindow(), findWindow(fg) != nil { return fg }
        return nil
    }

    private func resolveActiveMonitor() -> Int {
        if let id = currentFocusedManaged(), let loc = findWindow(id) { return loc.monIdx }
        if let (x, y) = platform.getCursorPos() { return monitorIndexForPoint(x, y) }
        return min(activeMon, max(monitors.count - 1, 0))
    }

    public func findWindow(_ id: WinID) -> WindowLoc? {
        for (monIdx, mon) in monitors.enumerated() {
            for (wsIdx, ws) in mon.workspaces.enumerated() {
                if ws.tiled.contains(id) { return WindowLoc(monIdx: monIdx, wsIdx: wsIdx, isFloating: false) }
                if ws.floating.contains(id) { return WindowLoc(monIdx: monIdx, wsIdx: wsIdx, isFloating: true) }
            }
        }
        return nil
    }

    private func monitorIndexForWindow(_ id: WinID) -> Int {
        if let mid = platform.monitorIDForWindow(id),
           let idx = monitors.firstIndex(where: { $0.info.id == mid }) {
            return idx
        }
        return min(activeMon, max(monitors.count - 1, 0))
    }

    private func monitorIndexForPoint(_ x: Int32, _ y: Int32) -> Int {
        if let idx = monitors.firstIndex(where: { $0.info.monitorRect.containsPoint(x, y) }) {
            return idx
        }
        return min(activeMon, max(monitors.count - 1, 0))
    }

    private func collectAllVisibleWindowRects() -> [(WinID, Rect)] {
        var out: [(WinID, Rect)] = []
        for monIdx in 0..<monitors.count {
            let mon = monitors[monIdx]
            if mon.effectiveLayout(mon.activeWS) == .floating {
                for id in mon.activeWorkspace.activeTiled() {
                    if let r = platform.getVisualRect(id) { out.append((id, r)) }
                }
            } else {
                out.append(contentsOf: computeActiveRects(monIdx))
            }
            for fh in mon.activeWorkspace.floating where !mon.activeWorkspace.minimized.contains(fh) {
                if let r = platform.getVisualRect(fh) { out.append((fh, r)) }
            }
        }
        return out
    }

    private func pruneDeadWindows(monIdx: Int, wsIdx: Int) {
        let dead = monitors[monIdx].workspaces[wsIdx].allWindows().filter { !platform.isWindowValid($0) }
        guard !dead.isEmpty else { return }
        for id in dead {
            cancelWindowAnim(id)
            floatingRects.removeValue(forKey: id)
            savedTileSlots.removeValue(forKey: id)
            savedRestoreRects.removeValue(forKey: id)
            minSizes.removeValue(forKey: id)
            hiddenByWM.remove(id)
            platform.clearBorderOverlay(id: id)
        }
        let hadTiledCount = monitors[monIdx].workspaces[wsIdx].tiled.count
        monitors[monIdx].workspaces[wsIdx].tiled.removeAll { !platform.isWindowValid($0) }
        if monitors[monIdx].workspaces[wsIdx].tiled.count != hadTiledCount {
            monitors[monIdx].workspaces[wsIdx].ratios.removeAll()
        }
        monitors[monIdx].workspaces[wsIdx].floating.removeAll { !platform.isWindowValid($0) }
        monitors[monIdx].workspaces[wsIdx].minimized = monitors[monIdx].workspaces[wsIdx].minimized.filter { platform.isWindowValid($0) }
        monitors[monIdx].workspaces[wsIdx].openOrder.removeAll { !platform.isWindowValid($0) }
        if let lf = monitors[monIdx].workspaces[wsIdx].lastFocused, !platform.isWindowValid(lf) {
            monitors[monIdx].workspaces[wsIdx].lastFocused = nil
        }
        if let m = monitors[monIdx].workspaces[wsIdx].monocle, !platform.isWindowValid(m) {
            monitors[monIdx].workspaces[wsIdx].monocle = nil
        }
    }
}

// MARK: - Pure Floating Geometry Helpers

public func computeFloatingTargetRect(workArea: Rect, minSize: MinSize, outerGap: Int32, saved: Rect?) -> Rect {
    let pad = max(outerGap, 0)
    let inset = workArea.inset(pad)
    let bounds = (inset.width >= minSize.w && inset.height >= minSize.h) ? inset : workArea
    let maxW = max(bounds.width, 1)
    let maxH = max(bounds.height, 1)
    let minW = max(min(minSize.w, maxW), 1)
    let minH = max(min(minSize.h, maxH), 1)

    if let prev = saved {
        let w = min(max(prev.width, minW), maxW)
        let h = min(max(prev.height, minH), maxH)
        let (pcx, pcy) = prev.center
        let left: Int32
        let top: Int32
        if workArea.containsPoint(pcx, pcy) {
            left = min(max(prev.left, bounds.left), bounds.right - w)
            top = min(max(prev.top, bounds.top), bounds.bottom - h)
        } else {
            let (cx, cy) = bounds.center
            left = min(max(cx - w / 2, bounds.left), bounds.right - w)
            top = min(max(cy - h / 2, bounds.top), bounds.bottom - h)
        }
        return Rect(left: left, top: top, right: left + w, bottom: top + h)
    }

    let w = min(max(Int32((Float(workArea.width) * 0.65).rounded()), minW), maxW)
    let h = min(max(Int32((Float(workArea.height) * 0.65).rounded()), minH), maxH)
    let (cx, cy) = bounds.center
    let left = min(max(cx - w / 2, bounds.left), bounds.right - w)
    let top = min(max(cy - h / 2, bounds.top), bounds.bottom - h)
    return Rect(left: left, top: top, right: left + w, bottom: top + h)
}

public func stepFloatingMove(cur: Rect, workArea: Rect, dir: Direction, stepFrac: Float) -> (Rect, Bool) {
    let frac = min(max(stepFrac, 0.01), 0.25)
    let stepX = Int32(max((Float(workArea.width) * frac).rounded(), 24))
    let stepY = Int32(max((Float(workArea.height) * frac).rounded(), 24))
    let w = max(min(cur.width, workArea.width), 1)
    let h = max(min(cur.height, workArea.height), 1)

    let atEdge: Bool
    let dx: Int32
    let dy: Int32
    switch dir {
    case .left: atEdge = cur.left <= workArea.left + 2; dx = -stepX; dy = 0
    case .right: atEdge = cur.right >= workArea.right - 2; dx = stepX; dy = 0
    case .up: atEdge = cur.top <= workArea.top + 2; dx = 0; dy = -stepY
    case .down: atEdge = cur.bottom >= workArea.bottom - 2; dx = 0; dy = stepY
    }

    let left = min(max(cur.left + dx, workArea.left), workArea.right - w)
    let top = min(max(cur.top + dy, workArea.top), workArea.bottom - h)
    return (Rect(left: left, top: top, right: left + w, bottom: top + h), atEdge)
}

public func stepFloatingResize(cur: Rect, workArea: Rect, minSize: MinSize, dir: Direction, stepFrac: Float) -> Rect {
    let frac = min(max(stepFrac, 0.01), 0.25)
    let stepX = Int32(max((Float(workArea.width) * frac).rounded(), 24))
    let stepY = Int32(max((Float(workArea.height) * frac).rounded(), 24))
    let maxW = max(workArea.width, 1)
    let maxH = max(workArea.height, 1)
    let minW = max(min(minSize.w, maxW), 1)
    let minH = max(min(minSize.h, maxH), 1)

    let dw: Int32
    let dh: Int32
    switch dir {
    case .right: dw = stepX; dh = 0
    case .left: dw = -stepX; dh = 0
    case .down: dw = 0; dh = stepY
    case .up: dw = 0; dh = -stepY
    }

    let newW = min(max(cur.width + dw, minW), maxW)
    let newH = min(max(cur.height + dh, minH), maxH)
    let (cx, cy) = cur.center
    let left = min(max(cx - newW / 2, workArea.left), workArea.right - newW)
    let top = min(max(cy - newH / 2, workArea.top), workArea.bottom - newH)
    return Rect(left: left, top: top, right: left + newW, bottom: top + newH)
}
