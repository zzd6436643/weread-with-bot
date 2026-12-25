import Cocoa
import CoreGraphics
import Foundation

let ADAPTER_ID = "macos-ipad-app"
let ADAPTER_VERSION = "0.1.0"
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
    let bundleKind: String?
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
    let version: String
    let pid: Int32?
    let windowCount: Int
    let windows: [ReaderWindowInfo]
    let selectedWindowId: UInt32?
    let screenshot: String?
    let action: String?
    let error: ErrorDetail?
}

struct EnvironmentSnapshot {
    let screenRecording: Bool
    let appRunning: Bool
    let readerWindows: [ReaderWindowInfo]
    let primaryPid: Int32?
}

let FIXTURE_PNG_BYTES: [UInt8] = [
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
    0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
    0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
    0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
    0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
    0x42, 0x60, 0x82
]

func emitAndExit(_ response: StatusResponse, exitCode: Int32) -> Never {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    if let data = try? encoder.encode(response), let str = String(data: data, encoding: .utf8) {
        print(str)
    } else {
        print("{\"ok\":false,\"adapter\":\"\(ADAPTER_ID)\",\"version\":\"\(ADAPTER_VERSION)\",\"error\":{\"code\":\"ERR_ENCODE\",\"message\":\"Failed to encode JSON\"}}")
    }
    exit(exitCode)
}

func isWereadOwner(_ owner: String) -> Bool {
    let lower = owner.lowercased()
    return owner.contains("微信读书") || lower == "weread"
}

func isIPadOnMacApp(_ app: NSRunningApplication) -> Bool {
    let fm = FileManager.default
    if let bundleURL = app.bundleURL {
        let path = bundleURL.path
        if path.contains("/Wrapper/") { return true }
        if fm.fileExists(atPath: bundleURL.appendingPathComponent("WrappedBundle").path) { return true }
        if fm.fileExists(atPath: bundleURL.appendingPathComponent("Wrapper").path) { return true }
        let directPlist = bundleURL.appendingPathComponent("Info.plist")
        if let dict = NSDictionary(contentsOf: directPlist),
           let platform = dict["DTPlatformName"] as? String,
           platform == "iphoneos" {
            return true
        }
        if fm.fileExists(atPath: bundleURL.appendingPathComponent("Contents/MacOS").path) {
            return false
        }
    }
    if let execURL = app.executableURL, execURL.path.contains("/Wrapper/") {
        return true
    }
    return false
}

func isIPadEditionPid(_ pid: Int32, knownIPadPids: Set<Int32>) -> Bool {
    if knownIPadPids.contains(pid) { return true }
    guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else {
        return false
    }
    return isIPadOnMacApp(app)
}

