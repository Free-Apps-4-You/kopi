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
    /// Something was added, or reading was switched on again, while an image was being read.
    private var looksAgain = false
    private var knowsLastRun = false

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

    /// Switching it off lets the image that is being read come to its end, which the system's
    /// recognition cannot be kept from, and forgets the result.
    public func setEnabled(_ enabled: Bool) async {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if enabled { wake() } else { try? await store.setImageBeingRead(nil) }
    }

    /// Looks for images to read. Called after a copy, and now and then for what was put off.
    public func wake() {
        guard isEnabled else { return }
        guard work == nil else {
            looksAgain = true
            return
        }
        work = Task { await run() }
    }

    /// Returns once there is nothing left to do for now.
    public func waitUntilIdle() async { while let work { await work.value } }

    private func run() async {
        defer { work = nil }
        repeat {
            looksAgain = false
            await skipImageOfLastRun()
            while isEnabled, mayWork(), let image = try? await store.nextUnreadImage() {
                // Remembered while it is looked at. Should an image ever bring the recognition down,
                // it is passed over at the next launch. An ordinary quit does not count against it.
                guard (try? await store.setImageBeingRead(image.itemID)) != nil else { return }
                let text = try? await recognize(image.fileURL)
                // Switched off meanwhile: the image is read when it is switched on again.
                guard isEnabled else { break }
                guard (try? await store.setRecognizedText(text ?? "", for: image.itemID)) != nil else { return }
                try? await store.setImageBeingRead(nil)
                try? await Task.sleep(for: pause)
            }
        } while looksAgain && isEnabled
    }

    private func skipImageOfLastRun() async {
        guard !knowsLastRun else { return }
        knowsLastRun = true
        guard let image = (try? await store.imageBeingRead()) ?? nil else { return }
        try? await store.setRecognizedText("", for: image)
        try? await store.setImageBeingRead(nil)
    }
}
