import Carbon.HIToolbox
import Foundation

public let defaultConfigTOML = """
# AutoMacTile configuration
# Reload in place anytime with Alt+Shift+R (Option+Shift+R) or Menu Bar -> Reload WM & Config.

default_layout = "fibonacci"  # fibonacci | horizontal | vertical | stacking | floating
inner_gap = 8
outer_gap = 8
bar_height = 0                # set to e.g. 36 when using SketchyBar with auto-hidden menu bar
sketchybar = false            # set true to push workspace/layout updates to SketchyBar
accordion_padding = 30
resize_step = 0.05
tray_icon = true
monitor_badges = true
active_border_color = "#33CCFF"
inactive_border_color = "default"
floating_border_color = "#FF9933"
border_width = 2.5

[animations]
enabled = true
move_duration_ms = 180
open_duration_ms = 200
open_scale = 0.86
fps = 120
bezier = [0.05, 0.9, 0.1, 1.0]

[rules]
ignore_apps = [
  "AutoMacTile",
  "Raycast",
  "Alfred",
  "Spotlight",
  "CleanShot X",
  "Shottr",
  "1Password",
  "Bartender",
  "Ice",
  "Stats",
]
ignore_bundle_ids = [
  "com.apple.Spotlight",
  "com.apple.notificationcenterui",
  "com.apple.controlcenter",
  "com.raycast.macos",
  "com.runningwithcrayons.Alfred",
]
float_apps = [
  "Calculator",
  "System Settings",
  "Archive Utility",
]
float_titles = [
  "Calculator",
  "Picture in Picture",
]

[keybindings]
# On macOS, Alt maps to the Option (⌥) key. You can also write Opt, Cmd, Ctrl, Shift.
focus_left = "Alt+Left"
focus_down = "Alt+Down"
focus_up = "Alt+Up"
focus_right = "Alt+Right"

swap_left = "Alt+Shift+Left"
swap_down = "Alt+Shift+Down"
swap_up = "Alt+Shift+Up"
swap_right = "Alt+Shift+Right"

resize_left = "Alt+Ctrl+Left"
resize_down = "Alt+Ctrl+Down"
resize_up = "Alt+Ctrl+Up"
resize_right = "Alt+Ctrl+Right"

focus_prev_monitor = "Alt+Comma"
focus_next_monitor = "Alt+Period"
move_prev_monitor = "Alt+Shift+Comma"
move_next_monitor = "Alt+Shift+Period"

cycle_layout = "Alt+W"
layout_fibonacci = "Alt+Ctrl+1"
layout_horizontal = "Alt+Ctrl+2"
layout_vertical = "Alt+Ctrl+3"
layout_stacking = "Alt+Ctrl+4"
layout_floating = "Alt+Ctrl+5"

toggle_float = "Alt+T"
toggle_monocle = "Alt+F"
close_window = "Alt+Q"

reload_config = "Alt+Shift+R"
toggle_pause = "Alt+Shift+P"
quit = "Alt+Shift+Q"

workspace_1 = "Alt+1"
workspace_2 = "Alt+2"
workspace_3 = "Alt+3"
workspace_4 = "Alt+4"
workspace_5 = "Alt+5"
workspace_6 = "Alt+6"
workspace_7 = "Alt+7"
workspace_8 = "Alt+8"
workspace_9 = "Alt+9"

move_to_workspace_1 = "Alt+Shift+1"
move_to_workspace_2 = "Alt+Shift+2"
move_to_workspace_3 = "Alt+Shift+3"
move_to_workspace_4 = "Alt+Shift+4"
move_to_workspace_5 = "Alt+Shift+5"
move_to_workspace_6 = "Alt+Shift+6"
move_to_workspace_7 = "Alt+Shift+7"
move_to_workspace_8 = "Alt+Shift+8"
move_to_workspace_9 = "Alt+Shift+9"

# App launchers (macOS equivalents of AutoWinTile's default launchers)
[[launch]]
hotkey = "Alt+Enter"
command = "open"
args = "-na Ghostty.app"

[[launch]]
hotkey = "Alt+B"
command = "/Applications/Zen.app/Contents/MacOS/zen"
args = "--new-window"

[[launch]]
hotkey = "Alt+A"
command = "code"
args = "--agents"

[[launch]]
hotkey = "Alt+C"
command = "code"
args = "-n"

[[launch]]
hotkey = "Alt+E"
command = "open"
args = "-a Finder ~"
"""

