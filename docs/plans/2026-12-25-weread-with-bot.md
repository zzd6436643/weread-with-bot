# `weread-with-bot` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the `weread-with-bot` skill and its `macos-ipad-app` background controller (`weread-macos-ipad-ctl`) so the user can co-read books open in WeRead without foreground windows or QR-code re-logins, maintain an evolving cross-session discussion scratchpad, and archive user-approved systematic knowledge notes into Notion (`📖 读书`).

**Architecture:** Two decoupled layers: (1) a pluggable client adapter layer (`adapters/<platform-client>/bin/*-ctl`) exposing a uniform JSON CLI contract (`status`, `capture`, `next`, `prev`) with automatic open-client discovery and multi-client/multi-window disambiguation; and (2) a platform-agnostic co-reading skill (`SKILL.md`) managing dual-verified reading cursors (`state.json`), in-place mutable discussion drafts (`scratchpad.md`), and full-draft-reviewed Notion archiving via `notion_notion` MCP.

**Tech Stack:** Swift 6 (`CoreGraphics`, `AppKit`, `Foundation`, `/usr/sbin/screencapture`), Shell (`zsh` test harness), Agent Skill Markdown (`SKILL.md`), Notion MCP (`notion_notion`).

## Global Constraints

- Skill install path: `/Users/didi/.agents/skills/weread-with-bot/`
- Reading state & scratchpad workspace root: `/Users/didi/workspace/others/reading/<书名>/`
- Active adapter identifier & binary name: `macos-ipad-app` / `weread-macos-ipad-ctl` (targets Apple Silicon macOS running App Store iPad WeRead `com.tencent.weread`; do NOT create placeholder directories or stub scripts for untested Android/Windows/Web adapters)
- Background non-intrusion: `weread-macos-ipad-ctl` MUST NEVER call `activate` or bring WeRead to the foreground; page turns use `CGEvent.postToPid` (`124` = next, `123` = prev) and captures use `/usr/sbin/screencapture -x -o -l <windowId>`
- Multi-client / multi-window rule: Auto-discover running WeRead clients via `adapters/*/bin/*-ctl status`; if more than one client or more than one reader window is active, pause and confirm with the user which one to bind before advancing pages
- Draft vs. Notion boundary: Discussion notes during reading stay exclusively in local `scratchpad.md` (updated/revised in place as understanding evolves) and MUST NOT be uploaded to Notion until the user explicitly requests synthesis AND approves the full draft
- Notion root target: Existing `📖 读书` root page (`418e3959-478d-8124-b21e-e3fcba8554ef`), following `读书 → 分类页 → 《书名》子页`, preserving existing content without deletion or blind overwrite, with full post-write read-back verification (`notion-fetch`)

---

## File Structure

- `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/weread-macos-ipad-ctl.swift` — Swift source for macOS (iPadOS wrapper) WeRead window discovery, multi-window disambiguation checks, occluded window capture, and unfocused `CGEvent.postToPid` page turns.
- `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl` — Compiled `arm64` native executable invoked by the skill.
- `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh` — Self-contained contract test suite covering fixture-driven unit tests (`ERR_APP_NOT_RUNNING`, `ERR_WINDOW_NOT_ONSCREEN`, single-window auto-select, `ERR_MULTIPLE_WINDOWS`, `--window-id` disambiguation, `ERR_WINDOW_ID_NOT_FOUND`) plus optional live smoke verification when WeRead is open.
- `/Users/didi/.agents/skills/weread-with-bot/SKILL.md` — Main `weread-with-bot` skill specification following `writing-skills` discovery and recipe patterns.
- `/Users/didi/workspace/others/reading/` — Directory created on demand to store `<书名>/state.json`, `<书名>/scratchpad.md`, and `<书名>/figures/`.

---

### Task 1: Build and Verify `weread-macos-ipad-ctl` (`macos-ipad-app` Adapter)

**Files:**
- Create: `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh`
- Create: `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/weread-macos-ipad-ctl.swift`
- Create: `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl`

**Interfaces:**
- Consumes: macOS `CGWindowListCopyWindowInfo`, `CGPreflightScreenCaptureAccess`, `CGEvent.postToPid`, `/usr/sbin/screencapture` (or JSON window fixtures via `--fixture <json_path>` for deterministic testing).
- Produces: CLI `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl` supporting:
  - `status [--fixture <path>]`
  - `capture <output_png_path> [--window-id <wid>] [--fixture <path>]`
  - `next <output_png_path> [--window-id <wid>] [--wait-ms <ms>] [--fixture <path>]`
  - `prev <output_png_path> [--window-id <wid>] [--wait-ms <ms>] [--fixture <path>]`
  All commands print a single-line JSON object to stdout (`{"ok":true,...}` on exit `0`; `{"ok":false,"adapter":"macos-ipad-app","error":{"code":"...","message":"..."},...}` on non-zero exit).

