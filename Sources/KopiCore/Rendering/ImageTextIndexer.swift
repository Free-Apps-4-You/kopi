import Foundation

/// Reads the text in stored images, one after another and out of the way, so they can be
/// found by it.
public actor ImageTextIndexer {
    public typealias Recognizer = @Sendable (URL) async throws -> String

    private let store: HistoryStore
    private let recognize: Recognizer
    private let pause: Duration
    /// Whether now is a good moment: not in Low Power Mode, nor while the Mac runs hot.
    private let mayWork: @Sendable () -> Bool
    private var isEnabled = false
    private var work: Task<Void, Never>?

    public init(
        store: HistoryStore,
        pause: Duration = .milliseconds(500),
        mayWork: @escaping @Sendable () -> Bool = {
            let process = ProcessInfo.processInfo
            return !process.isLowPowerModeEnabled && process.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        },
        recognize: @escaping Recognizer = { try await ImageTextRecognizer.text(inImageAt: $0, priority: .utility) }
    ) {
        self.store = store
        self.pause = pause
        self.mayWork = mayWork
        self.recognize = recognize
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled { wake() } else { work?.cancel() }
    }

    /// Looks for images to read. Called after a copy, and now and then for what was put off.
    public func wake() {
        guard isEnabled, work == nil else { return }
        work = Task { await run() }
    }

    /// Returns once there is nothing left to do for now.
    public func waitUntilIdle() async { await work?.value }

    private func run() async {
        defer { work = nil }
        while isEnabled, !Task.isCancelled, mayWork(), let image = try? await store.nextUnreadImage() {
            // Marked as read before it is looked at. Should an image ever bring the
            // recognition down, it does not do so again at every launch.
            guard (try? await store.setRecognizedText("", for: image.itemID)) != nil else { return }
            if let text = try? await recognize(image.fileURL), !text.isEmpty, isEnabled {
                try? await store.setRecognizedText(text, for: image.itemID)
            }
            try? await Task.sleep(for: pause)
        }
    }
}