public struct AnimationConfig: Equatable {
    public var enabled: Bool = true
    public var moveDurationMs: UInt32 = 180
    public var openDurationMs: UInt32 = 200
    public var openScale: Float = 0.86
    public var fps: UInt32 = 120
    public var bezier: (Float, Float, Float, Float) = (0.05, 0.9, 0.1, 1.0)

    public static func == (lhs: AnimationConfig, rhs: AnimationConfig) -> Bool {
        lhs.enabled == rhs.enabled
            && lhs.moveDurationMs == rhs.moveDurationMs
            && lhs.openDurationMs == rhs.openDurationMs
            && lhs.openScale == rhs.openScale
            && lhs.fps == rhs.fps
            && lhs.bezier.0 == rhs.bezier.0 && lhs.bezier.1 == rhs.bezier.1
            && lhs.bezier.2 == rhs.bezier.2 && lhs.bezier.3 == rhs.bezier.3
    }
}

public struct RulesConfig: Equatable {
    public var ignoreApps: [String] = [
        "AutoMacTile", "Raycast", "Alfred", "Spotlight", "CleanShot X",
        "Shottr", "1Password", "Bartender", "Ice", "Stats",
    ]
    public var ignoreBundleIDs: [String] = [
        "com.apple.Spotlight", "com.apple.notificationcenterui", "com.apple.controlcenter",
        "com.raycast.macos", "com.runningwithcrayons.Alfred",
    ]
    public var floatApps: [String] = ["Calculator", "System Settings", "Archive Utility"]
    public var floatTitles: [String] = ["Calculator", "Picture in Picture"]
}

public struct LaunchBinding: Equatable {
    public var hotkey: String
    public var command: String
    public var args: String
}

public struct KeybindingsConfig: Equatable {
    public var focusLeft = "Alt+Left"
    public var focusDown = "Alt+Down"
    public var focusUp = "Alt+Up"
    public var focusRight = "Alt+Right"

    public var swapLeft = "Alt+Shift+Left"
    public var swapDown = "Alt+Shift+Down"
    public var swapUp = "Alt+Shift+Up"
    public var swapRight = "Alt+Shift+Right"

    public var resizeLeft = "Alt+Ctrl+Left"
    public var resizeDown = "Alt+Ctrl+Down"
    public var resizeUp = "Alt+Ctrl+Up"
    public var resizeRight = "Alt+Ctrl+Right"

    public var focusPrevMonitor = "Alt+Comma"
    public var focusNextMonitor = "Alt+Period"
    public var movePrevMonitor = "Alt+Shift+Comma"
    public var moveNextMonitor = "Alt+Shift+Period"

    public var cycleLayout = "Alt+W"
    public var layoutFibonacci = "Alt+Ctrl+1"
    public var layoutHorizontal = "Alt+Ctrl+2"
    public var layoutVertical = "Alt+Ctrl+3"
    public var layoutStacking = "Alt+Ctrl+4"
    public var layoutFloating = "Alt+Ctrl+5"

    public var toggleFloat = "Alt+T"
    public var toggleMonocle = "Alt+F"
    public var closeWindow = "Alt+Q"

    public var reloadConfig = "Alt+Shift+R"
    public var togglePause = "Alt+Shift+P"
    public var quit = "Alt+Shift+Q"

    public var workspaces: [String] = (1...9).map { "Alt+\($0)" }
    public var moveToWorkspaces: [String] = (1...9).map { "Alt+Shift+\($0)" }
}

public enum BorderColor: Equatable {
    case `default`
    case none
    case rgb(UInt8, UInt8, UInt8)

    public func dimmed() -> BorderColor {
        switch self {
        case .rgb(let r, let g, let b):
            return .rgb(UInt8(Int(r) * 55 / 100), UInt8(Int(g) * 55 / 100), UInt8(Int(b) * 55 / 100))
        default:
            return self
        }
    }
}