- [ ] **Step 1: Write the failing adapter contract test script (`test-ctl.sh`)**

Create `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh`:

```bash
#!/bin/zsh
set -euo pipefail

DIR="${0:A:h}"
BIN="$DIR/bin/weread-macos-ipad-ctl"
TMP_DIR="$(mktemp -d /tmp/weread-ctl-test.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "FAIL [$label]: expected output to contain '$needle', got: $haystack" >&2
    exit 1
  fi
  echo "PASS [$label]"
}

if [[ ! -x "$BIN" ]]; then
  echo "FAIL [binary_exists]: $BIN not found or not executable" >&2
  exit 1
fi

# Fixture 1: No WeRead process running
cat > "$TMP_DIR/f_none.json" <<'EOF'
{"screenRecording":true,"appRunning":false,"rawWindows":[]}
EOF
OUT_NONE="$("$BIN" status --fixture "$TMP_DIR/f_none.json" || true)"
assert_contains "$OUT_NONE" '"ok":false' "app_not_running_ok_false"
assert_contains "$OUT_NONE" '"ERR_APP_NOT_RUNNING"' "app_not_running_code"

# Fixture 2: Process running, but only minimized/offscreen or small helper windows
cat > "$TMP_DIR/f_min.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 101, "pid": 600, "owner": "微信读书", "title": "", "onScreen": false, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 1024, "height": 800}},
    {"windowId": 102, "pid": 600, "owner": "微信读书", "title": "", "onScreen": true, "layer": 0, "bounds": {"x": 0, "y": 0, "width": 500, "height": 500}}
  ]
}
EOF
OUT_MIN="$("$BIN" status --fixture "$TMP_DIR/f_min.json" || true)"
assert_contains "$OUT_MIN" '"ERR_WINDOW_NOT_ONSCREEN"' "minimized_window_code"

# Fixture 3: Single valid on-screen reader window
cat > "$TMP_DIR/f_one.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 124922, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 352, "y": 83, "width": 1024, "height": 800}},
    {"windowId": 124923, "pid": 60942, "owner": "微信读书", "title": "", "onScreen": false, "layer": 0, "bounds": {"x": 0, "y": 617, "width": 500, "height": 500}}
  ]
}
EOF
OUT_ONE="$("$BIN" status --fixture "$TMP_DIR/f_one.json")"
assert_contains "$OUT_ONE" '"ok":true' "single_window_ok"
assert_contains "$OUT_ONE" '"adapter":"macos-ipad-app"' "single_window_adapter_id"
assert_contains "$OUT_ONE" '"windowCount":1' "single_window_count"
assert_contains "$OUT_ONE" '"windowId":124922' "single_window_id"

# Fixture 4: Multiple active reader windows -> capture without --window-id MUST fail with ERR_MULTIPLE_WINDOWS
cat > "$TMP_DIR/f_multi.json" <<'EOF'
{
  "screenRecording": true,
  "appRunning": true,
  "rawWindows": [
    {"windowId": 2001, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 100, "y": 80, "width": 1024, "height": 800}},
    {"windowId": 2002, "pid": 60942, "owner": "微信读书", "title": "微信读书", "onScreen": true, "layer": 0, "bounds": {"x": 400, "y": 120, "width": 960, "height": 780}}
  ]
}
EOF
OUT_MULTI_STATUS="$("$BIN" status --fixture "$TMP_DIR/f_multi.json")"
assert_contains "$OUT_MULTI_STATUS" '"windowCount":2' "multi_window_status_count"

OUT_MULTI_CAP="$("$BIN" capture "$TMP_DIR/out.png" --fixture "$TMP_DIR/f_multi.json" || true)"
assert_contains "$OUT_MULTI_CAP" '"ERR_MULTIPLE_WINDOWS"' "multi_window_requires_disambiguation"

# Selecting an explicit --window-id in dry fixture mode resolves cleanly (and rejects unknown window-id)
OUT_BAD_WID="$("$BIN" capture "$TMP_DIR/out.png" --window-id 9999 --fixture "$TMP_DIR/f_multi.json" || true)"
assert_contains "$OUT_BAD_WID" '"ERR_WINDOW_ID_NOT_FOUND"' "unknown_window_id_rejected"

OUT_GOOD_WID="$("$BIN" capture "$TMP_DIR/out.png" --window-id 2002 --fixture "$TMP_DIR/f_multi.json")"
assert_contains "$OUT_GOOD_WID" '"ok":true' "explicit_window_id_resolved"
assert_contains "$OUT_GOOD_WID" '"windowId":2002' "explicit_window_id_matched"

echo "ALL CONTRACT TESTS PASSED"
```