func collectEnvironment(fixturePath: String?) -> EnvironmentSnapshot {
    if let path = fixturePath {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let fixture = try? JSONDecoder().decode(FixtureInput.self, from: data) else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                selectedWindowId: nil, screenshot: nil, action: nil,
                error: ErrorDetail(code: "ERR_INVALID_FIXTURE", message: "Could not read or decode fixture JSON at \(path)")
            ), exitCode: 2)
        }
        let matchingOwner = fixture.rawWindows.filter { win in
            guard isWereadOwner(win.owner) else { return false }
            let kind = (win.bundleKind ?? "ipad").lowercased()
            return kind == "ipad" || kind == "macos-ipad-app"
        }
        let readerWins = matchingOwner
            .filter { $0.layer == 0 && $0.onScreen && $0.bounds.width >= MIN_READER_WIDTH && $0.bounds.height >= MIN_READER_HEIGHT }
            .map { ReaderWindowInfo(windowId: $0.windowId, pid: $0.pid, title: $0.title, bounds: $0.bounds) }
        let pid = readerWins.first?.pid ?? matchingOwner.first?.pid
        return EnvironmentSnapshot(
            screenRecording: fixture.screenRecording,
            appRunning: fixture.appRunning || !matchingOwner.isEmpty,
            readerWindows: readerWins,
            primaryPid: pid
        )
    }

    let screenAccess = CGPreflightScreenCaptureAccess()
    let runningApps = NSWorkspace.shared.runningApplications.filter { app in
        let bid = app.bundleIdentifier ?? ""
        let name = app.localizedName ?? ""
        return (bid == "com.tencent.weread" || isWereadOwner(name)) && isIPadOnMacApp(app)
    }
    let knownIPadPids = Set(runningApps.map { $0.processIdentifier })

    let rawList = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    var matchingOwnerPids: [Int32] = Array(knownIPadPids)
    var readerWins: [ReaderWindowInfo] = []

    for win in rawList {
        let owner = win[kCGWindowOwnerName as String] as? String ?? ""
        let pid = (win[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
        guard isWereadOwner(owner) && isIPadEditionPid(pid, knownIPadPids: knownIPadPids) else { continue }
        if pid > 0 && !matchingOwnerPids.contains(pid) { matchingOwnerPids.append(pid) }
        let wid = (win[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
        let layer = (win[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
        let onScreen = (win[kCGWindowIsOnscreen as String] as? Bool)
            ?? (win[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue
            ?? false
        let title = win[kCGWindowName as String] as? String ?? ""
        let bDict = win[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let x = Int((bDict["X"] as? NSNumber)?.doubleValue ?? 0)
        let y = Int((bDict["Y"] as? NSNumber)?.doubleValue ?? 0)
        let w = Int((bDict["Width"] as? NSNumber)?.doubleValue ?? 0)
        let h = Int((bDict["Height"] as? NSNumber)?.doubleValue ?? 0)

        if layer == 0 && onScreen && w >= MIN_READER_WIDTH && h >= MIN_READER_HEIGHT {
            readerWins.append(ReaderWindowInfo(
                windowId: wid, pid: pid, title: title,
                bounds: WindowBounds(x: x, y: y, width: w, height: h)
            ))
        }
    }

    let appRunning = !matchingOwnerPids.isEmpty
    let primaryPid = readerWins.first?.pid ?? matchingOwnerPids.first
    return EnvironmentSnapshot(
        screenRecording: screenAccess,
        appRunning: appRunning,
        readerWindows: readerWins,
        primaryPid: primaryPid
    )
}

func prepareOutputDestination(outputPath: String, pid: Int32, windowId: UInt32, action: String) -> URL {
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: outputPath, isDirectory: &isDir) {
        if isDir.boolValue {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
                selectedWindowId: windowId, screenshot: nil, action: action,
                error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "Output path '\(outputPath)' is an existing directory.")
            ), exitCode: 4)
        }
        try? FileManager.default.removeItem(atPath: outputPath)
    }
    let outURL = URL(fileURLWithPath: outputPath)
    do {
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    } catch {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: action,
            error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "Failed to create parent directory for '\(outputPath)': \(error.localizedDescription)")
        ), exitCode: 4)
    }
    return outURL
}

func captureWindowToFile(pid: Int32, windowId: UInt32, outURL: URL, outputPath: String, action: String, isFixture: Bool) {
    if isFixture {
        do {
            try Data(FIXTURE_PNG_BYTES).write(to: outURL)
        } catch {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
                selectedWindowId: windowId, screenshot: nil, action: action,
                error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "Failed to write fixture PNG to '\(outputPath)': \(error.localizedDescription)")
            ), exitCode: 4)
        }
        return
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = ["-x", "-o", "-l", String(windowId), outputPath]
    proc.standardOutput = FileHandle.nullDevice
    let errPipe = Pipe()
    proc.standardError = errPipe
    do {
        try proc.run()
        proc.waitUntilExit()
    } catch {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: action,
            error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: "Failed to launch screencapture: \(error.localizedDescription)")
        ), exitCode: 4)
    }

    let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
    let fileSize = (attrs?[.size] as? UInt64) ?? 0
    if proc.terminationStatus != 0 || fileSize == 0 {
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sessionDict = CGSessionCopyCurrentDictionary() as? [String: Any]
        let isLocked = (sessionDict?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
        let isAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let lockHint = (isLocked || isAsleep) ? " (Mac screen is locked or display is asleep; unlock screen and retry)" : ""
        let detail = (errText.isEmpty ? "screencapture exited with status \(proc.terminationStatus)" : "screencapture exited with status \(proc.terminationStatus): \(errText)") + lockHint
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: action,
            error: ErrorDetail(code: "ERR_CAPTURE_FAILED", message: detail)
        ), exitCode: 4)
    }
}

