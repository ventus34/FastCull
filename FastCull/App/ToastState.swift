import Foundation
import Observation

struct ToastMessage: Equatable, Identifiable, Sendable {
    let id: UUID
    let text: String
    let isError: Bool

    init(id: UUID = UUID(), text: String, isError: Bool = false) {
        self.id = id
        self.text = text
        self.isError = isError
    }
}

@Observable
@MainActor
final class ToastState {
    private(set) var message: ToastMessage?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ text: String, isError: Bool = false) {
        dismissTask?.cancel()
        message = ToastMessage(text: text, isError: isError)
        let duration: UInt64 = isError ? 2_000_000_000 : 1_200_000_000
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            self?.message = nil
        }
    }
}