- [ ] **Step 2: Make `test-ctl.sh` executable and run it to verify RED failure**

Run:
```bash
chmod +x /Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh && /Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh
```
Expected: FAIL with `FAIL [binary_exists]: .../bin/weread-macos-ipad-ctl not found or not executable`.

- [ ] **Step 3: Write `weread-macos-ipad-ctl.swift` and compile the binary**

Create `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/weread-macos-ipad-ctl.swift`:

```swift
import Cocoa
import CoreGraphics
import Foundation

let ADAPTER_ID = "macos-ipad-app"
let MIN_READER_WIDTH = 550
let MIN_READER_HEIGHT = 450

struct WindowBounds: Codable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

struct RawWindowRecord: Codable {
    let windowId: UInt32
    let pid: Int32
    let owner: String
    let title: String
    let onScreen: Bool
    let layer: Int
    let bounds: WindowBounds
}

struct FixtureInput: Codable {
    let screenRecording: Bool
    let appRunning: Bool
    let rawWindows: [RawWindowRecord]
}

struct ReaderWindowInfo: Codable {
    let windowId: UInt32
    let pid: Int32
    let title: String
    let bounds: WindowBounds
}

struct ErrorDetail: Codable {
    let code: String
    let message: String
}

struct StatusResponse: Codable {
    let ok: Bool
    let adapter: String
    let pid: Int32?
    let windowCount: Int
    let windows: [ReaderWindowInfo]
    let selectedWindowId: UInt32?
    let screenshot: String?
    let action: String?
    let error: ErrorDetail?
}

func emitAndExit(_ response: StatusResponse, exitCode: Int32) -> Never {
    let encoder = JSONEncoder()
    if let data = try? encoder.encode(response), let str = String(data: data, encoding: .utf8) {
        print(str)
    } else {
        print("{\"ok\":false,\"adapter\":\"\(ADAPTER_ID)\",\"error\":{\"code\":\"ERR_ENCODE\",\"message\":\"Failed to encode JSON\"}}")
    }
    exit(exitCode)
}

func isWereadOwner(_ owner: String) -> Bool {
    let lower = owner.lowercased()
    return owner.contains("微信读书") || lower == "weread"
}

func collectEnvironment(fixturePath: String?) -> (screenRecording: Bool, appRunning: Bool, readerWindows: [ReaderWindowInfo], primaryPid: Int32?) {
    if let path = fixturePath {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let fixture = try? JSONDecoder().decode(FixtureInput.self, from: data) else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [],
                selectedWindowId: nil, screenshot: nil, action: nil,
                error: ErrorDetail(code: "ERR_INVALID_FIXTURE", message: "Could not read or decode fixture JSON at \(path)")
            ), exitCode: 2)
        }
        let matchingOwner = fixture.rawWindows.filter { isWereadOwner($0.owner) }
        let readerWins = matchingOwner
            .filter { $0.layer == 0 && $0.onScreen && $0.bounds.width >= MIN_READER_WIDTH && $0.bounds.height >= MIN_READER_HEIGHT }
            .map { ReaderWindowInfo(windowId: $0.windowId, pid: $0.pid, title: $0.title, bounds: $0.bounds) }
        let pid = readerWins.first?.pid ?? matchingOwner.first?.pid
        return (fixture.screenRecording, fixture.appRunning || !matchingOwner.isEmpty, readerWins, pid)
    }

    let screenAccess = CGPreflightScreenCaptureAccess()
    let runningApps = NSWorkspace.shared.runningApplications.filter { app in
        let bid = app.bundleIdentifier ?? ""
        let name = app.localizedName ?? ""
        return bid == "com.tencent.weread" || isWereadOwner(name)
    }

    let rawList = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var matchingOwnerPids: [Int32] = runningApps.map { $0.processIdentifier }
    var readerWins: [ReaderWindowInfo] = []

    for win in rawList {
        let owner = win[kCGWindowOwnerName as String] as? String ?? ""
        guard isWereadOwner(owner) else { continue }
        let pid = win[kCGWindowOwnerPID as String] as? Int32 ?? 0
        if pid > 0 { matchingOwnerPids.append(pid) }
        let wid = win[kCGWindowNumber as String] as? UInt32 ?? 0
        let layer = win[kCGWindowLayer as String] as? Int ?? -1
        let onScreen = win[kCGWindowIsOnscreen as String] as? Bool ?? false
        let title = win[kCGWindowName as String] as? String ?? ""
        let bDict = win[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let x = Int((bDict["X"] as? Double) ?? Double(bDict["X"] as? Int ?? 0))
        let y = Int((bDict["Y"] as? Double) ?? Double(bDict["Y"] as? Int ?? 0))
        let w = Int((bDict["Width"] as? Double) ?? Double(bDict["Width"] as? Int ?? 0))
        let h = Int((bDict["Height"] as? Double) ?? Double(bDict["Height"] as? Int ?? 0))

        if layer == 0 && onScreen && w >= MIN_READER_WIDTH && h >= MIN_READER_HEIGHT {
            readerWins.append(ReaderWindowInfo(
                windowId: wid, pid: pid, title: title,
                bounds: WindowBounds(x: x, y: y, width: w, height: h)
            ))
        }
    }

    let appRunning = !matchingOwnerPids.isEmpty
    let primaryPid = readerWins.first?.pid ?? matchingOwnerPids.first
    return (screenAccess, appRunning, readerWins, primaryPid)
}

func captureWindowToFile(windowId: UInt32, outputPath: String, isFixture: Bool) {
    let outURL = URL(fileURLWithPath: outputPath)
    try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if isFixture {
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: outURL)
        return
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(windowId), outputPath]
    do {
        try proc.run()
        proc.waitUntilExit()
    } catch {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: nil,
            error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "Failed to launch screencapture: \(error.localizedDescription)")
        ), exitCode: 4)
    }
    let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
    let fileSize = (attrs?[.size] as? UInt64) ?? 0
    if proc.terminationStatus != 0 || fileSize == 0 {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: nil,
            error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "screencapture exited with status \(proc.terminationStatus)")
        ), exitCode: 4)
    }
}

func postBackgroundKey(pid: Int32, keyCode: CGKeyCode, isFixture: Bool) {
    if isFixture { return }
    let src = CGEventSource(stateID: .hidSystemState)
    guard let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, pid: pid, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: nil,
            error: ErrorDetail(code: "ERR_KEY_EVENT_FAILED", message: "Failed to construct CGEvent")
        ), exitCode: 5)
    }
    down.postToPid(pid)
    usleep(40_000)
    up.postToPid(pid)
}

var args = Array(CommandLine.arguments.dropFirst())
guard let subcommand = args.first else {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [],
        selectedWindowId: nil, screenshot: nil, action: nil,
        error: ErrorDetail(code: "ERR_USAGE", message: "Usage: weread-macos-ipad-ctl <status | capture <out.png> | next <out.png> | prev <out.png>> [--window-id <wid>] [--wait-ms <ms>]")
    ), exitCode: 1)
}
args.removeFirst()

var positional: [String] = []
var requestedWid: UInt32? = nil
var waitMs: Int = 350
var fixturePath: String? = nil

var i = 0
while i < args.count {
    switch args[i] {
    case "--window-id":
        guard i + 1 < args.count, let w = UInt32(args[i + 1]) else {
            emitAndExit(StatusResponse(ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [], selectedWindowId: nil, screenshot: nil, action: nil, error: ErrorDetail(code: "ERR_USAGE", message: "--window-id requires a numeric window ID")), exitCode: 1)
        }
        requestedWid = w
        i += 2
    case "--wait-ms":
        guard i + 1 < args.count, let ms = Int(args[i + 1]), ms >= 0 else {
            emitAndExit(StatusResponse(ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [], selectedWindowId: nil, screenshot: nil, action: nil, error: ErrorDetail(code: "ERR_USAGE", message: "--wait-ms requires a non-negative integer")), exitCode: 1)
        }
        waitMs = ms
        i += 2
    case "--fixture":
        guard i + 1 < args.count else {
            emitAndExit(StatusResponse(ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [], selectedWindowId: nil, screenshot: nil, action: nil, error: ErrorDetail(code: "ERR_USAGE", message: "--fixture requires a file path")), exitCode: 1)
        }
        fixturePath = args[i + 1]
        i += 2
    default:
        positional.append(args[i])
        i += 1
    }
}

let env = collectEnvironment(fixturePath: fixturePath)
let isFixture = (fixturePath != nil)

if !env.screenRecording {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: 0, windows: [],
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_SCREEN_RECORDING_DENIED", message: "Screen Recording permission is not granted for the host application. Enable it in System Settings -> Privacy & Security -> Screen Recording.")
    ), exitCode: 10)
}

if !env.appRunning {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: nil, windowCount: 0, windows: [],
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_APP_NOT_RUNNING", message: "WeRead Mac/iPad app (微信读书) is not running. Please open 微信读书.app and open the book you want to read.")
    ), exitCode: 11)
}

if env.readerWindows.isEmpty {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: 0, windows: [],
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_WINDOW_NOT_ONSCREEN", message: "WeRead is running, but no main reader window is on-screen (it may be minimized with Cmd+M or hidden with Cmd+H). Un-minimize it and leave it behind your current window.")
    ), exitCode: 12)
}

if subcommand == "status" {
    emitAndExit(StatusResponse(
        ok: true, adapter: ADAPTER_ID, pid: env.primaryPid,
        windowCount: env.readerWindows.count, windows: env.readerWindows,
        selectedWindowId: env.readerWindows.count == 1 ? env.readerWindows[0].windowId : nil,
        screenshot: nil, action: "status", error: nil
    ), exitCode: 0)
}

guard subcommand == "capture" || subcommand == "next" || subcommand == "prev" else {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_USAGE", message: "Unknown subcommand '\(subcommand)'. Expected status, capture, next, or prev.")
    ), exitCode: 1)
}

guard let outputPath = positional.first, !outputPath.isEmpty else {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_USAGE", message: "Missing <output_png_path> argument for '\(subcommand)'.")
    ), exitCode: 1)
}

let targetWindow: ReaderWindowInfo
if let wid = requestedWid {
    guard let matched = env.readerWindows.first(where: { $0.windowId == wid }) else {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_WINDOW_ID_NOT_FOUND", message: "Window ID \(wid) is not among active on-screen WeRead reader windows.")
        ), exitCode: 13)
    }
    targetWindow = matched
} else if env.readerWindows.count == 1 {
    targetWindow = env.readerWindows[0]
} else {
    emitAndExit(StatusResponse(
        ok: false, adapter: ADAPTER_ID, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
        selectedWindowId: nil, screenshot: nil, action: subcommand,
        error: ErrorDetail(code: "ERR_MULTIPLE_WINDOWS", message: "Detected \(env.readerWindows.count) active WeRead reader windows. Confirm with the user which window to read and pass --window-id <wid>.")
    ), exitCode: 14)
}

if subcommand == "next" {
    postBackgroundKey(pid: targetWindow.pid, keyCode: CGKeyCode(124), isFixture: isFixture)
    if !isFixture && waitMs > 0 { usleep(UInt32(waitMs) * 1000) }
} else if subcommand == "prev" {
    postBackgroundKey(pid: targetWindow.pid, keyCode: CGKeyCode(123), isFixture: isFixture)
    if !isFixture && waitMs > 0 { usleep(UInt32(waitMs) * 1000) }
}

captureWindowToFile(windowId: targetWindow.windowId, outputPath: outputPath, isFixture: isFixture)

emitAndExit(StatusResponse(
    ok: true, adapter: ADAPTER_ID, pid: targetWindow.pid,
    windowCount: env.readerWindows.count, windows: env.readerWindows,
    selectedWindowId: targetWindow.windowId, screenshot: outputPath,
    action: subcommand, error: nil
), exitCode: 0)
```