public func parseBorderColor(_ s: String) -> BorderColor {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.caseInsensitiveCompare("default") == .orderedSame { return .default }
    if trimmed.caseInsensitiveCompare("none") == .orderedSame { return .none }
    let hex = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
    guard hex.count == 6, let val = UInt32(hex, radix: 16) else { return .default }
    return .rgb(UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF))
}

public enum HotkeyAction: Equatable {
    case focus(Direction)
    case swap(Direction)
    case resize(Direction)
    case focusMonitor(Int)
    case moveMonitor(Int)
    case cycleLayout
    case setLayout(LayoutMode)
    case toggleFloat
    case toggleMonocle
    case closeWindow
    case reloadConfig
    case togglePause
    case quit
    case switchWorkspace(Int)
    case moveToWorkspace(Int)
    case launch(Int)
}

public struct HotkeySpec: Equatable {
    public var id: UInt32
    public var modifiers: UInt32
    public var keyCode: UInt32
    public var allowRepeat: Bool
    public var action: HotkeyAction
}

public func parseHotkey(_ spec: String) -> (modifiers: UInt32, keyCode: UInt32)? {
    let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    var mods: UInt32 = 0
    var vk: UInt32? = nil

    for raw in trimmed.split(separator: "+") {
        let part = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if part.isEmpty { continue }
        switch part {
        case "alt", "opt", "option": mods |= UInt32(optionKey)
        case "ctrl", "control": mods |= UInt32(controlKey)
        case "shift": mods |= UInt32(shiftKey)
        case "cmd", "command", "super", "win": mods |= UInt32(cmdKey)
        default: vk = parseKeyCode(part)
        }
    }
    guard let keyCode = vk else { return nil }
    return (mods, keyCode)
}

private func parseKeyCode(_ key: String) -> UInt32? {
    let map: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
        "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
        "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
        "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
        "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "space": kVK_Space, "enter": kVK_Return, "return": kVK_Return, "tab": kVK_Tab,
        "escape": kVK_Escape, "esc": kVK_Escape, "backspace": kVK_Delete,
        "comma": kVK_ANSI_Comma, ",": kVK_ANSI_Comma,
        "period": kVK_ANSI_Period, ".": kVK_ANSI_Period,
        "minus": kVK_ANSI_Minus, "-": kVK_ANSI_Minus,
        "equal": kVK_ANSI_Equal, "equals": kVK_ANSI_Equal, "=": kVK_ANSI_Equal,
        "slash": kVK_ANSI_Slash, "/": kVK_ANSI_Slash,
        "semicolon": kVK_ANSI_Semicolon, ";": kVK_ANSI_Semicolon,
        "lbracket": kVK_ANSI_LeftBracket, "[": kVK_ANSI_LeftBracket,
        "rbracket": kVK_ANSI_RightBracket, "]": kVK_ANSI_RightBracket,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
        "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
        "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    return map[key].map { UInt32($0) }
}

public struct Config: Equatable {
    public var defaultLayout: LayoutMode = .fibonacci
    public var innerGap: Int32 = 8
    public var outerGap: Int32 = 8
    public var barHeight: Int32 = 0
    public var sketchybar: Bool = false
    public var accordionPadding: Int32 = 30
    public var resizeStep: Float = 0.05
    public var trayIcon: Bool = true
    public var monitorBadges: Bool = true
    public var activeBorderColor: String = "#33CCFF"
    public var inactiveBorderColor: String = "default"
    public var floatingBorderColor: String = "#FF9933"
    public var borderWidth: Float = 2.5
    public var animations = AnimationConfig()
    public var rules = RulesConfig()
    public var keybindings = KeybindingsConfig()
    public var launch: [LaunchBinding] = [
        LaunchBinding(hotkey: "Alt+Enter", command: "open", args: "-na Ghostty.app"),
        LaunchBinding(hotkey: "Alt+B", command: "/Applications/Zen.app/Contents/MacOS/zen", args: "--new-window"),
        LaunchBinding(hotkey: "Alt+A", command: "code", args: "--agents"),
        LaunchBinding(hotkey: "Alt+C", command: "code", args: "-n"),
        LaunchBinding(hotkey: "Alt+E", command: "open", args: "-a Finder ~"),
    ]

