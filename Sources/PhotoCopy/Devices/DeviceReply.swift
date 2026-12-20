import Foundation
import PhotoCore

@MainActor
final class DeviceReply<Value> {
    private var callback: CheckedContinuation<Value, Error>?
    private var timer: Task<Void,Never>?

    func wait(timeout: String, start: () -> Void) async throws -> Value {
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { completion in
                callback = completion
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    self?.finish(.failure(CopyProblem(timeout)))
                }
                start()
            }
        }, onCancel: { Task { @MainActor in self.finish(.failure(CancellationError())) } })
    }

    func finish(_ result: Result<Value,Error>) {
        timer?.cancel()
        timer = nil
        let completion = callback
        callback = nil
        completion?.resume(with:result)
    }
}