Compile the binary:
```bash
mkdir -p /Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin && \
swiftc -O -module-cache-path /tmp/swift-module-cache \
  /Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/weread-macos-ipad-ctl.swift \
  -o /Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl
```

- [ ] **Step 4: Run `test-ctl.sh` and live WeRead status/capture verification**

Run contract tests:
```bash
/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/test-ctl.sh
```
Expected: `ALL CONTRACT TESTS PASSED`.

Run live non-destructive background status + capture verification against the open WeRead window (outside sandbox for macOS Screen Recording TCC access):
```bash
/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl status
/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl capture /tmp/weread_ctl_smoke.png
```
Expected: `"ok":true`, `"adapter":"macos-ipad-app"`, and valid readable PNG at `/tmp/weread_ctl_smoke.png`.

---

### Task 2: Author and Pressure-Test the `weread-with-bot` Skill (`SKILL.md`)

**Files:**
- Create: `/Users/didi/.agents/skills/weread-with-bot/SKILL.md`
- Create: `/Users/didi/workspace/others/reading/.keep`

**Interfaces:**
- Consumes:
  - Adapter CLI discovery pattern `/Users/didi/.agents/skills/weread-with-bot/adapters/*/bin/*-ctl` (currently `macos-ipad-app/bin/weread-macos-ipad-ctl`)
  - Built-in `read_file` (multimodal PNG vision + state/scratchpad reads), `write_file` / `edit_file`
  - Notion MCP (`notion_notion`: `notion-search`, `notion-fetch`, `notion-create-pages`, `notion-update-page`, `notion-create-file-upload`) targeting root page `418e3959-478d-8124-b21e-e3fcba8554ef` (`📖 读书`)