    public var activeBorder: BorderColor { parseBorderColor(activeBorderColor) }
    public var inactiveBorder: BorderColor { parseBorderColor(inactiveBorderColor) }
    public var floatingBorder: BorderColor { parseBorderColor(floatingBorderColor) }

    public func shouldIgnore(appName: String, bundleID: String) -> Bool {
        let norm = stripAppSuffix(appName)
        if rules.ignoreApps.contains(where: { stripAppSuffix($0).caseInsensitiveCompare(norm) == .orderedSame }) {
            return true
        }
        return !bundleID.isEmpty && rules.ignoreBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame })
    }

    public func shouldFloat(appName: String, title: String) -> Bool {
        let norm = stripAppSuffix(appName)
        if rules.floatApps.contains(where: { stripAppSuffix($0).caseInsensitiveCompare(norm) == .orderedSame }) {
            return true
        }
        let lowerTitle = title.lowercased()
        return rules.floatTitles.contains(where: { !$0.isEmpty && lowerTitle.contains($0.lowercased()) })
    }

    public func buildHotkeys() -> [HotkeySpec] {
        let kb = keybindings
        var pairs: [(String, HotkeyAction, Bool)] = [
            (kb.focusLeft, .focus(.left), false),
            (kb.focusDown, .focus(.down), false),
            (kb.focusUp, .focus(.up), false),
            (kb.focusRight, .focus(.right), false),
            (kb.swapLeft, .swap(.left), false),
            (kb.swapDown, .swap(.down), false),
            (kb.swapUp, .swap(.up), false),
            (kb.swapRight, .swap(.right), false),
            (kb.resizeLeft, .resize(.left), true),
            (kb.resizeDown, .resize(.down), true),
            (kb.resizeUp, .resize(.up), true),
            (kb.resizeRight, .resize(.right), true),
            (kb.focusPrevMonitor, .focusMonitor(-1), false),
            (kb.focusNextMonitor, .focusMonitor(1), false),
            (kb.movePrevMonitor, .moveMonitor(-1), false),
            (kb.moveNextMonitor, .moveMonitor(1), false),
            (kb.cycleLayout, .cycleLayout, false),
            (kb.layoutFibonacci, .setLayout(.fibonacci), false),
            (kb.layoutHorizontal, .setLayout(.horizontal), false),
            (kb.layoutVertical, .setLayout(.vertical), false),
            (kb.layoutStacking, .setLayout(.stacking), false),
            (kb.layoutFloating, .setLayout(.floating), false),
            (kb.toggleFloat, .toggleFloat, false),
            (kb.toggleMonocle, .toggleMonocle, false),
            (kb.closeWindow, .closeWindow, false),
            (kb.reloadConfig, .reloadConfig, false),
            (kb.togglePause, .togglePause, false),
            (kb.quit, .quit, false),
        ]
        for i in 0..<min(kb.workspaces.count, 9) {
            pairs.append((kb.workspaces[i], .switchWorkspace(i), false))
        }
        for i in 0..<min(kb.moveToWorkspaces.count, 9) {
            pairs.append((kb.moveToWorkspaces[i], .moveToWorkspace(i), false))
        }
        for (idx, b) in launch.enumerated() where !b.command.trimmingCharacters(in: .whitespaces).isEmpty {
            pairs.append((b.hotkey, .launch(idx), false))
        }

        var out: [HotkeySpec] = []
        out.reserveCapacity(pairs.count)
        var id: UInt32 = 1
        for (spec, action, allowRepeat) in pairs {
            if let (mods, keyCode) = parseHotkey(spec) {
                out.append(HotkeySpec(id: id, modifiers: mods, keyCode: keyCode, allowRepeat: allowRepeat, action: action))
                id += 1
            }
        }
        return out
    }
}

private func stripAppSuffix(_ name: String) -> String {
    if name.lowercased().hasSuffix(".app") { return String(name.dropLast(4)) }
    if name.lowercased().hasSuffix(".exe") { return String(name.dropLast(4)) }
    return name
}

public func defaultConfigPath() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config", isDirectory: true)
        .appendingPathComponent("automactile", isDirectory: true)
        .appendingPathComponent("config.toml")
}

