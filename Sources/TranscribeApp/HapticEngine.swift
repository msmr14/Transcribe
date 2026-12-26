import AppKit
import Foundation

@MainActor
final class HapticEngine: ObservableObject {
    static let shared = HapticEngine()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "hapticFeedbackEnabled")
        }
    }

    private let performer = NSHapticFeedbackManager.defaultPerformer
    private var lastHoverTime: CFTimeInterval = 0
    private var sequenceTask: Task<Void, Never>?

    private init() {
        if UserDefaults.standard.object(forKey: "hapticFeedbackEnabled") == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: "hapticFeedbackEnabled")
        }
    }

    func dropHoverEnter() {
        let now = CACurrentMediaTime()
        guard now - lastHoverTime >= 0.15 else { return }
        lastHoverTime = now
        perform(.alignment)
    }

    func dropAccepted() {
        perform(.alignment)
    }

    func recordStart() {
        perform(.levelChange)
    }

    func recordStop() {
        perform(.alignment)
    }

    func transcriptionSuccess() {
        performSequence([(.levelChange, 0), (.alignment, 65)])
    }

    func copied() {
        perform(.alignment)
    }

    func saved() {
        perform(.alignment)
    }

    func stepDetent() {
        perform(.levelChange)
    }

    func summon() {
        perform(.alignment)
    }

    func error() {
        performSequence([(.levelChange, 0), (.levelChange, 70)])
    }

    private func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard isEnabled else { return }
        performer.perform(pattern, performanceTime: .now)
    }

    private func performSequence(_ steps: [(NSHapticFeedbackManager.FeedbackPattern, UInt64)]) {
        guard isEnabled else { return }
        sequenceTask?.cancel()
        sequenceTask = Task { @MainActor [weak self] in
            for (pattern, delayMs) in steps {
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                guard !Task.isCancelled, let self, self.isEnabled else { return }
                self.performer.perform(pattern, performanceTime: .now)
            }
        }
    }
}
