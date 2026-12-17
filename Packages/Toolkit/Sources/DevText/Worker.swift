import Foundation
import Observation

/// Runs work off the main thread, with a stack that is sufficient for nested input.
func onWorkerThread<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        let thread = Thread { continuation.resume(returning: work()) }
        thread.stackSize = 64 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }
}

/// Holds only the result of the newest request.
///
/// One job runs at a time. A new request waits, and replaces a different request that waits. Thus quick typing does
/// not cause a queue of work, and an old result never shows.
@MainActor @Observable
final class LatestResult<Value: Sendable> {
    /// Nil until the newest request is complete.
    private(set) var value: Value?
    private(set) var isWorking = false

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var waiting: (@Sendable () -> Value)?
    @ObservationIgnored private var isRunning = false

    /// `immediately` does the work on this thread. Use it only for small input.
    func update(immediately: Bool, _ work: @escaping @Sendable () -> Value) {
        generation += 1
        if immediately {
            waiting = nil
            isWorking = false
            value = work()
            return
        }
        waiting = work
        value = nil
        isWorking = true
        guard !isRunning else { return }
        isRunning = true
        Task { await drain() }
    }

    /// Removes the result. A job that runs now gives no result.
    func reset() {
        generation += 1
        waiting = nil
        value = nil
        isWorking = false
    }

    private func drain() async {
        while let work = waiting {
            waiting = nil
            let mine = generation
            let result = await onWorkerThread(work)
            if mine == generation {
                value = result
                isWorking = false
            }
        }
        isRunning = false
    }
}