public func loadOrCreateConfig(explicitPath: String?) -> (Config, URL, String?) {
    let url = explicitPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? defaultConfigPath()
    if !FileManager.default.fileExists(atPath: url.path) {
        if explicitPath == nil {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? defaultConfigTOML.write(to: url, atomically: true, encoding: .utf8)
        } else {
            return (Config(), url, "Explicit config path not found; using defaults")
        }
    }
    switch loadConfig(from: url) {
    case .success(let cfg): return (cfg, url, nil)
    case .failure(let err): return (Config(), url, err.message)
    }
}

public struct ConfigError: Error {
    public let message: String
}

public func loadConfig(from url: URL) -> Result<Config, ConfigError> {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else {
        return .failure(ConfigError(message: "Failed to read \(url.path)"))
    }
    return parseConfigTOML(text)
}

// ponytail: minimal subset TOML parser (flat keys, [table], [[array]], strings, bools, numbers, arrays).
// Upgrade to a full TOML parser if nested inline tables or dates are ever needed.
public func parseConfigTOML(_ text: String) -> Result<Config, ConfigError> {
    var cfg = Config()
    var customLaunch: [LaunchBinding] = []
    var sawLaunchSection = false
    var section = ""

    let lines = text.components(separatedBy: .newlines)
    var i = 0
    while i < lines.count {
        let lineNum = i + 1
        let raw = stripTOMLComment(lines[i]).trimmingCharacters(in: .whitespaces)
        i += 1
        if raw.isEmpty { continue }

        if raw.hasPrefix("[[") && raw.hasSuffix("]]") {
            let name = String(raw.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            section = "[[\(name)]]"
            if name == "launch" {
                sawLaunchSection = true
                customLaunch.append(LaunchBinding(hotkey: "", command: "", args: ""))
            }
            continue
        }
        if raw.hasPrefix("[") && raw.hasSuffix("]") {
            section = String(raw.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            continue
        }

        guard let eqIdx = raw.firstIndex(of: "=") else {
            return .failure(ConfigError(message: "Invalid TOML at line \(lineNum): expected '='"))
        }
        let key = raw[..<eqIdx].trimmingCharacters(in: .whitespaces)
        var valStr = raw[raw.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)

        // Join multi-line arrays `[...]`.
        if valStr.hasPrefix("[") && !hasBalancedBrackets(valStr) {
            while i < lines.count && !hasBalancedBrackets(valStr) {
                valStr += " " + stripTOMLComment(lines[i]).trimmingCharacters(in: .whitespaces)
                i += 1
            }
            if !hasBalancedBrackets(valStr) {
                return .failure(ConfigError(message: "Invalid TOML at line \(lineNum): unterminated array"))
            }
        }

        if let err = applyConfigEntry(cfg: &cfg, launch: &customLaunch, section: section, key: key, valStr: valStr, lineNum: lineNum) {
            return .failure(ConfigError(message: err))
        }
    }

    if sawLaunchSection {
        cfg.launch = customLaunch
    }
    return .success(cfg)
}

private func stripTOMLComment(_ line: String) -> String {
    var inDouble = false
    var inSingle = false
    var escaped = false
    var out = ""
    for ch in line {
        if escaped { out.append(ch); escaped = false; continue }
        if ch == "\\" && inDouble { out.append(ch); escaped = true; continue }
        if ch == "\"" && !inSingle { inDouble.toggle(); out.append(ch); continue }
        if ch == "'" && !inDouble { inSingle.toggle(); out.append(ch); continue }
        if ch == "#" && !inDouble && !inSingle { break }
        out.append(ch)
    }
    return out
}

private func hasBalancedBrackets(_ s: String) -> Bool {
    var depth = 0
    var inDouble = false
    var inSingle = false
    var escaped = false
    for ch in s {
        if escaped { escaped = false; continue }
        if ch == "\\" && inDouble { escaped = true; continue }
        if ch == "\"" && !inSingle { inDouble.toggle(); continue }
        if ch == "'" && !inDouble { inSingle.toggle(); continue }
        if !inDouble && !inSingle {
            if ch == "[" { depth += 1 }
            else if ch == "]" { depth -= 1 }
        }
    }
    return depth <= 0
}

private func parseTOMLString(_ raw: String) -> String? {
    let s = raw.trimmingCharacters(in: .whitespaces)
    if s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") {
        let inner = s.dropFirst().dropLast()
        var out = ""
        var esc = false
        for ch in inner {
            if esc {
                switch ch {
                case "n": out.append("\n")
                case "t": out.append("\t")
                case "\\": out.append("\\")
                case "\"": out.append("\"")
                default: out.append(ch)
                }
                esc = false
            } else if ch == "\\" {
                esc = true
            } else {
                out.append(ch)
            }
        }
        return out
    }
    if s.count >= 2 && s.hasPrefix("'") && s.hasSuffix("'") {
        return String(s.dropFirst().dropLast())
    }
    return nil
}

private func parseTOMLArrayItems(_ raw: String) -> [String]? {
    let s = raw.trimmingCharacters(in: .whitespaces)
    guard s.hasPrefix("[") && s.hasSuffix("]") else { return nil }
    let inner = String(s.dropFirst().dropLast())
    var items: [String] = []
    var cur = ""
    var inDouble = false
    var inSingle = false
    var escaped = false
    for ch in inner {
        if escaped { cur.append(ch); escaped = false; continue }
        if ch == "\\" && inDouble { cur.append(ch); escaped = true; continue }
        if ch == "\"" && !inSingle { inDouble.toggle(); cur.append(ch); continue }
        if ch == "'" && !inDouble { inSingle.toggle(); cur.append(ch); continue }
        if ch == "," && !inDouble && !inSingle {
            let t = cur.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { items.append(t) }
            cur = ""
        } else {
            cur.append(ch)
        }
    }
    let last = cur.trimmingCharacters(in: .whitespaces)
    if !last.isEmpty { items.append(last) }
    return items
}

private func parseStringArray(_ raw: String) -> [String]? {
    guard let items = parseTOMLArrayItems(raw) else { return nil }
    var out: [String] = []
    for item in items {
        guard let str = parseTOMLString(item) else { return nil }
        out.append(str)
    }
    return out
}

private func parseFloatArray(_ raw: String) -> [Float]? {
    guard let items = parseTOMLArrayItems(raw) else { return nil }
    var out: [Float] = []
    for item in items {
        guard let f = Float(item) else { return nil }
        out.append(f)
    }
    return out
}

private func applyConfigEntry(
    cfg: inout Config,
    launch: inout [LaunchBinding],
    section: String,
    key: String,
    valStr: String,
    lineNum: Int
) -> String? {
    func bad(_ expected: String) -> String { "Invalid TOML at line \(lineNum): '\(key)' expects \(expected)" }

    switch section {
    case "":
        switch key {
        case "default_layout":
            guard let s = parseTOMLString(valStr), let mode = LayoutMode(rawValue: s.lowercased()) else { return bad("layout mode") }
            cfg.defaultLayout = mode
        case "inner_gap":
            guard let v = Int32(valStr) else { return bad("integer") }
            cfg.innerGap = v
        case "outer_gap":
            guard let v = Int32(valStr) else { return bad("integer") }
            cfg.outerGap = v
        case "bar_height":
            guard let v = Int32(valStr) else { return bad("integer") }
            cfg.barHeight = max(v, 0)
        case "sketchybar":
            guard let v = Bool(valStr) else { return bad("bool") }
            cfg.sketchybar = v
        case "accordion_padding":
            guard let v = Int32(valStr) else { return bad("integer") }
            cfg.accordionPadding = v
        case "resize_step":
            guard let v = Float(valStr) else { return bad("float") }
            cfg.resizeStep = v
        case "tray_icon":
            guard let v = Bool(valStr) else { return bad("bool") }
            cfg.trayIcon = v
        case "monitor_badges":
            guard let v = Bool(valStr) else { return bad("bool") }
            cfg.monitorBadges = v
        case "active_border_color":
            guard let s = parseTOMLString(valStr) else { return bad("string") }
            cfg.activeBorderColor = s
        case "inactive_border_color":
            guard let s = parseTOMLString(valStr) else { return bad("string") }
            cfg.inactiveBorderColor = s
        case "floating_border_color":
            guard let s = parseTOMLString(valStr) else { return bad("string") }
            cfg.floatingBorderColor = s
        case "border_width":
            guard let v = Float(valStr) else { return bad("float") }
            cfg.borderWidth = min(max(v, 1.0), 8.0)
        default: break
        }
    case "animations":
        switch key {
        case "enabled":
            guard let v = Bool(valStr) else { return bad("bool") }
            cfg.animations.enabled = v
        case "move_duration_ms":
            guard let v = UInt32(valStr) else { return bad("integer") }
            cfg.animations.moveDurationMs = v
        case "open_duration_ms":
            guard let v = UInt32(valStr) else { return bad("integer") }
            cfg.animations.openDurationMs = v
        case "open_scale":
            guard let v = Float(valStr) else { return bad("float") }
            cfg.animations.openScale = v
        case "fps":
            guard let v = UInt32(valStr) else { return bad("integer") }
            cfg.animations.fps = v
        case "bezier":
            guard let arr = parseFloatArray(valStr), arr.count == 4 else { return bad("4-float array") }
            cfg.animations.bezier = (arr[0], arr[1], arr[2], arr[3])
        default: break
        }
    case "rules":
        guard let arr = parseStringArray(valStr) else { return bad("string array") }
        switch key {
        case "ignore_apps", "ignore_processes": cfg.rules.ignoreApps = arr
        case "ignore_bundle_ids", "ignore_classes": cfg.rules.ignoreBundleIDs = arr
        case "float_apps", "float_processes": cfg.rules.floatApps = arr
        case "float_titles": cfg.rules.floatTitles = arr
        default: break
        }
    case "keybindings":
        guard let s = parseTOMLString(valStr) else { return bad("string") }
        switch key {
        case "focus_left": cfg.keybindings.focusLeft = s
        case "focus_down": cfg.keybindings.focusDown = s
        case "focus_up": cfg.keybindings.focusUp = s
        case "focus_right": cfg.keybindings.focusRight = s
        case "swap_left": cfg.keybindings.swapLeft = s
        case "swap_down": cfg.keybindings.swapDown = s
        case "swap_up": cfg.keybindings.swapUp = s
        case "swap_right": cfg.keybindings.swapRight = s
        case "resize_left": cfg.keybindings.resizeLeft = s
        case "resize_down": cfg.keybindings.resizeDown = s
        case "resize_up": cfg.keybindings.resizeUp = s
        case "resize_right": cfg.keybindings.resizeRight = s
        case "focus_prev_monitor": cfg.keybindings.focusPrevMonitor = s
        case "focus_next_monitor": cfg.keybindings.focusNextMonitor = s
        case "move_prev_monitor": cfg.keybindings.movePrevMonitor = s
        case "move_next_monitor": cfg.keybindings.moveNextMonitor = s
        case "cycle_layout": cfg.keybindings.cycleLayout = s
        case "layout_fibonacci": cfg.keybindings.layoutFibonacci = s
        case "layout_horizontal": cfg.keybindings.layoutHorizontal = s
        case "layout_vertical": cfg.keybindings.layoutVertical = s
        case "layout_stacking": cfg.keybindings.layoutStacking = s
        case "layout_floating": cfg.keybindings.layoutFloating = s
        case "toggle_float": cfg.keybindings.toggleFloat = s
        case "toggle_monocle": cfg.keybindings.toggleMonocle = s
        case "close_window": cfg.keybindings.closeWindow = s
        case "reload_config": cfg.keybindings.reloadConfig = s
        case "toggle_pause": cfg.keybindings.togglePause = s
        case "quit": cfg.keybindings.quit = s
        default:
            if key.hasPrefix("workspace_"), let n = Int(key.dropFirst("workspace_".count)), (1...9).contains(n) {
                cfg.keybindings.workspaces[n - 1] = s
            } else if key.hasPrefix("move_to_workspace_"), let n = Int(key.dropFirst("move_to_workspace_".count)), (1...9).contains(n) {
                cfg.keybindings.moveToWorkspaces[n - 1] = s
            }
        }
    case "[[launch]]":
        guard !launch.isEmpty, let s = parseTOMLString(valStr) else { return bad("string") }
        let idx = launch.count - 1
        switch key {
        case "hotkey": launch[idx].hotkey = s
        case "command": launch[idx].command = s
        case "args": launch[idx].args = s
        default: break
        }
    default:
        break
    }
    return nil
}