func postBackgroundKey(pid: Int32, windowId: UInt32, keyCode: CGKeyCode, action: String, isFixture: Bool) {
    if isFixture { return }
    let src = CGEventSource(stateID: .hidSystemState)
    guard let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
          let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: pid, windowCount: 0, windows: [],
            selectedWindowId: windowId, screenshot: nil, action: action,
            error: ErrorDetail(code: "ERR_KEY_EVENT_FAILED", message: "Failed to construct CGEvent")
        ), exitCode: 5)
    }
    down.postToPid(pid)
    usleep(40_000)
    up.postToPid(pid)
}

func runMain() -> Never {
    var args = Array(CommandLine.arguments.dropFirst())
    guard let subcommand = args.first else {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: nil,
            error: ErrorDetail(code: "ERR_USAGE", message: "Usage: weread-macos-ipad-ctl <version | --version | status | capture <out.png> | next <out.png> | prev <out.png>> [--window-id <wid>] [--wait-ms <ms>] [--fixture <path>]")
        ), exitCode: 1)
    }
    args.removeFirst()

    if subcommand == "version" || subcommand == "--version" {
        guard args.isEmpty else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                selectedWindowId: nil, screenshot: nil, action: "version",
                error: ErrorDetail(code: "ERR_USAGE", message: "'\(subcommand)' does not accept additional arguments or options.")
            ), exitCode: 1)
        }
        emitAndExit(StatusResponse(
            ok: true, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: "version", error: nil
        ), exitCode: 0)
    }

    var positional: [String] = []
    var requestedWid: UInt32? = nil
    var waitMs: Int = 350
    var fixturePath: String? = nil

    var i = 0
    while i < args.count {
        switch args[i] {
        case "--window-id":
            guard i + 1 < args.count, let w = UInt32(args[i + 1]) else {
                emitAndExit(StatusResponse(
                    ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                    selectedWindowId: nil, screenshot: nil, action: subcommand,
                    error: ErrorDetail(code: "ERR_USAGE", message: "--window-id requires a numeric window ID")
                ), exitCode: 1)
            }
            requestedWid = w
            i += 2
        case "--wait-ms":
            guard i + 1 < args.count, let ms = Int(args[i + 1]), ms >= 0 else {
                emitAndExit(StatusResponse(
                    ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                    selectedWindowId: nil, screenshot: nil, action: subcommand,
                    error: ErrorDetail(code: "ERR_USAGE", message: "--wait-ms requires a non-negative integer")
                ), exitCode: 1)
            }
            waitMs = ms
            i += 2
        case "--fixture":
            guard i + 1 < args.count, !args[i + 1].isEmpty else {
                emitAndExit(StatusResponse(
                    ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                    selectedWindowId: nil, screenshot: nil, action: subcommand,
                    error: ErrorDetail(code: "ERR_USAGE", message: "--fixture requires a file path")
                ), exitCode: 1)
            }
            fixturePath = args[i + 1]
            i += 2
        default:
            if args[i].hasPrefix("-") {
                emitAndExit(StatusResponse(
                    ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                    selectedWindowId: nil, screenshot: nil, action: subcommand,
                    error: ErrorDetail(code: "ERR_USAGE", message: "Unknown option '\(args[i])'")
                ), exitCode: 1)
            }
            positional.append(args[i])
            i += 1
        }
    }

    switch subcommand {
    case "status":
        guard positional.isEmpty else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                selectedWindowId: nil, screenshot: nil, action: subcommand,
                error: ErrorDetail(code: "ERR_USAGE", message: "'status' does not accept positional arguments.")
            ), exitCode: 1)
        }
    case "capture", "next", "prev":
        guard positional.count == 1, !positional[0].isEmpty else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
                selectedWindowId: nil, screenshot: nil, action: subcommand,
                error: ErrorDetail(code: "ERR_USAGE", message: "Expected exactly one <output_png_path> argument for '\(subcommand)'.")
            ), exitCode: 1)
        }
    default:
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_USAGE", message: "Unknown subcommand '\(subcommand)'. Expected version, --version, status, capture, next, or prev.")
        ), exitCode: 1)
    }

    let env = collectEnvironment(fixturePath: fixturePath)
    let isFixture = (fixturePath != nil)

    if !env.screenRecording {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: env.primaryPid, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_SCREEN_RECORDING_DENIED", message: "Screen Recording permission is not granted for the host application. Enable it in System Settings -> Privacy & Security -> Screen Recording.")
        ), exitCode: 10)
    }

    if !env.appRunning {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: nil, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_APP_NOT_RUNNING", message: "WeRead Mac/iPad app (微信读书) is not running. Please open 微信读书.app and open the book you want to read.")
        ), exitCode: 11)
    }

    if env.readerWindows.isEmpty {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: env.primaryPid, windowCount: 0, windows: [],
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_WINDOW_NOT_ONSCREEN", message: "WeRead is running, but no main reader window is on-screen (it may be minimized with Cmd+M or hidden with Cmd+H). Un-minimize it and leave it behind your current window.")
        ), exitCode: 12)
    }

    if subcommand == "status" {
        emitAndExit(StatusResponse(
            ok: true, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: env.primaryPid,
            windowCount: env.readerWindows.count, windows: env.readerWindows,
            selectedWindowId: env.readerWindows.count == 1 ? env.readerWindows[0].windowId : nil,
            screenshot: nil, action: "status", error: nil
        ), exitCode: 0)
    }

    let outputPath = positional[0]
    let targetWindow: ReaderWindowInfo
    if let wid = requestedWid {
        guard let matched = env.readerWindows.first(where: { $0.windowId == wid }) else {
            emitAndExit(StatusResponse(
                ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
                selectedWindowId: nil, screenshot: nil, action: subcommand,
                error: ErrorDetail(code: "ERR_WINDOW_ID_NOT_FOUND", message: "Window ID \(wid) is not among active on-screen WeRead reader windows.")
            ), exitCode: 13)
        }
        targetWindow = matched
    } else if env.readerWindows.count == 1 {
        targetWindow = env.readerWindows[0]
    } else {
        emitAndExit(StatusResponse(
            ok: false, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: env.primaryPid, windowCount: env.readerWindows.count, windows: env.readerWindows,
            selectedWindowId: nil, screenshot: nil, action: subcommand,
            error: ErrorDetail(code: "ERR_MULTIPLE_WINDOWS", message: "Detected \(env.readerWindows.count) active WeRead reader windows. Confirm with the user which window to read and pass --window-id <wid>.")
        ), exitCode: 14)
    }

    let outURL = prepareOutputDestination(outputPath: outputPath, pid: targetWindow.pid, windowId: targetWindow.windowId, action: subcommand)

    if subcommand == "next" {
        postBackgroundKey(pid: targetWindow.pid, windowId: targetWindow.windowId, keyCode: CGKeyCode(124), action: subcommand, isFixture: isFixture)
        if !isFixture && waitMs > 0 {
            Thread.sleep(forTimeInterval: Double(waitMs) / 1000.0)
        }
    } else if subcommand == "prev" {
        postBackgroundKey(pid: targetWindow.pid, windowId: targetWindow.windowId, keyCode: CGKeyCode(123), action: subcommand, isFixture: isFixture)
        if !isFixture && waitMs > 0 {
            Thread.sleep(forTimeInterval: Double(waitMs) / 1000.0)
        }
    }

    captureWindowToFile(pid: targetWindow.pid, windowId: targetWindow.windowId, outURL: outURL, outputPath: outputPath, action: subcommand, isFixture: isFixture)

    emitAndExit(StatusResponse(
        ok: true, adapter: ADAPTER_ID, version: ADAPTER_VERSION, pid: targetWindow.pid,
        windowCount: env.readerWindows.count, windows: env.readerWindows,
        selectedWindowId: targetWindow.windowId, screenshot: outputPath,
        action: subcommand, error: nil
    ), exitCode: 0)
}

runMain()
