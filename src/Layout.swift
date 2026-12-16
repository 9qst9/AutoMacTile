import Foundation

public typealias WinID = UInt32

public struct Rect: Equatable, Hashable {
    public var left: Int32
    public var top: Int32
    public var right: Int32
    public var bottom: Int32

    public init(left: Int32 = 0, top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var width: Int32 { right - left }
    public var height: Int32 { bottom - top }
    public var isVertical: Bool { height > width }
    public var center: (Int32, Int32) { (left + width / 2, top + height / 2) }

    public func containsPoint(_ x: Int32, _ y: Int32) -> Bool {
        x >= left && x < right && y >= top && y < bottom
    }

    public func inset(_ gap: Int32) -> Rect {
        let g = max(gap, 0)
        let maxX = max(width - 1, 0) / 2
        let maxY = max(height - 1, 0) / 2
        let gx = min(g, maxX)
        let gy = min(g, maxY)
        return Rect(left: left + gx, top: top + gy, right: right - gx, bottom: bottom - gy)
    }
}

public enum LayoutMode: String, Equatable, CaseIterable {
    case fibonacci
    case horizontal
    case vertical
    case stacking
    case floating

    /// Vertical monitors allow vertical, stacking (vertical accordion), and floating,
    /// blocking horizontal and fibonacci.
    public func resolved(isVerticalMonitor: Bool) -> LayoutMode {
        guard isVerticalMonitor else { return self }
        switch self {
        case .stacking: return .stacking
        case .floating: return .floating
        default: return .vertical
        }
    }

    public func cycled(isVerticalMonitor: Bool) -> LayoutMode {
        if isVerticalMonitor {
            switch self {
            case .vertical: return .stacking
            case .stacking: return .floating
            default: return .vertical
            }
        }
        switch self {
        case .fibonacci: return .horizontal
        case .horizontal: return .vertical
        case .vertical: return .stacking
        case .stacking: return .floating
        case .floating: return .fibonacci
        }
    }

    public var shortName: String {
        switch self {
        case .fibonacci: return "Fib"
        case .horizontal: return "Hor"
        case .vertical: return "Ver"
        case .stacking: return "Stk"
        case .floating: return "Flt"
        }
    }
}

public struct MinSize: Equatable {
    public var w: Int32
    public var h: Int32

    public static let `default` = MinSize(w: 120, h: 80)

    public init(w: Int32, h: Int32) {
        self.w = max(w, 1)
        self.h = max(h, 1)
    }
}

public struct LayoutResult: Equatable {
    public var placements: [LayoutPlacement]
    public var overflow: [Int]

