import Foundation
import Testing
@testable import MontraCore
@testable import MontraSimulator

/// The clock library, run on the Mac itself: the calls it replaces are the same as in a simulator.
@Suite struct ClockTests {
    private static let program = """
    #include <dispatch/dispatch.h>
    #include <errno.h>
    #include <pthread.h>
    #include <stdio.h>
    #include <string.h>
    #include <sys/time.h>
    #include <time.h>
    extern int mach_get_times(uint64_t *, uint64_t *, struct timespec *);
    static double ms(clockid_t clock) { return clock_gettime_nsec_np(clock) / 1e6; }
    int main(int count, char **words) {
        const char *kind = words[1];
        if (!strcmp(kind, "read")) {
            struct timespec a, b, c; struct timeval d;
            clock_gettime(CLOCK_REALTIME, &a); timespec_get(&b, TIME_UTC); mach_get_times(NULL, NULL, &c); gettimeofday(&d, NULL);
            printf("%ld %ld %ld %ld %ld %llu", a.tv_sec, b.tv_sec, c.tv_sec, (long)d.tv_sec, time(NULL), clock_gettime_nsec_np(CLOCK_REALTIME) / 1000000000ULL);
            return 0;
        }
        double start = ms(CLOCK_MONOTONIC);
        if (!strcmp(kind, "condition")) {
            pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER; pthread_cond_t condition = PTHREAD_COND_INITIALIZER;
            struct timeval now; gettimeofday(&now, NULL);
            int64_t end = now.tv_sec * 1000000LL + now.tv_usec + 700000;
            struct timespec deadline = {end / 1000000, end % 1000000 * 1000};
            pthread_mutex_lock(&mutex);
            while (pthread_cond_timedwait(&condition, &mutex, &deadline) != ETIMEDOUT);
        } else if (!strcmp(kind, "semaphore")) {
            dispatch_semaphore_wait(dispatch_semaphore_create(0), dispatch_walltime(NULL, 700 * NSEC_PER_MSEC));
        } else {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            dispatch_queue_t queue = !strcmp(kind, "serial") ? dispatch_queue_create("q", 0) : dispatch_get_global_queue(0, 0);
            // The second is armed by a worker thread, which gives it to the kernel another way.
            dispatch_after(dispatch_walltime(NULL, 300 * NSEC_PER_MSEC), queue, ^{
                dispatch_after(dispatch_walltime(NULL, 400 * NSEC_PER_MSEC), queue, ^{ dispatch_semaphore_signal(done); });
            });
            dispatch_semaphore_wait(done, dispatch_time(0, 6 * NSEC_PER_SEC));
        }
        printf("%.0f %.0f", ms(CLOCK_MONOTONIC) - start, ms(CLOCK_PROCESS_CPUTIME_ID));
    }
    """

    /// Reads move, and waits last as long as asked without spinning, whichever way the clock was set.
    @Test func movesTheClockAndNotTheWaits() async throws {
        let folder = scratch(), library = folder.appending(path: "clock.dylib").path, program = folder.appending(path: "probe").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SimulatorTool.clockSource.write(to: folder.appending(path: "clock.c"))
        try Self.program.write(to: folder.appending(path: "probe.c"), atomically: true, encoding: .utf8)
        let runner = ProcessRunner()
        try runner.check(["clang", "-O1", "-Wall", "-Werror", "-dynamiclib", "-o", library, folder.appending(path: "clock.c").path], fix: "")
        try runner.check(["clang", "-O1", "-o", program, folder.appending(path: "probe.c").path], fix: "")
        func run(_ clock: String, _ kind: String) throws -> [Double] {
            try runner.check(["DYLD_INSERT_LIBRARIES=\(library)", clock, program, kind], timeout: 20, fix: "").split(separator: " ").compactMap { Double($0) }
        }
        let now = Date().timeIntervalSince1970
        for (clock, expected) in [("MONTRA_SYSTEM_CLOCK=-5000000", now - 5_000_000), ("MONTRA_CLOCK=1000000000", 1_000_000_000), ("MONTRA_CLOCK=+0", now)] {
            let read = try run(clock, "read")
            #expect(read.count == 6)
            #expect(read.allSatisfy { abs($0 - expected) < 10 }, "\(clock): \(read)")
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for clock in ["MONTRA_SYSTEM_CLOCK=-5000000", "MONTRA_SYSTEM_CLOCK=+5000000", "MONTRA_CLOCK=1000000000"] {
                for kind in ["condition", "semaphore", "global", "serial"] {
                    group.addTask {
                        let took = try run(clock, kind)
                        #expect(took[0] > 650 && took[0] < 4000, "\(kind) with \(clock) took \(took[0]) ms")
                        #expect(took[1] < 100, "\(kind) with \(clock) used \(took[1]) ms of CPU")
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    /// Two simulators asking for the same table get one each. Its name here is too long to be opened unless it is replaced.
    @Test func givesEachSimulatorItsOwnAttentionTable() throws {
        let folder = scratch(), library = folder.appending(path: "attention.dylib").path, program = folder.appending(path: "probe").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SimulatorTool.attentionSource.write(to: folder.appending(path: "attention.c"))
        try """
        #include <fcntl.h>
        #include <stdio.h>
        #include <sys/mman.h>
        int main(int count, char **arguments) {
            const char *name = "com.apple.AttentionAwareness.test";
            if (count > 1) return shm_unlink(name) != 0;
            printf("%s", shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600) >= 0 ? "new" : "no");
        }
        """.write(to: folder.appending(path: "probe.c"), atomically: true, encoding: .utf8)
        let runner = ProcessRunner()
        try runner.check(["clang", "-Wall", "-Werror", "-dynamiclib", "-o", library, folder.appending(path: "attention.c").path], fix: "")
        try runner.check(["clang", "-o", program, folder.appending(path: "probe.c").path], fix: "")
        let ids = [UUID().uuidString, UUID().uuidString]
        func run(_ id: String, _ more: [String] = []) throws -> String {
            try runner.check(["DYLD_INSERT_LIBRARIES=\(library)", "SIMULATOR_UDID=\(id)", program] + more, timeout: 20, fix: "")
        }
        defer { for id in ids { _ = try? run(id, ["unlink"]) } }
        #expect(try ids.map { try run($0) } == ["new", "new"])
        #expect(try run(ids[0]) == "no")

        // And it loads the recorder where it is asked to, only there.
        let recorder = folder.appending(path: "recorder.dylib").path
        try "#include <unistd.h>\n__attribute__((constructor)) static void load(void) { write(1, \"loaded \", 7); }".write(to: folder.appending(path: "recorder.c"), atomically: true, encoding: .utf8)
        try runner.check(["clang", "-dynamiclib", "-o", recorder, folder.appending(path: "recorder.c").path], fix: "")
        #expect(try runner.check(["DYLD_INSERT_LIBRARIES=\(library)", "MONTRA_LOAD=\(recorder)", "SIMULATOR_UDID=\(ids[0])", program], fix: "") == "loaded no")
    }
}