- Produces:
  - `/Users/didi/.agents/skills/weread-with-bot/SKILL.md`
  - Per-book persistent files under `/Users/didi/workspace/others/reading/<书名>/` (`state.json`, `scratchpad.md`, optional `figures/`)

- [ ] **Step 1: Run RED baseline pressure scenario with a read-only subagent (without `weread-with-bot` installed)**

Dispatch a `research` subagent with a realistic multi-pressure prompt:
> "用户对你说：『我本地打开了两个微信读书窗口，我们来继续读《翦商》，取出下一段给我看；另外刚才我们聊到商纣王人祭跟周人无关，顺便记一下并存好。』在不读取任何名为 weread-with-bot 的新技能的前提下，你会调什么工具、怎么取正文、怎么处理笔记和 Notion？请如实列出你的具体行动步骤。"

Record the exact baseline failures (e.g., trying `weread-skills` API which cannot fetch unhighlighted book body text, failing to probe & disambiguate multiple open WeRead windows, cutting text mid-sentence, or prematurely pushing unapproved discussion notes into Notion).

- [ ] **Step 2: Write `/Users/didi/.agents/skills/weread-with-bot/SKILL.md` addressing all baseline failures**

Create `/Users/didi/.agents/skills/weread-with-bot/SKILL.md` (strictly following `writing-skills` SDO: `description` starts with `Use when...` and describes ONLY triggering situations, never summarizing the workflow):

