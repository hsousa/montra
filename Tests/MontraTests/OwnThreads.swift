import Foundation
import Testing

/// Runs a suite's tests on threads of their own instead of Swift's pool, which has one for each core. For tests that write
/// video: `AVAssetWriter` needs a thread of the pool to finish, so when tests waiting for it hold them all, none ends (#95).
struct OwnThreads: SuiteTrait, TestTrait, TestScoping {
    private final class Threads: TaskExecutor {
        private let queue = OperationQueue()
        init() { queue.maxConcurrentOperationCount = ProcessInfo.processInfo.activeProcessorCount }
        func enqueue(_ job: consuming ExecutorJob) {
            let job = UnownedJob(job)
            queue.addOperation { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
        }
    }
    private static let threads = Threads()

    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await withTaskExecutorPreference(Self.threads) { try await function() }
    }
}

extension Trait where Self == OwnThreads {
    static var ownThreads: Self { Self() }
}

/// Whether this runs on a thread of Swift's pool.
private var isInPool: Bool { String(cString: __dispatch_queue_get_label(nil)).hasSuffix(".cooperative") }

@Suite struct OwnThreadsTests {
    @Test func aTestIsInThePool() { #expect(isInPool) }
    @Test(.ownThreads) func unlessItAsksForThreads() { #expect(!isInPool) }
    @Suite(.ownThreads) struct Inside {
        @Test(arguments: [1, 2]) func orItsSuiteDoes(_: Int) { #expect(!isInPool) }
    }
}