    public struct LayoutPlacement: Equatable {
        public var index: Int
        public var rect: Rect
    }
}

public enum Direction: Equatable {
    case left, down, up, right
}

public func computeLayout(
    workArea: Rect,
    requestedMode: LayoutMode,
    mins: [MinSize],
    ratios: [Float],
    outerGap: Int32,
    innerGap: Int32,
    accordionPadding: Int32,
    isVerticalMonitor: Bool
) -> LayoutResult {
    if mins.isEmpty {
        return LayoutResult(placements: [], overflow: [])
    }

    let mode = requestedMode.resolved(isVerticalMonitor: isVerticalMonitor)
    if mode == .floating {
        return LayoutResult(placements: [], overflow: [])
    }

    let area = workArea.inset(outerGap)
    if mins.count == 1 {
        return LayoutResult(placements: [.init(index: 0, rect: area)], overflow: [])
    }

    let gap = max(innerGap, 0)
    switch mode {
    case .horizontal:
        return computeLinear(area: area, mins: mins, ratios: ratios, gap: gap, horizontal: true)
    case .vertical:
        return computeLinear(area: area, mins: mins, ratios: ratios, gap: gap, horizontal: false)
    case .fibonacci:
        return computeFibonacci(area: area, mins: mins, ratios: ratios, gap: gap)
    case .stacking:
        return computeStacking(area: area, mins: mins, accordionPadding: accordionPadding, vertical: isVerticalMonitor)
    case .floating:
        return LayoutResult(placements: [], overflow: [])
    }
}

private func computeStacking(
    area: Rect,
    mins: [MinSize],
    accordionPadding: Int32,
    vertical: Bool
) -> LayoutResult {
    let n = mins.count
    let peek = min(max(accordionPadding, 8), 120)
    let span = vertical ? area.height : area.width
    let maxMin = min(mins.map { vertical ? $0.h : $0.w }.max() ?? 1, span)
    let maxTotalPeek = max(span - maxMin, 0)
    let effPeek = min(peek, maxTotalPeek / Int32(n - 1))
    let winSpan = max(span - effPeek * Int32(n - 1), 1)

    var placements: [LayoutResult.LayoutPlacement] = []
    placements.reserveCapacity(n)
    for i in 0..<n {
        let offset = Int32(i) * effPeek
        let rect: Rect
        if vertical {
            let top = area.top + offset
            rect = Rect(left: area.left, top: top, right: area.right, bottom: min(top + winSpan, area.bottom))
        } else {
            let left = area.left + offset
            rect = Rect(left: left, top: area.top, right: min(left + winSpan, area.right), bottom: area.bottom)
        }
        placements.append(.init(index: i, rect: rect))
    }
    return LayoutResult(placements: placements, overflow: [])
}

/// Front-to-back window indices for AeroSpace accordion Z-ordering so the focused window sits
/// completely in front while every inactive peeking strip stays visible and clickable.
public func stackZOrder(count: Int, focusedIdx: Int) -> [Int] {
    guard count > 0 else { return [] }
    let focus = min(max(focusedIdx, 0), count - 1)
    var order: [Int] = []
    order.reserveCapacity(count)
    order.append(focus)
    var dist = 1
    while order.count < count {
        if focus >= dist { order.append(focus - dist) }
        if focus + dist < count { order.append(focus + dist) }
        dist += 1
    }
    return order
}

private func computeLinear(
    area: Rect,
    mins: [MinSize],
    ratios: [Float],
    gap: Int32,
    horizontal: Bool
) -> LayoutResult {
    let totalSpan = horizontal ? area.width : area.height
    @inline(__always) func primaryMin(_ m: MinSize) -> Int32 { horizontal ? m.w : m.h }

    var fit = [0]
    var overflow: [Int] = []
    var minSum = primaryMin(mins[0])

    for i in 1..<mins.count {
        let nextGaps = Int64(gap) * Int64(fit.count)
        let needed = Int64(minSum) + Int64(primaryMin(mins[i])) + nextGaps
        if needed <= Int64(totalSpan) {
            fit.append(i)
            minSum += primaryMin(mins[i])
        } else {
            overflow.append(i)
        }
    }

    let k = fit.count
    if k == 1 {
        return LayoutResult(placements: [.init(index: fit[0], rect: area)], overflow: overflow)
    }

    let totalGaps = Int32(min(Int64(gap) * Int64(k - 1), Int64(Int32.max)))
    let usable = max(totalSpan - totalGaps, Int32(k))
    let weights: [Float] = (0..<k).map { j in
        let r = j < ratios.count ? ratios[j] : 1.0
        return min(max(r, 0.15), 10.0)
    }
    let pmins = fit.map { primaryMin(mins[$0]) }

    // Water-filling proportional distribution: locks only windows whose share drops below min size.
    var locked: [Int32?] = Array(repeating: nil, count: k)
    var remainingPx = usable
    while true {
        var openWeightSum: Float = 0
        for j in 0..<k where locked[j] == nil { openWeightSum += weights[j] }
        if openWeightSum <= 0 { break }
        var newlyLocked = false
        for j in 0..<k where locked[j] == nil {
            let ideal = Int32(floor(Float(remainingPx) * (weights[j] / openWeightSum)))
            if ideal < pmins[j] {
                locked[j] = pmins[j]
                remainingPx -= pmins[j]
                newlyLocked = true
            }
        }
        if !newlyLocked { break }
    }

    let openIndices = (0..<k).filter { locked[$0] == nil }
    let openWeightSum = openIndices.reduce(Float(0)) { $0 + weights[$1] }

    var spans = Array(repeating: Int32(0), count: k)
    var assignedOpen: Int32 = 0
    for j in 0..<k {
        if let fixed = locked[j] {
            spans[j] = fixed
        } else if openWeightSum > 0 {
            let s = max(Int32(floor(Float(remainingPx) * (weights[j] / openWeightSum))), pmins[j])
            spans[j] = s
            assignedOpen += s
        }
    }

    var remPx = remainingPx - assignedOpen
    var oi = 0
    while remPx > 0 && !openIndices.isEmpty {
        spans[openIndices[oi % openIndices.count]] += 1
        remPx -= 1
        oi += 1
    }
    if remPx > 0 { spans[k - 1] += remPx }

    var placements: [LayoutResult.LayoutPlacement] = []
    placements.reserveCapacity(k)
    var cursor = horizontal ? area.left : area.top
    let endCoord = horizontal ? area.right : area.bottom

    for (j, winIdx) in fit.enumerated() {
        let nextEnd = (j + 1 == k) ? endCoord : (cursor + spans[j])
        let rect = horizontal
            ? Rect(left: cursor, top: area.top, right: nextEnd, bottom: area.bottom)
            : Rect(left: area.left, top: cursor, right: area.right, bottom: nextEnd)
        placements.append(.init(index: winIdx, rect: rect))
        cursor = nextEnd + gap
    }

    return LayoutResult(placements: placements, overflow: overflow)
}

private func trySplitTile(
    _ tile: Rect,
    minA: MinSize,
    minB: MinSize,
    ratio: Float,
    gap: Int32
) -> (Rect, Rect)? {
    let preferLR = tile.width >= tile.height
    for splitLR in [preferLR, !preferLR] {
        if splitLR {
            let avail = tile.width - gap
            if avail < minA.w + minB.w || tile.height < max(minA.h, minB.h) { continue }
            let ideal = Int32((Float(avail) * ratio).rounded())
            let firstW = min(max(ideal, minA.w), avail - minB.w)
            let splitX = tile.left + firstW
            return (
                Rect(left: tile.left, top: tile.top, right: splitX, bottom: tile.bottom),
                Rect(left: splitX + gap, top: tile.top, right: tile.right, bottom: tile.bottom)
            )
        } else {
            let avail = tile.height - gap
            if avail < minA.h + minB.h || tile.width < max(minA.w, minB.w) { continue }
            let ideal = Int32((Float(avail) * ratio).rounded())
            let firstH = min(max(ideal, minA.h), avail - minB.h)
            let splitY = tile.top + firstH
            return (
                Rect(left: tile.left, top: tile.top, right: tile.right, bottom: splitY),
                Rect(left: tile.left, top: splitY + gap, right: tile.right, bottom: tile.bottom)
            )
        }
    }
    return nil
}

private func computeFibonacci(area: Rect, mins: [MinSize], ratios: [Float], gap: Int32) -> LayoutResult {
    var placements: [LayoutResult.LayoutPlacement] = [.init(index: 0, rect: area)]
    placements.reserveCapacity(mins.count)
    var overflow: [Int] = []

    for i in 1..<mins.count {
        let rawRatio: Float = (i - 1) < ratios.count ? ratios[i - 1] : 0.5
        let ratio = min(max(rawRatio, 0.15), 0.85)
        let tail = placements.count - 1
        let tailEntry = placements[tail]

        // 1. Classic Fibonacci: split latest tail tile.
        if let (rOld, rNew) = trySplitTile(tailEntry.rect, minA: mins[tailEntry.index], minB: mins[i], ratio: ratio, gap: gap) {
            placements[tail].rect = rOld
            placements.append(.init(index: i, rect: rNew))
            continue
        }

        // 2. Smart rebalance: split largest existing tile that fits both windows.
        var order = Array(0..<tail)
        order.sort { a, b in
            let ra = placements[a].rect
            let rb = placements[b].rect
            let areaA = Int64(ra.width) * Int64(ra.height)
            let areaB = Int64(rb.width) * Int64(rb.height)
            return areaA != areaB ? areaA > areaB : a < b
        }

        var placed = false
        for cand in order {
            let entry = placements[cand]
            if let (rOld, rNew) = trySplitTile(entry.rect, minA: mins[entry.index], minB: mins[i], ratio: ratio, gap: gap) {
                placements[cand].rect = rOld
                placements.append(.init(index: i, rect: rNew))
                placed = true
                break
            }
        }
        if placed { continue }

        // 3. Balanced grid fallback before declaring workspace physically full.
        var group = placements.map(\.index)
        group.append(i)
        if let grid = tryBalancedGrid(area: area, indices: group, mins: mins, gap: gap) {
            placements = grid
            continue
        }

        overflow.append(i)
    }

    return LayoutResult(placements: placements, overflow: overflow)
}

private func tryBalancedGrid(
    area: Rect,
    indices: [Int],
    mins: [MinSize],
    gap: Int32
) -> [LayoutResult.LayoutPlacement]? {
    let n = indices.count
    guard n >= 2 else { return nil }

    let aspect = Float(n) * Float(area.height) / Float(max(area.width, 1))
    let targetRows = min(max(Int(sqrt(aspect).rounded()), 1), n)
    let rowCounts = (1...n).sorted { abs($0 - targetRows) < abs($1 - targetRows) }

    for rows in rowCounts {
        let baseCols = n / rows
        let extra = n % rows
        var rowSlices: [(Int, Int)] = []
        var rowMinH: [MinSize] = []
        var start = 0
        var rowsOk = true

        for r in 0..<rows {
            let cols = baseCols + (r < extra ? 1 : 0)
            let slice = indices[start..<(start + cols)]
            let widthNeeded = slice.reduce(Int64(0)) { $0 + Int64(mins[$1].w) } + Int64(gap) * Int64(max(cols - 1, 0))
            if widthNeeded > Int64(area.width) {
                rowsOk = false
                break
            }
            let maxH = slice.map { mins[$0].h }.max() ?? 1
            rowSlices.append((start, cols))
            rowMinH.append(MinSize(w: 1, h: maxH))
            start += cols
        }
        if !rowsOk { continue }

        let rowLayout = computeLinear(area: area, mins: rowMinH, ratios: [], gap: gap, horizontal: false)
        if !rowLayout.overflow.isEmpty { continue }

        var placements: [LayoutResult.LayoutPlacement] = []
        placements.reserveCapacity(n)
        var allOk = true
        for rowPlace in rowLayout.placements {
            let (sliceStart, cols) = rowSlices[rowPlace.index]
            let colIndices = Array(indices[sliceStart..<(sliceStart + cols)])
            let colMins = colIndices.map { mins[$0] }
            let colLayout = computeLinear(area: rowPlace.rect, mins: colMins, ratios: [], gap: gap, horizontal: true)
            if !colLayout.overflow.isEmpty {
                allOk = false
                break
            }
            for colPlace in colLayout.placements {
                placements.append(.init(index: colIndices[colPlace.index], rect: colPlace.rect))
            }
        }
        if allOk && placements.count == n {
            return placements
        }
    }
    return nil
}

public func adjustRatio(
    workArea: Rect,
    requestedMode: LayoutMode,
    isVerticalMonitor: Bool,
    mins: [MinSize],
    focusedIdx: Int,
    ratios: inout [Float],
    outerGap: Int32,
    innerGap: Int32,
    dir: Direction,
    step: Float
) -> Bool {
    let count = mins.count
    guard count >= 2, focusedIdx >= 0, focusedIdx < count else { return false }
    let clampedStep = min(max(step, 0.01), 0.25)
    let mode = requestedMode.resolved(isVerticalMonitor: isVerticalMonitor)

    let before = computeLayout(
        workArea: workArea, requestedMode: requestedMode, mins: mins, ratios: ratios,
        outerGap: outerGap, innerGap: innerGap, accordionPadding: 30, isVerticalMonitor: isVerticalMonitor
    )
    let savedRatios = ratios

    let updated: Bool
    switch mode {
    case .stacking, .floating:
        return false
    case .horizontal:
        let delta: Float
        switch dir {
        case .right: delta = clampedStep
        case .left: delta = -clampedStep
        case .up, .down: return false
        }
        updated = adjustLinearPair(&ratios, count: count, focusedIdx: focusedIdx, delta: delta)
    case .vertical:
        let delta: Float
        switch dir {
        case .down: delta = clampedStep
        case .up: delta = -clampedStep
        case .left, .right: return false
        }
        updated = adjustLinearPair(&ratios, count: count, focusedIdx: focusedIdx, delta: delta)
    case .fibonacci:
        if ratios.count < count - 1 {
            ratios.append(contentsOf: repeatElement(Float(0.5), count: (count - 1) - ratios.count))
        }
        let wantLR = (dir == .left || dir == .right)
        let delta: Float = (dir == .right || dir == .down) ? clampedStep : -clampedStep
        let axes = fibonacciSplitAxes(area: workArea.inset(outerGap), mins: mins, ratios: ratios, gap: max(innerGap, 0))
        let start = min(focusedIdx, count - 2)
        if let splitIdx = (0...start).reversed().first(where: { $0 < axes.count && axes[$0] == wantLR }) {
            let old = ratios[splitIdx]
            let next = min(max(old + delta, 0.15), 0.85)
            ratios[splitIdx] = next
            updated = abs(next - old) > Float.ulpOfOne
        } else {
            updated = false
        }
    }

    guard updated else { return false }

    let after = computeLayout(
        workArea: workArea, requestedMode: requestedMode, mins: mins, ratios: ratios,
        outerGap: outerGap, innerGap: innerGap, accordionPadding: 30, isVerticalMonitor: isVerticalMonitor
    )
    if after.placements == before.placements {
        ratios = savedRatios
        return false
    }
    return true
}

private func adjustLinearPair(_ ratios: inout [Float], count: Int, focusedIdx: Int, delta: Float) -> Bool {
    if ratios.count < count {
        ratios.append(contentsOf: repeatElement(Float(1.0), count: count - ratios.count))
    }
    let leftIdx = (focusedIdx + 1 < count) ? focusedIdx : (focusedIdx - 1)
    let rightIdx = leftIdx + 1

    let pairSum = ratios[leftIdx] + ratios[rightIdx]
    let shift = delta * pairSum
    let minW = max(pairSum * 0.15, 0.15)
    let newLeft = min(max(ratios[leftIdx] + shift, minW), pairSum - minW)
    let newRight = pairSum - newLeft
    if abs(newLeft - ratios[leftIdx]) <= Float.ulpOfOne { return false }
    ratios[leftIdx] = newLeft
    ratios[rightIdx] = newRight
    return true
}

private func fibonacciSplitAxes(area: Rect, mins: [MinSize], ratios: [Float], gap: Int32) -> [Bool?] {
    var axes: [Bool?] = []
    axes.reserveCapacity(max(mins.count - 1, 0))
    var placements: [(Int, Rect)] = [(0, area)]

    for i in 1..<mins.count {
        let rawRatio: Float = (i - 1) < ratios.count ? ratios[i - 1] : 0.5
        let ratio = min(max(rawRatio, 0.15), 0.85)
        let tail = placements.count - 1
        let (tailIdx, tailRect) = placements[tail]

        if let (rOld, rNew) = trySplitTile(tailRect, minA: mins[tailIdx], minB: mins[i], ratio: ratio, gap: gap) {
            axes.append(rOld.bottom == rNew.bottom)
            placements[tail].1 = rOld
            placements.append((i, rNew))
            continue
        }

        var order = Array(0..<tail)
        order.sort { a, b in
            let ra = placements[a].1
            let rb = placements[b].1
            let areaA = Int64(ra.width) * Int64(ra.height)
            let areaB = Int64(rb.width) * Int64(rb.height)
            return areaA != areaB ? areaA > areaB : a < b
        }

        var axis: Bool? = nil
        for cand in order {
            let (candIdx, candRect) = placements[cand]
            if let (rOld, rNew) = trySplitTile(candRect, minA: mins[candIdx], minB: mins[i], ratio: ratio, gap: gap) {
                axis = (rOld.bottom == rNew.bottom)
                placements[cand].1 = rOld
                placements.append((i, rNew))
                break
            }
        }
        axes.append(axis)
    }
    return axes
}

public func findNeighbor<T>(origin: Rect, candidates: [(T, Rect)], dir: Direction) -> T? {
    let (ox, oy) = origin.center
    var bestKey: (UInt8, Int64, Int64, Int64)? = nil
    var bestID: T? = nil

    for (id, rect) in candidates {
        let (cx, cy) = rect.center
        let ahead: Bool
        let edgeGap: Int32
        let primary: Int32
        let perpGap: Int32
        let perpCenter: Int32

        switch dir {
        case .left:
            if cx >= ox { continue }
            ahead = rect.right <= origin.left + 4
            edgeGap = max(origin.left - rect.right, 0)
            primary = ox - cx
            perpGap = axisDistance(origin.top, origin.bottom, rect.top, rect.bottom)
            perpCenter = abs(oy - cy)
        case .right:
            if cx <= ox { continue }
            ahead = rect.left >= origin.right - 4
            edgeGap = max(rect.left - origin.right, 0)
            primary = cx - ox
            perpGap = axisDistance(origin.top, origin.bottom, rect.top, rect.bottom)
            perpCenter = abs(oy - cy)
        case .up:
            if cy >= oy { continue }
            ahead = rect.bottom <= origin.top + 4
            edgeGap = max(origin.top - rect.bottom, 0)
            primary = oy - cy
            perpGap = axisDistance(origin.left, origin.right, rect.left, rect.right)
            perpCenter = abs(ox - cx)
        case .down:
            if cy <= oy { continue }
            ahead = rect.top >= origin.bottom - 4
            edgeGap = max(rect.top - origin.bottom, 0)
            primary = cy - oy
            perpGap = axisDistance(origin.left, origin.right, rect.left, rect.right)
            perpCenter = abs(ox - cx)
        }

        let overlapsPerp = (perpGap == 0)
        let tier: UInt8
        switch (ahead, overlapsPerp) {
        case (true, true): tier = 0
        case (true, false): tier = 1
        case (false, true): tier = 2
        case (false, false): continue
        }

        let key = (tier, Int64(edgeGap), Int64(perpGap), Int64(primary) + Int64(perpCenter))
        if let bk = bestKey {
            if key < bk {
                bestKey = key
                bestID = id
            }
        } else {
            bestKey = key
            bestID = id
        }
    }
    return bestID
}

private func axisDistance(_ a1: Int32, _ a2: Int32, _ b1: Int32, _ b2: Int32) -> Int32 {
    if a2 <= b1 { return b1 - a2 }
    if b2 <= a1 { return a1 - b2 }
    return 0
}