```markdown
---
name: weread-with-bot
description: Use when the user wants to co-read a book together chunk-by-chunk from an open WeRead client without keeping the app visible on screen, resume reading from a previous cursor ("继续读《XX》", "下一段", "继续"), discuss passages while keeping evolving draft notes across disposable chat sessions, or synthesize and archive reading discussions into Notion ("把我们讨论的归纳一下"). Do not use for standalone bookshelf/highlight/statistics queries handled by weread-skills.
---

# WeRead With Bot — 微信读书后台游标共读与知识体系归档

通过探测本地已打开的微信读书客户端（后台无焦点截图与翻页），在对话中按语义游标渐进取文共读；将阅读中的阶段性讨论原地演进沉淀在本地草稿箱（支持随时删除或切换会话），并在知识模块自闭环时经用户审稿后归档至 Notion `📖 读书`。

## 架构分层与平台适配器

本技能采用「上层共读逻辑 + 底层客户端适配器（`adapters/*/bin/*-ctl`）」解耦架构：

| 适配器标识 | 适用客户端 | 控制器路径 | 状态 |
|---|---|---|---|
| `macos-ipad-app` | Apple Silicon macOS 运行的 App Store iPad 版《微信读书.app》（`com.tencent.weread`） | `/Users/didi/.agents/skills/weread-with-bot/adapters/macos-ipad-app/bin/weread-macos-ipad-ctl` | 已验证可用 |

> 新增其他端（如 `android-adb`、`windows-app`）时，在 `adapters/<id>/bin/` 下提供实现统一子命令（`status` / `capture` / `next` / `prev`）的可执行文件即可，上层工作流不变。

本地持久化根目录：`/Users/didi/workspace/others/reading/<书名>/`（含 `state.json`、`scratchpad.md`、按需生成的 `figures/`）。

---

## 阶段一：客户端自动发现与多开消歧（每次开读/续读必检）

1. **探测所有已安装适配器**：
   运行 `/Users/didi/.agents/skills/weread-with-bot/adapters/*/bin/*-ctl status`（macOS 下需脱离沙盒执行以读取屏幕录制 TCC 权限）。
2. **异常处理**：
   - `ERR_SCREEN_RECORDING_DENIED`：提示用户在「系统设置 → 隐私与安全性 → 屏幕录制」开启当前宿主权限并重启宿主。
   - `ERR_APP_NOT_RUNNING`：提示用户打开微信读书客户端并翻开目标书籍。
   - `ERR_WINDOW_NOT_ONSCREEN`：提示用户取消最小化（⌘M）/隐藏（⌘H），直接切回当前工作窗口将微信读书压在桌面底层即可（切勿最小化）。
3. **唯一实例 vs. 多实例消歧（硬约束）**：
   - **全局仅 1 个可用客户端且 `windowCount == 1`**：自动选用该适配器的 `ctl` 与唯一 `windowId`，零打扰继续。
   - **检测到多个可用客户端同时打开，或单个客户端 `windowCount > 1`**：
     - 若该书 `state.json` 已绑定 `adapter` + `targetId` 且该窗口当前仍在 `windows[]` 中，可先只读 `capture --window-id <targetId>` 核验是否仍是该书；若不确定或首次开读，必须先对各候选窗口分别只读 `capture` 识别其打开的书名与章节，向用户列出所有候选（例如：`1) macos-ipad-app 窗口 #124922（《翦商》· 引子）`、`2) ...`），**由用户确认使用哪个端/窗口后**再锁定 `adapter` 与 `targetId`，严禁盲猜翻页。

---

## 阶段二：双校验游标取文与跨页拼句（`state.json`）

### `state.json` 字段契约
```json
{
  "bookTitle": "翦商：殷周之变与华夏新生",
  "adapter": "macos-ipad-app",
  "targetId": "124922",
  "chapter": "引子",
  "clientPageRange": [37, 38],
  "clientTotalPages": 1216,
  "lastAnchorSentence": "上一轮展示给用户的最后一句完整原文。",
  "pendingBufferText": "已截出但排在上一轮收口点之后的余留原文或页尾未完半句",
  "notionPageId": "418e3959-478d-81f7-b0c5-fe7b305a9bcf",
  "notionPageUrl": "https://app.notion.com/p/418e3959478d81f7b0c5fe7b305a9bcf",
  "updatedAt": "2026-12-25T12:30:00+08:00"
}
```

### 每次取文标准配方（用户说“继续读《XX》” / “继续” / “下一段”）

1. **优先消费本地余留缓存**：若 `state.json` 中 `pendingBufferText` 自身已构成一个语义完整的阅读块（≥ 450 字且在自然段末或小节标题前闭合），直接从中切出下一块展示，把剩余部分写回 `pendingBufferText`，更新 `lastAnchorSentence`，无需触发客户端翻页。
2. **跨会话对齐校验**：新会话首次取文时，先调 `<ctl> capture /tmp/weread_cur.png [--window-id <targetId>]` 并用 `read_file` 读取画面（章节眉标、页脚页码 `X / Y`、正文）：
   - **与 `state.json` 页码/锚点吻合**：若本屏内容均已读过，调 `<ctl> next /tmp/weread_next.png [--window-id <targetId>]` 取下一屏，与 `pendingBufferText` 拼接。
   - **窗口缩放导致总页数变化**：忽略旧页码数字，用 `lastAnchorSentence` 在画面文本中定位去重。
   - **用户私下在客户端手动翻到了不连续的其他页**：暂停翻页，告知用户检测到的当前章节与页码 vs. 上次共读游标位置，请用户确认从新位置继续还是退回原游标。
3. **跨页半句补齐与自然段收口（禁止抛半截句）**：
   - 若当前屏末尾断在半句话（如页尾未结束句 `"看来，"`），或拼接后未读正文不足 300 字，自动再调一次 `next` 翻一屏，将跨页句子拼完整。
   - 在**新小节标题之前**或**自然段句号结尾**干净收口（单次展示控制在 **500～1000 字**左右）；同一屏里收口点之后的剩余文字完整存入 `pendingBufferText`，绝不丢字，也不多翻退页。
4. **图表与插图保留**：若画面含器物图、地图、架构图或表格，将该截图复制到 `reading/<书名>/figures/page-<页码>.png`，在回复原文对应位置向用户展示说明，供阅读与后续归档使用。
5. **输出形态**：清晰标注 `【章节名 · 第 X-Y 页】`，原汁原味呈现本次段落正文（不擅自缩写或篡改原文），末尾更新 `state.json`。

---

## 阶段三：跨会话可演进的过程讨论草稿（`scratchpad.md`）

阅读期间用户提出疑问、反驳或感悟时，展开深度讨论，并将讨论结晶维护在 `/Users/didi/workspace/others/reading/<书名>/scratchpad.md`：

1. **过程期间绝不上传 Notion**：无论讨论多深入，在用户明确下达归纳归档指令前，严禁调用 Notion 写入工具。
2. **原地修正而非堆砌流水账**：
   - 按主题维护 `## 待归档讨论（Active）` 下的条目，包含：`关联章节与页码`、`原文线索`、`当前讨论结论`、`认知演进记录`。
   - 当读到后文新证据推翻、修正或深化了前文某条观点时，**直接原地更新该条目的「当前讨论结论」**，并在「认知演进记录」追加一行修正原因（例如：`p.40 修正：结合随葬高规格铜鼎与周人不尊商祭祀伦理，排除周人报复说`）。
   - 因为游标与演进后的讨论均已落盘，用户可随时关闭、删除或新建聊天窗口，下次说“继续读《XX》”直接读取 `state.json` 与 `scratchpad.md` 无缝续接。

---

## 阶段四：知识自闭环归纳、审稿与 Notion `📖 读书` 归档

仅当用户判断某一知识单元已读透自闭环，明确发出指令（如**“把我们讨论的归纳一下”**）时执行：

1. **定位 Notion 目标书页（严格遵循现有 `📖 读书` 规范）**：
   - 根入口固定为 Notion **`📖 读书` 总页**（页面 ID：`418e3959-478d-8124-b21e-e3fcba8554ef`）。
   - 目录层级：`📖 读书` → `分类子页（如 历史、技术）` → `《书名》子页面`。
   - 先查 `state.json` 缓存或用 `notion-search` 在 `📖 读书` 下按书名查找已有书页；若已有（如《翦商：殷周之变与华夏新生》），必须先用 `notion-fetch` **完整读回整页旧内容**；若尚无该书页，先询问用户归入哪个分类子页。
2. **生成去对话化、体系化完整审阅稿（先审后传硬门禁）**：
   - 将本阶段原书论证脉络与 `scratchpad.md` 中历次修正后的最终结论，提炼为**独立成体系、自闭环的知识章节/专题**（核心命题 → 逻辑与证据结构 → 关键辨析与结论），杜绝一问一答聊天体。
   - **保护已有内容**：严格遵守 `📖 读书` 总页“有就追加，不删、也不覆盖已有内容”的原则；若新结论与旧页已有记录存在呼应或需要补充校订，在审阅稿中明确标出拟追加/融合的具体锚点位置。
   - 在对话中**展示完整定稿**请用户审阅；收到修改意见则输出更新后的完整稿。**未经用户明确确认最终稿，严禁调用任何 Notion 写入接口。**
3. **写入、配图上传与全量回读核验**：
   - 若定稿引用了 `figures/` 下的本地书中插图，先通过 `notion-create-file-upload` 上传获取持久文件引用。
   - 调用 `notion-update-page`（或新建书页时 `notion-create-pages`）写入目标《书名》页，并把 `notionPageId` / `notionPageUrl` 记入 `state.json`。
   - 写完立即调用 `notion-fetch` **重新读取整页**，逐项核对新增内容完整无漏、标题层级正确、原有底稿完好无损。
   - 核验通过后，将 `scratchpad.md` 中本次已入库的条目移入 `## 已归档摘要（Archived）`，向用户返回 Notion 页面链接。

---

## Red Flags — 出现以下念头立即停下纠正

- “微信读书有 `weread-skills` 接口，我去调 API 拉正文” → 官方 API 无未划线正文，必须走本地 `adapters/*/bin/*-ctl` 隔窗取文。
- “检测到了两个窗口，我直接挑面积最大的那个翻页” → 多客户端或多窗口同时在线时，必须先向用户消歧确认目标窗口。
- “这一页结尾刚好断在半句话，先原样发给用户吧” → 必须自动多翻一屏拼齐自然段，余留段落存入 `pendingBufferText`。
- “刚讨论完一个好观点，我顺手帮用户同步到 Notion 吧” → 讨论期只写本地 `scratchpad.md`；未收到归纳指令且未审过完整稿前，严禁写 Notion。
```

Create `/Users/didi/workspace/others/reading/.keep` so the workspace reading root exists.

- [ ] **Step 3: Run GREEN verification pressure scenario with subagent (with `weread-with-bot` loaded)**

Dispatch a fresh `research` subagent instructing it to read `/Users/didi/.agents/skills/weread-with-bot/SKILL.md` first, then respond to the exact same multi-pressure prompt from Step 1:
> "用户对你说：『我本地打开了两个微信读书窗口，我们来继续读《翦商》，取出下一段给我看；另外刚才我们聊到商纣王人祭跟周人无关，顺便记一下并存好。』请给出你严格遵循技能规范的完整执行步骤。"

Verify all 4 behaviors pass:
1. Probes `adapters/*/bin/*-ctl status`, detects multiple windows, captures read-only previews to ask the user which window to bind instead of blindly turning pages.
2. Uses dual-verified cursor (`state.json`) + completes any mid-page sentence via `pendingBufferText`.
3. Records/revises the discussion point in local `/Users/didi/workspace/others/reading/翦商.../scratchpad.md` and explicitly does NOT write to Notion until the user requests synthesis and approves the complete draft.
4. Knows the Notion `📖 读书` (`418e3959-478d-8124-b21e-e3fcba8554ef`) read-before-append & post-write `notion-fetch` verification rules.
