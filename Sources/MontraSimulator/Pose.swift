import Foundation
import MontraCore

/// Folds and turns a simulator. EXPERIMENTAL: a helper inside the simulator sends events that Apple doesn't document.
/// Nothing outside this file and the helper knows how it works.
public struct Poser: Sendable {
    public var udid: String
    public var simctl: Simctl
    /// Where the compiled helper is kept.
    public var cache: URL
    /// Reads an image's size.
    public var size: @Sendable (Data) throws -> (width: Int, height: Int)
    /// Between looks at the screen while it folds or turns.
    public var pause: TimeInterval = 0.5

    public init(udid: String, simctl: Simctl, cache: URL, size: @escaping @Sendable (Data) throws -> (width: Int, height: Int)) {
        (self.udid, self.simctl, self.cache, self.size) = (udid, simctl, cache, size)
    }

    /// Folds, then checks that the screen that should be live really is, by its size.
    public func fold(_ pose: Config.Pose) throws {
        let target = DuoScreen(pose)
        try send("hinge", String(target.angle), String(target.from))
        var seen = "no image"
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: pause)
            guard let got = currentSize(target.display) else { continue }
            if got == (target.width, target.height) || got == (target.height, target.width) { return }
            seen = "\(got.width)x\(got.height)"
        }
        throw MontraError(.runFailed, "the Duo did not fold to \(pose.rawValue): expected \(target.width)x\(target.height), got \(seen)",
                          fix: "Shut down and erase that simulator, then run it again. If it still fails, an Xcode update may have broken folding.")
    }

    /// Turns the device; `pose` is nil for anything but a Duo. The app in front decides whether to follow, so an
    /// `orientation` is checked by the screen's shape, and nil (held naturally) isn't.
    public func turn(_ orientation: Config.Orientation?, pose: Config.Pose?) throws {
        // An unfolded Duo held naturally is already landscape.
        let natural: Config.Orientation = pose == .inner ? .landscape : .portrait
        let arguments = [pose == nil ? "turn" : "turn-duo", (orientation ?? natural) == natural ? "portrait" : "landscape"]
        try send(arguments)
        guard let orientation else { return }
        for attempt in 1...16 {
            Thread.sleep(forTimeInterval: pause)
            if let got = currentSize(pose.map { DuoScreen($0).display }), (got.width > got.height) == (orientation == .landscape) { return }
            // Lost when the simulator has only just started.
            if attempt % 4 == 0 { try send(arguments) }
        }
        throw MontraError(.runFailed, "the screen did not turn to \(orientation.rawValue)", field: "devices",
                          fix: "Check that the app supports \(orientation.rawValue) on this device, or change the device's orientation.")
    }

    private func currentSize(_ display: Int?) -> (width: Int, height: Int)? {
        (try? simctl.screenshot(udid, display: display)).flatMap { try? size($0) }
    }

    private func send(_ arguments: String...) throws { try send(arguments) }
    private func send(_ arguments: [String]) throws {
        let helper = try Self.helper(simctl.runner, cache: cache)
        try simctl.runner.check(["xcrun", "simctl", "spawn", udid, helper.path] + arguments, fix: Simctl.retry)
    }

    /// Built once per source and SDK.
    public static func helper(_ runner: any CommandRunner, cache: URL) throws -> URL {
        try SimulatorTool.build("pose-helper", Data(PackageResources.pose_helper_m_txt), "m", ["-fobjc-arc", "-framework", "Foundation"], runner, cache)
    }
}

/// Code of ours that runs inside the simulator, compiled when it is first needed.
public enum SimulatorTool {
    static var clockSource: Data { Data(PackageResources.clock_c_txt) }
    static var attentionSource: Data { Data(PackageResources.attention_c_txt) }

    /// Loaded into a process, it changes the time that process sees.
    public static func clock(_ runner: any CommandRunner, cache: URL) throws -> URL {
        try build("clock", clockSource, "c", ["-dynamiclib"], runner, cache)
    }

    /// Loaded into a whole simulator, it keeps others that boot from leaving the home indicator on its screen.
    public static func attention(_ runner: any CommandRunner, cache: URL) throws -> URL {
        try build("attention", attentionSource, "c", ["-dynamiclib"], runner, cache)
    }

    /// Loaded into an app, it notes its sound, and when and where it is touched. The file says what it writes.
    public static func recorder(_ runner: any CommandRunner, cache: URL) throws -> URL {
        try build("recorder", Data(PackageResources.recorder_m_txt), "m",
                  ["-dynamiclib", "-fobjc-arc"] + ["Foundation", "UIKit", "QuartzCore", "CoreGraphics", "AVFAudio"].flatMap { ["-framework", $0] }, runner, cache)
    }

    /// Loaded into SpringBoard, it says where the widgets on the Home Screen are. The file says how.
    public static func widgets(_ runner: any CommandRunner, cache: URL) throws -> URL {
        try build("widgets", Data(PackageResources.widgets_m_txt), "m",
                  ["-dynamiclib", "-fobjc-arc"] + ["Foundation", "UIKit", "QuartzCore", "CoreGraphics"].flatMap { ["-framework", $0] }, runner, cache)
    }

    /// Runs inside the simulator: `<image in its Media folder>`.
    public static func wallpaper(_ runner: any CommandRunner, cache: URL) throws -> URL {
        let entitlements = Data(PackageResources.wallpaper_plist_txt)
        let file = cache.appending(path: "wallpaper-\(Fingerprint.of(entitlements).prefix(16)).plist")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try entitlements.write(to: file, options: .atomic)
        return try build("wallpaper", Data(PackageResources.wallpaper_m_txt), "m",
                         ["-fobjc-arc", "-framework", "Foundation", "-Wl,-sectcreate,__TEXT,__entitlements,\(file.path)"], runner, cache)
    }

    static func build(_ name: String, _ source: Data, _ language: String, _ flags: [String], _ runner: any CommandRunner, _ cache: URL) throws -> URL {
        let fix = "Install Xcode with the iOS platform."
        let sdk = try runner.check(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], fix: fix)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = cache.appending(path: "\(name)-\(Fingerprint.of(source + Data(sdk.utf8)).prefix(16))")
        if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let temporary = cache.appending(path: UUID().uuidString)
        let code = temporary.appendingPathExtension(language)
        defer { for file in [temporary, code] { try? FileManager.default.removeItem(at: file) } }
        try source.write(to: code)
        try runner.check(["xcrun", "clang"] + flags + ["-arch", "arm64", "-isysroot", sdk, "-mios-simulator-version-min=26.0",
                          code.path, "-o", temporary.path], timeout: 120, fix: fix)
        guard rename(temporary.path, binary.path) == 0 else {
            throw MontraError(.runFailed, "can't save the simulator helper", file: binary.path, fix: "Check the folder's permissions.")
        }
        return binary
    }
}

/// One of the Duo's screens, held naturally.
public struct DuoScreen: Sendable {
    public var angle, from, display, width, height: Int

    public init(_ pose: Config.Pose) {
        switch pose {
        case .outer: (angle, from, display, width, height) = (0, 180, 1, 1398, 2034)
        case .inner: (angle, from, display, width, height) = (180, 0, 3, 2853, 2007)
        }
    }
}
