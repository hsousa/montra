import Foundation
import MontraCore

/// Folds an iPhone Duo simulator. EXPERIMENTAL: a helper inside the simulator sends the event Xcode's hinge slider
/// sends, which is undocumented. Nothing outside this file knows how it works.
public struct DuoPose: Sendable {
    public var angle, from, display, width, height: Int

    public init(_ pose: Config.Pose) {
        switch pose {
        case .outer: (angle, from, display, width, height) = (0, 180, 1, 1398, 2034)
        case .inner: (angle, from, display, width, height) = (180, 0, 3, 2853, 2007)
        }
    }

    /// Folds, then checks that the screen that should be live really is, by its size.
    public static func set(_ pose: Config.Pose, on udid: String, simctl: Simctl, cache: URL,
                           size: (Data) throws -> (width: Int, height: Int), attempts: Int = 10) throws {
        let target = DuoPose(pose)
        let helper = try helper(simctl.runner, cache: cache)
        try simctl.call("spawn", udid, helper.path, String(target.angle), String(target.from))
        var seen = "no image"
        for _ in 0..<attempts {
            Thread.sleep(forTimeInterval: 0.5)
            guard let shot = try? simctl.screenshot(udid, display: target.display), let got = try? size(shot) else { continue }
            if got == (target.width, target.height) { return }
            seen = "\(got.width)x\(got.height)"
        }
        throw MontraError(.runFailed, "the Duo did not fold to \(pose.rawValue): expected \(target.width)x\(target.height), got \(seen)",
                          fix: "Shut down and erase that simulator, then run it again. If it still fails, an Xcode update may have broken folding.")
    }

    /// Built once per source and SDK.
    public static func helper(_ runner: any CommandRunner, cache: URL) throws -> URL {
        let source = Data(PackageResources.duo_hinge_m_txt)
        let fix = "Install Xcode with the iOS platform."
        let sdk = try runner.check(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], fix: fix)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let binary = cache.appending(path: "duo-hinge-\(Fingerprint.of(source + Data(sdk.utf8)).prefix(16))")
        if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let temporary = cache.appending(path: UUID().uuidString)
        let code = temporary.appendingPathExtension("m")
        defer { for file in [temporary, code] { try? FileManager.default.removeItem(at: file) } }
        try source.write(to: code)
        try runner.check(["xcrun", "clang", "-fobjc-arc", "-arch", "arm64", "-isysroot", sdk, "-mios-simulator-version-min=26.0",
                          "-framework", "Foundation", code.path, "-o", temporary.path], timeout: 120, fix: fix)
        guard rename(temporary.path, binary.path) == 0 else {
            throw MontraError(.runFailed, "can't save the fold helper", file: binary.path, fix: "Check the folder's permissions.")
        }
        return binary
    }
}
