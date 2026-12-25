import Foundation

/// A request to end a run early. The run still puts everything back.
public final class Stop: @unchecked Sendable {
    public static let error = MontraError(.runFailed, "stopped", fix: "Run it again.")

    private let lock = NSLock()
    private var isRequested = false
    private var sources: [any DispatchSourceSignal] = []

    public init() {}
    public var requested: Bool { lock.withLock { isRequested } }
    public func request() { lock.withLock { isRequested = true } }
    public func check() throws { if requested { throw Self.error } }

    /// Turns the first Ctrl-C (or SIGTERM, or a closed terminal) into a request. The second one quits at once.
    public func listenToSignals(_ stopping: String) {
        // Its own queue: on a busy Mac the shared ones can wait a long time for a thread.
        let queue = DispatchQueue(label: "montra.stop", qos: .userInitiated)
        for number in [SIGINT, SIGTERM, SIGHUP] {
            // A handler that does nothing, not SIG_IGN: child processes would inherit that.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { [self] in
                if requested { _exit(128 + number) }
                request()
                progress("stopping: \(stopping)")
            }
            source.resume()
            lock.withLock { sources.append(source) }
        }
    }
}
