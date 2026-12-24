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
    public func listenToSignals() {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            // A handler that does nothing, not SIG_IGN: child processes would inherit that.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [self] in
                if requested { _exit(128 + number) }
                request()
                progress("stopping: putting the simulators back. Once more quits at once and leaves them as they are.")
            }
            source.resume()
            lock.withLock { sources.append(source) }
        }
    }
}
