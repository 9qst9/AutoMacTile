import Foundation

public struct CubicBezier {
    public let x1: Float
    public let y1: Float
    public let x2: Float
    public let y2: Float

    public init(_ p: (Float, Float, Float, Float)) {
        self.x1 = min(max(p.0, 0), 1)
        self.y1 = min(max(p.1, -0.5), 1.5)
        self.x2 = min(max(p.2, 0), 1)
        self.y2 = min(max(p.3, -0.5), 1.5)
    }

    public var hasOvershoot: Bool {
        y1 < 0 || y1 > 1 || y2 < 0 || y2 > 1
    }

    public func sample(_ t: Float) -> Float {
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }

        var u = t
        for _ in 0..<6 {
            let err = sampleAxis(u, x1, x2) - t
            if abs(err) < 1e-5 { return sampleAxis(u, y1, y2) }
            let slope = sampleSlope(u, x1, x2)
            if abs(slope) < 1e-5 { break }
            u = min(max(u - err / slope, 0), 1)
        }

        var lo: Float = 0
        var hi: Float = 1
        u = t
        for _ in 0..<12 {
            let x = sampleAxis(u, x1, x2)
            if abs(x - t) < 1e-5 { break }
            if x < t { lo = u } else { hi = u }
            u = 0.5 * (lo + hi)
        }
        return sampleAxis(u, y1, y2)
    }

    @inline(__always)
    private func sampleAxis(_ u: Float, _ p1: Float, _ p2: Float) -> Float {
        let inv = 1 - u
        return 3 * inv * inv * u * p1 + 3 * inv * u * u * p2 + u * u * u
    }

    @inline(__always)
    private func sampleSlope(_ u: Float, _ p1: Float, _ p2: Float) -> Float {
        let inv = 1 - u
        return 3 * inv * inv * p1 + 6 * inv * u * (p2 - p1) + 3 * u * u * (1 - p2)
    }
}

public func lerpRect(from: Rect, to: Rect, factor: Float) -> Rect {
    @inline(__always) func lerp(_ a: Int32, _ b: Int32) -> Int32 {
        Int32((Float(a) + Float(b - a) * factor).rounded())
    }
    let left = lerp(from.left, to.left)
    let top = lerp(from.top, to.top)
    let right = max(lerp(from.right, to.right), left + 1)
    let bottom = max(lerp(from.bottom, to.bottom), top + 1)
    return Rect(left: left, top: top, right: right, bottom: bottom)
}

public func openStartRect(target: Rect, scale: Float) -> Rect {
    let s = min(max(scale, 0.5), 1.0)
    if abs(s - 1.0) < 1e-3 { return target }

    let tw = max(target.width, 1)
    let th = max(target.height, 1)
    let minW = min(tw, 320)
    let minH = min(th, 220)

    let sw = min(max(Int32((Float(tw) * s).rounded()), minW), tw)
    let sh = min(max(Int32((Float(th) * s).rounded()), minH), th)

    let (cx, cy) = target.center
    let yOffset = min(th / 24, 24)
    let left = cx - sw / 2
    let top = min(cy - sh / 2 + yOffset, target.bottom - sh)
    return Rect(left: left, top: top, right: left + sw, bottom: top + sh)
}

@inline(__always)
private func rectWithinPx(_ a: Rect, _ b: Rect, tol: Int32) -> Bool {
    abs(a.left - b.left) <= tol
        && abs(a.top - b.top) <= tol
        && abs(a.right - b.right) <= tol
        && abs(a.bottom - b.bottom) <= tol
}

public final class Animator {
    private struct WindowAnim {
        var from: Rect
        var to: Rect
        var current: Rect
        var lastEmitted: Rect
        var startedAt: Double
        var duration: Double
    }

    private var cfg: AnimationConfig
    private var bezier: CubicBezier
    private var anims: [WinID: WindowAnim] = [:]

    public init(config: AnimationConfig) {
        self.cfg = config
        self.bezier = CubicBezier(config.bezier)
    }

    public func updateConfig(_ cfg: AnimationConfig) {
        self.cfg = cfg
        self.bezier = CubicBezier(cfg.bezier)
        if !cfg.enabled { anims.removeAll() }
    }

    public var isActive: Bool { !anims.isEmpty }
    public var targetFPS: UInt32 { min(max(cfg.fps, 30), 240) }
    public var activeIDs: [WinID] { Array(anims.keys) }
    public var earliestStart: Double? { anims.values.map(\.startedAt).min() }

    public func isAnimating(_ id: WinID) -> Bool { anims[id] != nil }
    public func targetRect(_ id: WinID) -> Rect? { anims[id]?.to }
    public func currentRect(_ id: WinID) -> Rect? { anims[id]?.current }
    public func cancel(_ id: WinID) { anims.removeValue(forKey: id) }
    public func cancelAll() { anims.removeAll() }

    /// Schedules a move/resize transition. Returns `target` for immediate snap, or `nil` if queued.
    public func scheduleMove(id: WinID, currentVisual: Rect, target: Rect, now: Double) -> Rect? {
        guard cfg.enabled && cfg.moveDurationMs > 0 else {
            anims.removeValue(forKey: id)
            return target
        }

        let start: Rect
        if let existing = anims[id] {
            if existing.to == target { return nil }
            start = existing.current
        } else {
            start = currentVisual
        }

        if start == target {
            anims.removeValue(forKey: id)
            return target
        }

        anims[id] = WindowAnim(
            from: start, to: target, current: start, lastEmitted: start,
            startedAt: now, duration: Double(cfg.moveDurationMs) / 1000.0
        )
        return nil
    }

    /// Schedules an opening pop-in animation and returns the initial start rect to place at immediately.
    public func scheduleOpen(id: WinID, target: Rect, now: Double) -> Rect {
        guard cfg.enabled && cfg.openDurationMs > 0 else {
            anims.removeValue(forKey: id)
            return target
        }
        let start = openStartRect(target: target, scale: cfg.openScale)
        if start == target {
            anims.removeValue(forKey: id)
            return target
        }
        anims[id] = WindowAnim(
            from: start, to: target, current: start, lastEmitted: start,
            startedAt: now, duration: Double(cfg.openDurationMs) / 1000.0
        )
        return start
    }

    public func step(now: Double) -> [(WinID, Rect, Bool)] {
        guard !anims.isEmpty else { return [] }
        var updates: [(WinID, Rect, Bool)] = []
        updates.reserveCapacity(anims.count)
        var finished: [WinID] = []
        let monotonic = !bezier.hasOvershoot

        for id in Array(anims.keys) {
            guard var anim = anims[id] else { continue }
            let elapsed = max(now - anim.startedAt, 0)
            let t: Float = anim.duration <= 0 ? 1.0 : Float(min(max(elapsed / anim.duration, 0), 1))

            var isDone = t >= 1.0
            var next: Rect
            if isDone {
                next = anim.to
            } else {
                next = lerpRect(from: anim.from, to: anim.to, factor: bezier.sample(t))
            }

            if !isDone && monotonic && t >= 0.5 && rectWithinPx(next, anim.to, tol: 1) {
                next = anim.to
                isDone = true
            }

            anim.current = next
            if isDone {
                finished.append(id)
                anim.lastEmitted = next
                updates.append((id, next, true))
            } else if next != anim.lastEmitted {
                anim.lastEmitted = next
                updates.append((id, next, false))
            }
            anims[id] = anim
        }

        for id in finished { anims.removeValue(forKey: id) }
        return updates
    }
}

public func monotonicSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
}
