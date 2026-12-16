# AutoMacTile

Fast, minimal, Hyprland-inspired automatic tiling window manager for macOS — native ARM64 Swift, zero external dependencies, single ~640 KB binary, 0% idle CPU.

![AutoMacTile Feature Showcase](./assets/automactile-demo.gif)

Port of **AutoWinTile** preserving the exact tiling modes, vertical monitor lock, per-monitor workspaces, animations, and keybindings.

## Features

- **Automatic Tiling Modes**: `fibonacci` (min-size-aware dwindle spiral with largest-tile rebalancing + balanced grid fallback + overflow to next workspace), `horizontal`, `vertical`, `stacking` (AeroSpace-style accordion with clickable peeking strips & Z-order fanning), and `floating` (free drag/resize per workspace).
- **Vertical Monitor Lock**: Portrait monitors (`height > width`) stay vertical (`vertical`, vertical `stacking`, or `floating`; `horizontal` and `fibonacci` are blocked).
- **Multi-Monitor & Workspaces**: Per-monitor independent workspaces `1–9` (zero-delay outer-corner parking, no SIP disable required), directional cross-monitor focus/swap, and automatic window rescue on display hot-plug or rotation.
- **Smooth Animations**: Hyprland-style cubic-bezier animations for position switching (mid-flight retargetable) and window opening (`open_scale`), capped to each display's refresh rate, with a parallel per-window async Accessibility placement dispatcher.
- **macOS Polish & Safety**: Click-through active and floating window border overlays (`#33CCFF` / `#FF9933`), mouse drag-to-swap, pop-to-floating (`Alt+T` with remembered geometry, tile-slot restoration, keyboard move/resize) & monocle (`Alt+F`), live menu bar badge & layout menu (`NSStatusItem`), single-instance guard (`flock`), and guaranteed parked-window recovery on exit or `SIGINT`/`SIGTERM`.

## Build, Check & Install

Requires macOS Command Line Tools (`swiftc`). No external packages.

```bash
make build          # compile ./automactile (~620 KB native binary)
make test           # run built-in self-checks (--self-test)
./automactile --check   # verify config, Accessibility permission, monitors & hotkeys
./automactile           # run directly
```

Install as a Dock-less `.app` bundle (`/Applications/AutoMacTile.app`) with optional Login LaunchAgent:

```bash
./install.sh                # build, install .app, add LaunchAgent, launch
./install.sh --no-startup   # install without login auto-start
./install.sh --uninstall    # remove app, symlink & LaunchAgent (keeps config.toml)
./install.sh --uninstall --purge-config
```

On first run, grant **System Settings → Privacy & Security → Accessibility** to `AutoMacTile`.

## Configuration

On first launch, AutoMacTile creates `~/.config/automactile/config.toml` from [config.example.toml](./config.example.toml).
For **SketchyBar**, set `bar_height = 36` (matching your bar height) and `sketchybar = true` to push live per-monitor workspace/layout state to `/tmp/automactile.state` and trigger `automactile_update` (use `automactile --workspace <display> <ws>` / `--cycle-layout <display>` in `click_script`).
Edit anytime via **Menu Bar → Open Config File**, save, and press `Alt+Shift+R` (`Option+Shift+R`) or **Menu Bar → Reload WM & Config** to reload in place without rebuilding. Pass `--config <path>` to override.

## Default Keybindings

On macOS, `Alt` maps to the **Option (`⌥`)** key (you can also write `Opt`, `Cmd`, `Ctrl`, `Shift` in `config.toml`).

| Action | Shortcut |
| --- | --- |
| Focus window (left / down / up / right, crosses monitors) | `Alt + Left / Down / Up / Right` |
| Swap / move window (crosses monitors at edges; nudges popped floating windows) | `Alt + Shift + Left / Down / Up / Right` |
| Resize split (or resize popped floating window, supports hold-repeat) | `Alt + Ctrl + Left / Down / Up / Right` |
| Switch workspace `1–9` (active monitor) | `Alt + 1..9` |
| Move focused window to workspace `1–9` | `Alt + Shift + 1..9` |
| Focus prev / next monitor | `Alt + ,` / `Alt + .` |
| Move focused window to prev / next monitor | `Alt + Shift + ,` / `Alt + Shift + .` |
| Cycle layout (`fibonacci → horizontal → vertical → stacking → floating`; vertical monitor: `vertical → stacking → floating`) | `Alt + W` |
| Set layout (`fibonacci` / `horizontal` / `vertical` / `stacking` / `floating`) | `Alt + Ctrl + 1 / 2 / 3 / 4 / 5` |
| Pop focused window to floating / return to tiling | `Alt + T` |
| Toggle monocle | `Alt + F` |
| Close focused window | `Alt + Q` |
| Reload config in place | `Alt + Shift + R` |
| Pause / resume tiling | `Alt + Shift + P` |
| Quit safely (restores all parked windows & clears borders) | `Alt + Shift + Q` |
| Launch Ghostty (new window) | `Alt + Enter` |
| Launch Zen Browser (new window) | `Alt + B` |
| Launch VS Code Agents window (`code --agents`) | `Alt + A` |
| Launch VS Code (new window) | `Alt + C` |
| Launch Finder | `Alt + E` |
