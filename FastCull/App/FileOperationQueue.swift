import Foundation
import Observation

@Observable
@MainActor
final class FileOperationQueue {
    let operations: FileOperations
    private(set) var isTerminating = false

    init(operations: FileOperations) {
        self.operations = operations
    }

    func prepareToTerminate(onReady: @escaping @MainActor @Sendable () -> Void) {
        guard !isTerminating else { return }
        isTerminating = true
        operations.enqueue {
            await Self.onMainRunLoop(onReady)
        }
    }

    nonisolated static func onMainRunLoop<Value: Sendable>(
        _ action: @escaping @MainActor @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { completion in
            // AppKit runs the modal-panel loop while it waits for the termination reply.
            RunLoop.main.perform(inModes: [.default, .modalPanel]) {
                completion.resume(returning: MainActor.assumeIsolated(action))
            }
        }
    }
}
