import Foundation
import os

/// Operation queues (docs/TECH_SPEC.md §5.3): `interactive` only for the current image, `background` for
/// neighbours and pyramids, two more for thumbnails. Work runs off the main thread;
/// completions come back on the main actor unless the operation was cancelled.
public final class DecodeScheduler: Sendable {
    public enum Lane: Sendable { case interactive, background, thumbnails, largeThumbnails }

    public enum Priority: Int, Sendable {
        case veryHigh = 8, high = 4, normal = 0, low = -4, veryLow = -8

        var queuePriority: Operation.QueuePriority {
            switch self {
            case .veryHigh: .veryHigh
            case .high: .high
            case .normal: .normal
            case .low: .low
            case .veryLow: .veryLow
            }
        }
    }

    let interactive: OperationQueue
    let background: OperationQueue
    /// Thumbnails and header reads: never compete with the images being looked at.
    let thumbnails: OperationQueue
    /// Thumbnails of very large pictures (seconds each, e.g. a 500 MP PNG): one at a time, apart, so the
    /// small ones never wait behind them.
    let largeThumbnails: OperationQueue

    public init(backgroundConcurrency: Int? = nil) {
        interactive = OperationQueue()
        interactive.name = "ViVuView.decode.interactive"
        interactive.qualityOfService = .userInteractive
        interactive.maxConcurrentOperationCount = 2
        background = OperationQueue()
        background.name = "ViVuView.decode.background"
        background.qualityOfService = .userInitiated
        let cores = ProcessInfo.processInfo.activeProcessorCount
        background.maxConcurrentOperationCount = backgroundConcurrency ?? max(2, cores - 3)
        thumbnails = OperationQueue()
        thumbnails.name = "ViVuView.decode.thumbnails"
        thumbnails.qualityOfService = .utility
        thumbnails.maxConcurrentOperationCount = 2
        largeThumbnails = OperationQueue()
        largeThumbnails.name = "ViVuView.decode.largeThumbnails"
        largeThumbnails.qualityOfService = .utility
        largeThumbnails.maxConcurrentOperationCount = 1
    }

    /// Runs `work` on a lane; `completion` runs on the main actor with the result unless the ticket was cancelled.
    @discardableResult
    public func submit<T: Sendable>(_ lane: Lane, priority: Priority = .normal,
                                    work: @escaping @Sendable (_ isCancelled: @Sendable () -> Bool) throws -> T,
                                    completion: @escaping @MainActor @Sendable (Result<T, Error>) -> Void) -> DecodeTicket {
        let ticket = DecodeTicket()
        let operation = BlockOperation { [ticket] in
            let isCancelled: @Sendable () -> Bool = { ticket.isCancelled }
            if isCancelled() { return }
            let result = Result { try work(isCancelled) }
            if isCancelled() { return }
            Task { @MainActor in
                if !ticket.isCancelled { completion(result) }
            }
        }
        operation.queuePriority = priority.queuePriority
        ticket.attach(operation)
        switch lane {
        case .interactive: interactive.addOperation(operation)
        case .background: background.addOperation(operation)
        case .thumbnails: thumbnails.addOperation(operation)
        case .largeThumbnails: largeThumbnails.addOperation(operation)
        }
        return ticket
    }

    public func cancelAll() {
        interactive.cancelAllOperations()
        background.cancelAllOperations()
        thumbnails.cancelAllOperations()
        largeThumbnails.cancelAllOperations()
    }
}

/// Handle for one submitted job. Cancelling stops it before it starts, lets a running job
/// notice through `isCancelled`, and drops its completion.
public final class DecodeTicket: Sendable {
    private struct State: Sendable {
        var cancelled = false
        weak var operation: Operation?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    func attach(_ operation: Operation) { state.withLock { $0.operation = operation } }

    public var isCancelled: Bool { state.withLock { $0.cancelled } }

    public var isFinished: Bool { state.withLock { $0.operation?.isFinished ?? true } }

    public var isExecuting: Bool { state.withLock { $0.operation?.isExecuting ?? false } }

    public func cancel() {
        let op: Operation? = state.withLock {
            $0.cancelled = true
            return $0.operation
        }
        op?.cancel()
    }
}
