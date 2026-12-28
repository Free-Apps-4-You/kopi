import Foundation

/// Failures of the capture service itself.
public enum ClipboardServiceError: Error, Sendable, Equatable {
    /// The card has no content Kopi can place on the pasteboard.
    case nothingToWrite(ClipboardItemID)
    /// The files of the card were moved or deleted, and Kopi holds no copy of them.
    case originalMissing(ClipboardItemID)
    /// The clipboard kept changing while it was being read, so nothing was stored.
    case clipboardChanged
    /// The application that made the copy marked it as confidential or temporary.
    case confidentialContent
    /// Something else was copied after this had been asked for, and stays on the clipboard.
    case superseded
}

/// The moment somebody asked for a copy. One that takes long, because a note or the text in a picture
/// has to be read first, must not replace what was copied after that.
public struct CopyRequest: Sendable, Hashable {
    let number: Int
    let changeCount: Int
}

/// What putting a stored card on the pasteboard came to.
public struct CardCopy: Sendable, Hashable {
    public let state: OwnCopyState
    /// Files that are on the pasteboard now; zero for every other kind of card.
    public let copiedFileCount: Int
    /// Files of the card that are gone, and of which Kopi holds no copy.
    public let missingFileNames: [String]
    /// Cards that were copied together.
    public let cardCount: Int

    public init(state: OwnCopyState, copiedFileCount: Int = 0, missingFileNames: [String] = [], cardCount: Int = 1) {
        self.state = state
        self.copiedFileCount = copiedFileCount
        self.missingFileNames = missingFileNames
        self.cardCount = cardCount
    }

    public var isComplete: Bool { missingFileNames.isEmpty }

    /// Says what was copied, and names what could not be.
    public var message: String {
        guard let first = missingFileNames.first else { return cardCount > 1 ? "Copied \(cardCount) cards together" : "Copied to clipboard" }
        let total = copiedFileCount + missingFileNames.count
        let missing = missingFileNames.count == 1 ? "“\(first)” was" : "\(missingFileNames.count) were"
        return "Copied \(copiedFileCount) of \(total) files. \(missing) moved or deleted"
    }
}

/// Observes the pasteboard, prepares captures and stores them.
///
/// The service is the serialized worker the design calls for: pasteboard reads,
/// content preparation and database writes all happen on this actor, and only the
/// published ``ClipboardCaptureStatus`` is main-actor. Reading is driven by
/// `changeCount`, so content is read only after the counter moves; polling runs every
/// ``defaultPollInterval`` while capture is running.
///
/// Clipboard contents are never logged. An outcome describes what happened to a
/// change, not what the change contained.
public actor ClipboardService {
    /// Poll interval of the design: checking a counter four times a second is cheap,
    /// and a copied item is visible well inside the 750 ms budget.
    public static let defaultPollInterval = Duration.milliseconds(250)

    private let store: HistoryStore
    private let pasteboard: any PasteboardAccessing
    private let processor: CaptureProcessor
    private let ticker: any CaptureTicking
    private let lifecycle: any PasteboardLifecycleObserving
    private let frontmostApp: any FrontmostAppProviding
    private let status: ClipboardCaptureStatus?
    private let pollInterval: Duration
    private var excludedApplications: ExcludedApplications
    private var skipsConfidentialCopies = true
    private var rules = CaptureRules()
    /// The generation Kopi wrote itself. Set in the same step as the write, so no tick
    /// can run in between and mistake the write for a copy made elsewhere.
    private var ownCopy: OwnCopyState?
    /// Copies asked for so far, and which of them was written last.
    private var requestCount = 0
    private var lastWrite = (changeCount: -1, number: 0)
    /// Frontmost application at the previous tick, kept only while apps are excluded.
    private var previousFrontmostApp: SourceAppInfo?
    /// Which apps were in front when a new generation was first noticed.
    private struct Sighting {
        let changeCount: Int
        let app: SourceAppInfo?
        /// At the look before.
        let earlierApp: SourceAppInfo?
    }
    private var sighting: Sighting?
    /// A generation that was still being written when it was looked at, and how often that was.
    private var unfinished: (changeCount: Int, looks: Int)?
    /// Looks after which a generation is taken as it is: three seconds. An application may well
    /// leave the pasteboard empty.
    private static let patience = 12

    /// The generation of a password Kopi copied, until it is cleared.
    private var confidentialChangeCount: Int?
    private var confidentialTask: Task<Void, Never>?

    private var isStarted = false
    private var isCaptureDisabled = false
    private var isSuspended = false
    private var block: ClipboardCaptureBlock?
    private var rememberedChangeCount: Int?
    /// The generation that was current when a pause ended. Kept apart from the remembered
    /// one, which a tick that began before the pause may still set to an older value.
    private var skippedChangeCount: Int?
    private var launchImportChangeCount: Int?
    private var tickHandle: (any CaptureTickHandle)?
    private var lifecycleObservation: (any PasteboardLifecycleObservation)?

    /// Where the loop is. Mirrored to ``ClipboardCaptureStatus`` when one is supplied.
    public private(set) var state: ClipboardCaptureState = .idle
    /// Incremented every time ``state`` changes.
    public private(set) var revision = 0
    /// The most recent tick's outcome.
    public private(set) var lastOutcome: ClipboardCaptureOutcome?

    /// The pasteboard generation already accounted for, or `nil` before the first start.
    public var lastObservedChangeCount: Int? { rememberedChangeCount }

    public init(
        store: HistoryStore,
        pasteboard: any PasteboardAccessing,
        processor: CaptureProcessor,
        lifecycle: any PasteboardLifecycleObserving,
        frontmostApp: any FrontmostAppProviding,
        ticker: any CaptureTicking = TaskCaptureTicker(),
        status: ClipboardCaptureStatus? = nil,
        excludedApplications: ExcludedApplications = ExcludedApplications(),
        pollInterval: Duration = ClipboardService.defaultPollInterval
    ) {
        self.store = store
        self.pasteboard = pasteboard
        self.processor = processor
        self.lifecycle = lifecycle
        self.frontmostApp = frontmostApp
        self.ticker = ticker
        self.status = status
        self.excludedApplications = excludedApplications
        self.pollInterval = pollInterval
    }

    // MARK: - Lifecycle

    /// Starts observing.
    ///
    /// The current clipboard generation becomes the starting point, so whatever was
    /// already on the pasteboard is skipped, unless the user explicitly opted in.
    public func start(captureExistingClipboard: Bool = false) async {
        guard !isStarted else { return }
        isStarted = true
        // A generation recorded by an earlier run can match a counter that restarted
        // with the login session, which would let an external copy through unnoticed.
        // Everything already on the pasteboard is covered by the starting generation.
        try? await store.clearOwnCopy()
        let initialChangeCount = pasteboard.changeCount
        launchImportChangeCount = captureExistingClipboard ? initialChangeCount : nil
        rememberedChangeCount = captureExistingClipboard ? nil : initialChangeCount
        lifecycleObservation = await lifecycle.observe { [weak self] event in
            await self?.handle(event)
        }
        await scheduleTicker()
        await publish()
    }

    /// Stops observing and cancels the scheduled tick.
    public func stop() async {
        clearConfidentialCopy()
        guard isStarted else { return }
        isStarted = false
        lifecycleObservation?.cancel()
        lifecycleObservation = nil
        cancelTicker()
        await publish()
    }

    /// Turns capture off or on, from the Pause capture setting.
    ///
    /// Nothing is read or stored while capture is off. What is on the clipboard when it is
    /// switched back on was copied while the user did not want copies saved, so it is left
    /// alone; saving starts with the next copy.
    public func setCapturePaused(_ isPaused: Bool) async {
        guard isCaptureDisabled != isPaused else { return }
        isCaptureDisabled = isPaused
        if isPaused {
            cancelTicker()
        } else {
            skippedChangeCount = pasteboard.changeCount
            previousFrontmostApp = nil
            await scheduleTicker()
        }
        await publish()
    }

    public var isCapturePaused: Bool { isCaptureDisabled }

    /// Replaces the applications Kopi must not capture from.
    public func setExcludedApplications(_ excluded: ExcludedApplications) {
        excludedApplications = excluded
        if excluded.isEmpty { previousFrontmostApp = nil }
    }

    /// Whether copies marked as passwords or as temporary content are left alone.
    public func setSkipsConfidentialCopies(_ skips: Bool) {
        skipsConfidentialCopies = skips
    }

    /// What a copy must not contain to be saved by itself. Something the user adds on purpose is
    /// not held against these rules.
    public func setRules(_ rules: CaptureRules) { self.rules = rules }

    /// Clears a denied-access block — after the user allowed Kopi in System Settings —
    /// and resumes reading.
    public func clearAccessBlock() async {
        guard block != nil else { return }
        block = nil
        await scheduleTicker()
        await publish()
    }

    /// System sleep and wake. Observation stops before the Mac sleeps and resumes
    /// after it wakes.
    public func handle(_ event: PasteboardLifecycleEvent) async {
        switch event {
        case .willSleep:
            guard !isSuspended else { return }
            isSuspended = true
            cancelTicker()
        case .didWake:
            guard isSuspended else { return }
            isSuspended = false
            await scheduleTicker()
        }
        await publish()
    }

    // MARK: - Polling

    /// One polling tick.
    ///
    /// The loop calls this every ``pollInterval``; tests call it directly, so capture
    /// behaviour is checked without a clock.
    @discardableResult
    public func tick(now: Date = Date()) async -> ClipboardCaptureOutcome {
        let outcome = await performTick(now: now)
        lastOutcome = outcome
        await publish()
        switch outcome {
        case .captured(_, let result):
            await publishCapture(result.summary, at: now)
            await status?.applyFailure(nil)
        case .failed(_, let reason):
            await status?.applyFailure(reason)
        default:
            break
        }
        return outcome
    }

    private func performTick(now: Date) async -> ClipboardCaptureOutcome {
        guard isStarted else { return .idle }
        if let block { return .blocked(block) }
        if isSuspended { return .paused(.systemSleep) }
        if isCaptureDisabled { return .paused(.captureDisabled) }

        let changeCount = pasteboard.changeCount
        // Every tick looks at it, also those that find nothing new: otherwise an excluded app that
        // was in front some time ago would still be taken for the source of the next copy.
        let earlierApp = previousFrontmostApp
        if !excludedApplications.isEmpty { previousFrontmostApp = frontmostApp.frontmostApp() }
        guard changeCount != rememberedChangeCount, changeCount != skippedChangeCount else { return .unchanged(changeCount: changeCount) }
        // It can take several looks until a copy is complete, and somebody may be in another app by
        // then. The copy comes from one that was in front when it was first noticed, or just before.
        if sighting?.changeCount != changeCount {
            // A pre-launch copy has no trustworthy source. Never attribute it to the
            // app that happens to be frontmost when Kopi starts.
            let app = launchImportChangeCount == changeCount ? nil
                : frontmostApp.knownSource(of: changeCount) ?? previousFrontmostApp ?? frontmostApp.frontmostApp()
            sighting = Sighting(changeCount: changeCount, app: app, earlierApp: earlierApp)
        }

        if let ownCopy, ownCopy.changeCount == changeCount {
            rememberedChangeCount = changeCount
            return .ownCopy(itemID: ownCopy.itemID, changeCount: changeCount)
        }

        // Copying means clearing the pasteboard and then filling it, and a large picture takes a
        // while. Whoever looks in between finds nothing, and must not take that for the copy.
        if pasteboard.isEmpty, isStillBeingWritten(changeCount) { return .rejectedSnapshot(changeCount: changeCount) }

        let sourceApp: SourceAppInfo?
        if pasteboard.isFromAnotherDevice {
            sourceApp = .anotherDevice
        } else {
            sourceApp = sighting?.app
            // The copy happened at some point since the previous tick, so an excluded app that
            // was in front then may be where it came from.
            guard !excludedApplications.excludes(sourceApp), !excludedApplications.excludes(sighting?.earlierApp) else {
                rememberedChangeCount = changeCount
                return .excludedApp(changeCount: changeCount)
            }
        }
        if skipsConfidentialCopies, pasteboard.isConfidential {
            rememberedChangeCount = changeCount
            return .confidential(changeCount: changeCount)
        }

        let offered = pasteboard.offeredTypes
        let snapshot: PasteboardSnapshot
        do {
            snapshot = try pasteboard.readSnapshot()
        } catch PasteboardAccessError.accessDenied {
            return await blockAccess()
        } catch {
            return .failed(changeCount: changeCount, reason: Self.describe(error))
        }

        // The checks above looked at one generation. Newer content has to pass them too.
        let settled = pasteboard.changeCount
        guard snapshot.changeCount == changeCount, settled == changeCount else { return .rejectedSnapshot(changeCount: settled) }
        // The flavours of a copy may arrive one after another, and so may the mark on a password.
        if skipsConfidentialCopies, pasteboard.isConfidential {
            rememberedChangeCount = changeCount
            return .confidential(changeCount: changeCount)
        }
        if pasteboard.offeredTypes != offered, isStillBeingWritten(changeCount) { return .rejectedSnapshot(changeCount: changeCount) }

        // From here on the snapshot is a complete copy. It is kept even when the user copies
        // something else meanwhile, which the next tick picks up.
        let insertion: ClipboardItemInsertion
        do {
            insertion = try await processor.insertion(
                from: snapshot,
                sourceApp: sourceApp,
                origin: .external(changeCount: snapshot.changeCount),
                capturedAt: now
            )
        } catch CaptureProcessorError.unsupportedContent {
            rememberedChangeCount = snapshot.changeCount
            return .unsupported(changeCount: snapshot.changeCount)
        } catch {
            rememberedChangeCount = snapshot.changeCount
            return .failed(changeCount: snapshot.changeCount, reason: Self.describe(error))
        }

        // A link may have a harmless title, and a file says what it is by its name.
        if ([insertion.text, insertion.url?.absoluteString] + insertion.fileReferences.map(\.displayName)).contains(where: rules.excludes) {
            rememberedChangeCount = snapshot.changeCount
            await store.discard(insertion)
            return .ruledOut(changeCount: snapshot.changeCount)
        }

        rememberedChangeCount = changeCount
        // The last look before anything is stored for good.
        if skipsConfidentialCopies, pasteboard.changeCount == changeCount, pasteboard.isConfidential {
            await store.discard(insertion)
            return .confidential(changeCount: changeCount)
        }
        do {
            await storeFurtherPictures(of: snapshot, besides: insertion)
            return .captured(insertion, try await store.insert(insertion))
        } catch {
            return .failed(changeCount: changeCount, reason: Self.describe(error))
        }
    }

    private func isStillBeingWritten(_ changeCount: Int) -> Bool {
        let looks = unfinished?.changeCount == changeCount ? (unfinished?.looks ?? 0) + 1 : 1
        unfinished = (changeCount, looks)
        return looks <= Self.patience
    }

    /// Several pictures copied at once become a card each. The last goes in first, so that they
    /// stand in the history in the order they were copied in.
    private func storeFurtherPictures(of snapshot: PasteboardSnapshot, besides first: ClipboardItemInsertion) async {
        guard first.kind == .image, snapshot.items.count > 1 else { return }
        let pictures = snapshot.items.filter { CaptureProcessor.imageFlavour(in: PasteboardSnapshot(changeCount: 0, items: [$0])) != nil }
        for item in pictures.dropFirst().reversed() {
            guard let insertion = try? await processor.insertion(from: PasteboardSnapshot(changeCount: snapshot.changeCount, items: [item]),
                                                                 sourceApp: first.sourceApp, origin: first.origin, capturedAt: first.capturedAt) else { continue }
            _ = try? await store.insert(insertion)
        }
    }

    private func blockAccess() async -> ClipboardCaptureOutcome {
        block = .pasteboardAccessDenied
        cancelTicker()
        await publish()
        return .blocked(.pasteboardAccessDenied)
    }

    private func scheduleTicker() async {
        guard isStarted, !isSuspended, !isCaptureDisabled, block == nil, tickHandle == nil else { return }
        tickHandle = await ticker.schedule(every: pollInterval) { [weak self] in
            await self?.tick()
        }
    }

    private func cancelTicker() {
        tickHandle?.cancel()
        tickHandle = nil
    }

    private func publish() async {
        let resolved = resolvedState()
        guard resolved != state else { return }
        state = resolved
        revision += 1
        if let status {
            await status.apply(resolved, revision: revision)
        }
    }

    private func publishCapture(_ summary: ClipboardItemSummary, at timestamp: Date) async {
        guard let status else { return }
        await status.applyCapture(ClipboardCaptureSignal(summary: summary, timestamp: timestamp))
    }

    private func resolvedState() -> ClipboardCaptureState {
        guard isStarted else { return .idle }
        if let block { return .blocked(block) }
        if isSuspended { return .paused(.systemSleep) }
        if isCaptureDisabled { return .paused(.captureDisabled) }
        return .running
    }

    // MARK: - Copying a stored card

    /// Puts a stored card on the pasteboard as Kopi's own copy.
    ///
    /// The generation produced by the write is recorded, so the loop recognises it as
    /// ``ClipboardCaptureOutcome/ownCopy(itemID:changeCount:)`` instead of storing the
    /// card twice, while the next external copy still carries a different generation
    /// and is captured as usual.
    @discardableResult
    public func copyToPasteboard(_ itemID: ClipboardItemID) async throws -> OwnCopyState {
        try await copyCard(itemID).state
    }

    /// Puts a stored card on the pasteboard and reports what of it could be copied, so a
    /// file that is gone is never passed over in silence.
    @discardableResult
    public func copyCard(_ itemID: ClipboardItemID) async throws -> CardCopy {
        let asked = copyRequest()
        let content = try await writableContent(of: itemID)
        // Another card was chosen while a large picture was being read.
        try Task.checkCancellation()
        let state = try await write(content.request, itemID: itemID, asked: asked)
        return CardCopy(state: state, copiedFileCount: content.fileCount, missingFileNames: content.missing)
    }

    /// Puts several cards on the pasteboard as one copy, in the order given.
    ///
    /// Cards that all have text become one text, a line break between them. Files and pictures
    /// stay what they are, each as an item of its own.
    @discardableResult
    public func copyCards(_ itemIDs: [ClipboardItemID], separator: String = "\n") async throws -> CardCopy {
        guard let first = itemIDs.first else { throw ClipboardServiceError.nothingToWrite(ClipboardItemID()) }
        guard itemIDs.count > 1 else { return try await copyCard(first) }
        let asked = copyRequest()
        if let text = try await combinedText(of: itemIDs, separator: separator) {
            return CardCopy(state: try await write(Self.plainTextRequest(text), asked: asked), cardCount: itemIDs.count)
        }
        var items: [PasteboardItemSnapshot] = []
        var missing: [String] = []
        var fileCount = 0
        for itemID in itemIDs {
            do {
                let content = try await writableContent(of: itemID)
                items += content.request.items
                missing += content.missing
                fileCount += content.fileCount
            } catch ClipboardServiceError.originalMissing {
                missing += try await store.summary(for: itemID)?.fileNames ?? []
            }
        }
        guard !items.isEmpty else { throw ClipboardServiceError.originalMissing(first) }
        return CardCopy(state: try await write(PasteboardWriteRequest(items: items), asked: asked), copiedFileCount: fileCount,
                        missingFileNames: missing, cardCount: itemIDs.count)
    }

    /// The texts of cards that are nothing but text, joined, or `nil` when one is not.
    public func combinedText(of itemIDs: [ClipboardItemID], separator: String = "\n") async throws -> String? {
        var texts: [String] = []
        for itemID in itemIDs {
            guard let detail = try await store.detail(for: itemID) else { throw HistoryStoreError.itemNotFound(itemID) }
            guard detail.summary.kind != .files, let text = detail.pasteableText else { return nil }
            texts.append(text)
        }
        return texts.joined(separator: separator)
    }

    /// The text on the pasteboard now, for a template that asks for it. A confidential copy
    /// is not handed out.
    public func currentText() async -> String? {
        guard let snapshot = try? await readSnapshotForUser() else { return nil }
        return CaptureProcessor.text(in: snapshot)
    }

    /// Puts only the text of a stored card on the pasteboard, without its formatting.
    @discardableResult
    public func copyPlainTextToPasteboard(of itemID: ClipboardItemID, transform: TextTransform? = nil) async throws -> OwnCopyState {
        let asked = copyRequest()
        guard let detail = try await store.detail(for: itemID) else {
            throw HistoryStoreError.itemNotFound(itemID)
        }
        guard let text = detail.pasteableText else { throw ClipboardServiceError.nothingToWrite(itemID) }
        let result = try transform.map { try $0.apply(to: text) } ?? text
        return try await write(Self.plainTextRequest(result), itemID: itemID, asked: asked)
    }

    /// Leaves only the text of what is on the pasteboard now, and reports whether there was any.
    /// Copied files become their paths.
    ///
    /// A copy marked as confidential is not touched, whatever the settings say: writing it again
    /// would take the mark off.
    public func removeFormatting() async throws -> Bool {
        guard !pasteboard.isConfidential else { throw ClipboardServiceError.confidentialContent }
        let asked = copyRequest()
        let snapshot = try await readSnapshotForUser()
        let paths = CaptureProcessor.fileURLs(in: snapshot).map(\.path)
        guard let text = paths.isEmpty ? CaptureProcessor.text(in: snapshot) : paths.joined(separator: "\n") else { return false }
        _ = try await write(Self.plainTextRequest(text), asked: asked)
        return true
    }

    /// Puts plain text on the pasteboard as Kopi's own copy.
    ///
    /// Used for text that does not come from a stored card, such as copying a note
    /// body. The generation is recorded so the capture loop does not turn Kopi's own
    /// write into a card, while the next external copy still is captured.
    @discardableResult
    public func copyPlainTextToPasteboard(_ text: String, asked: CopyRequest? = nil) async throws -> OwnCopyState {
        try await write(Self.plainTextRequest(text), asked: asked)
    }

    /// How long a copied password stays on the clipboard.
    public static let confidentialLifetime = Duration.seconds(45)

    /// Puts a password on the pasteboard, marked so that other clipboard managers leave it
    /// alone, and takes it off again after a while unless something else was copied.
    @discardableResult
    public func copyConfidentialToPasteboard(
        _ text: String,
        clearsAfter lifetime: Duration = ClipboardService.confidentialLifetime
    ) async throws -> OwnCopyState {
        let state = try await write(PasteboardWriteRequest(flavours: [
            PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: text),
            PasteboardFlavour(type: ConfidentialPasteboardMarker.concealed, data: Data())
        ]))
        confidentialChangeCount = state.changeCount
        confidentialTask?.cancel()
        confidentialTask = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            await self?.clearConfidentialCopy()
        }
        return state
    }

    /// Takes a copied password off the pasteboard if it is still there. Also done on quit,
    /// after which nothing could clear it any more.
    public func clearConfidentialCopy() {
        confidentialTask?.cancel()
        confidentialTask = nil
        guard let copied = confidentialChangeCount else { return }
        confidentialChangeCount = nil
        guard pasteboard.changeCount == copied else { return }
        let cleared = pasteboard.clear()
        ownCopy = OwnCopyState(itemID: ClipboardItemID(), changeCount: cleared)
        // Nobody asked for that, so it stands in the way of no copy.
        lastWrite = (cleared, 0)
    }

    /// Copies picture data without capturing our own write as a new card.
    @discardableResult
    public func copyImageToPasteboard(_ data: Data, kind: ClipboardRepresentationKind, asked: CopyRequest? = nil) async throws -> OwnCopyState {
        try await write(PasteboardWriteRequest(flavours: [PasteboardFlavour(type: kind.pasteboardType, data: data)]), asked: asked)
    }

    /// Copies formatted external content without capturing our own write as a new card.
    @discardableResult
    public func copyRichTextToPasteboard(_ document: RichTextDocument, asked: CopyRequest? = nil) async throws -> OwnCopyState {
        try await write(PasteboardWriteRequest(flavours: [
            PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: document.plainText),
            PasteboardFlavour(type: ClipboardRepresentationKind.html.pasteboardType, string: document.html()),
            PasteboardFlavour(type: ClipboardRepresentationKind.rtf.pasteboardType, data: document.rtf())
        ]), asked: asked)
    }

    /// Taken when a copy is asked for that has something to do before it can be written.
    public func copyRequest() -> CopyRequest {
        requestCount += 1
        return CopyRequest(number: requestCount, changeCount: pasteboard.changeCount)
    }

    /// Whether something was copied since, here or in any other application. A copy that had been asked
    /// for earlier, and only took longer, does not count.
    private func isOutdated(_ request: CopyRequest) -> Bool {
        let current = pasteboard.changeCount
        return current != request.changeCount && !(current == lastWrite.changeCount && lastWrite.number < request.number)
    }

    /// The one place Kopi writes to the pasteboard. The generation is remembered before
    /// anything is awaited; storing it is bookkeeping, and a copy that already reached
    /// the pasteboard is not reported as failed because of it.
    ///
    /// - Parameter asked: When the copy was asked for, unless it is written right away.
    private func write(_ request: PasteboardWriteRequest, itemID: ClipboardItemID = ClipboardItemID(), asked: CopyRequest? = nil) async throws -> OwnCopyState {
        if let asked, isOutdated(asked) { throw ClipboardServiceError.superseded }
        let state = OwnCopyState(itemID: itemID, changeCount: try pasteboard.write(request))
        lastWrite = (state.changeCount, (asked ?? copyRequest()).number)
        ownCopy = state
        try? await store.recordOwnCopy(state)
        return state
    }

    private static func plainTextRequest(_ text: String) -> PasteboardWriteRequest {
        PasteboardWriteRequest(flavours: [
            PasteboardFlavour(type: ClipboardRepresentationKind.plainText.pasteboardType, string: text)
        ])
    }

    /// The flavours a card is placed on the pasteboard as, without writing them.
    public func writeRequest(for itemID: ClipboardItemID) async throws -> PasteboardWriteRequest {
        try await writableContent(of: itemID).request
    }

    private func writableContent(
        of itemID: ClipboardItemID
    ) async throws -> (request: PasteboardWriteRequest, fileCount: Int, missing: [String]) {
        guard let detail = try await store.detail(for: itemID) else {
            throw HistoryStoreError.itemNotFound(itemID)
        }
        switch detail.summary.kind {
        case .files:
            guard !detail.fileReferences.isEmpty else { throw ClipboardServiceError.nothingToWrite(itemID) }
            var items: [PasteboardItemSnapshot] = []
            var missing: [String] = []
            for reference in detail.fileReferences {
                guard let url = try await availableURL(of: reference) else {
                    missing.append(reference.displayName)
                    continue
                }
                items.append(PasteboardItemSnapshot(flavours: [
                    PasteboardFlavour(type: ClipboardRepresentationKind.fileURL.pasteboardType, string: url.absoluteString)
                ]))
            }
            guard !items.isEmpty else { throw ClipboardServiceError.originalMissing(itemID) }
            return (PasteboardWriteRequest(items: items), items.count, missing)
        case .text, .richText, .link, .image:
            var flavours: [PasteboardFlavour] = []
            if let file = detail.fileReferences.first?.url, !CaptureProcessor.isPrivateAppStorage(file), FileManager.default.fileExists(atPath: file.path) {
                flavours.append(PasteboardFlavour(type: ClipboardRepresentationKind.fileURL.pasteboardType, string: file.absoluteString))
            }
            for representation in detail.representations {
                guard let data = try await payload(of: representation) else { continue }
                flavours.append(PasteboardFlavour(type: representation.kind.pasteboardType, data: data))
            }
            guard !flavours.isEmpty else { throw ClipboardServiceError.nothingToWrite(itemID) }
            return (PasteboardWriteRequest(flavours: flavours), 0, [])
        }
    }

    /// Where a copied file is now: still at its original place, or in the copy Kopi kept
    /// when the card was pinned. `nil` when it is gone.
    private func availableURL(of reference: FileReference) async throws -> URL? {
        // Another application's private folder is never probed; see ``CaptureProcessor``.
        if CaptureProcessor.isPrivateAppStorage(reference.url) || reference.isOriginalAvailable { return reference.url }
        guard let snapshot = reference.snapshot else { return nil }
        return try await store.assetStore.exportedFile(for: snapshot, named: reference.displayName)
    }

    private func payload(of representation: ClipboardRepresentation) async throws -> Data? {
        switch representation.payload {
        case .text(let value):
            return Data(value.utf8)
        case .data(let bytes):
            return bytes
        case .asset(let reference):
            return try await store.assetStore.readData(for: reference)
        }
    }

    // MARK: - Adding content the user handed over

    /// Adds the current clipboard to a destination, because the user asked for it — the
    /// ⌘V of the collection view.
    ///
    /// This is the capture pipeline on demand rather than on a tick: the same
    /// ``PasteboardAccessing`` read and the same ``CaptureProcessor`` produce the card
    /// that a copy would have produced. The observation bookkeeping is deliberately left
    /// alone — the remembered generation and Kopi's own copy stay exactly as they were —
    /// so the loop still accounts for the change on its own terms. The clipboard is read
    /// again when it moves while the snapshot is being prepared, and the read is refused
    /// rather than retried when the system denies pasteboard access.
    @discardableResult
    public func captureClipboard(
        into destination: CaptureDestination,
        now: Date = Date()
    ) async throws -> HistoryInsertionResult {
        for _ in 0..<3 {
            let snapshot = try await readSnapshotForUser()
            let insertion = try await processor.insertion(
                from: snapshot,
                sourceApp: nil,
                origin: .external(changeCount: snapshot.changeCount),
                capturedAt: now,
                destination: destination
            )
            guard pasteboard.changeCount == snapshot.changeCount else {
                await store.discard(insertion)
                continue
            }
            return try await store.insert(insertion)
        }
        throw ClipboardServiceError.clipboardChanged
    }

    /// Adds a prepared snapshot to a destination: what a drop of content hands over.
    @discardableResult
    public func capture(
        _ snapshot: PasteboardSnapshot,
        into destination: CaptureDestination,
        label: String? = nil,
        now: Date = Date()
    ) async throws -> HistoryInsertionResult {
        var insertion = try await processor.insertion(
            from: snapshot,
            sourceApp: nil,
            origin: .external(changeCount: snapshot.changeCount),
            capturedAt: now,
            destination: destination
        )
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        insertion.label = trimmedLabel?.isEmpty == false ? trimmedLabel : nil
        return try await store.insert(insertion)
    }

    /// Reads a user-requested draft without storing it or changing capture bookkeeping.
    ///
    /// A copy marked as confidential is refused here too: asking for the clipboard is no
    /// reason to keep a password for good, unless the user allowed such copies.
    public func readSnapshotForUser() async throws -> PasteboardSnapshot {
        do {
            try refuseConfidentialContent()
            let snapshot = try pasteboard.readSnapshot()
            // Newer content that arrived in between has to pass the same check.
            try refuseConfidentialContent()
            return snapshot
        } catch PasteboardAccessError.accessDenied {
            _ = await blockAccess()
            throw PasteboardAccessError.accessDenied
        }
    }

    private func refuseConfidentialContent() throws {
        if skipsConfidentialCopies, pasteboard.isConfidential { throw ClipboardServiceError.confidentialContent }
    }

    // MARK: - Diagnostics

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let error as PasteboardAccessError:
            switch error {
            case .accessDenied: return "pasteboard access is denied"
            case .readFailed(let message): return "the pasteboard could not be read: \(message)"
            case .writeFailed(let message): return "the pasteboard could not be written: \(message)"
            }
        case let error as CaptureProcessorError:
            switch error {
            case .unsupportedContent: return "the clipboard holds nothing Kopi can store"
            case .imageDataUnavailable: return "This image is a private app file. Copy the image itself to capture a preview."
            }
        case let error as ClipboardServiceError:
            switch error {
            case .nothingToWrite: return "the card has no content to write"
            case .originalMissing: return "the original files are no longer available"
            case .clipboardChanged: return "the clipboard changed while it was being read"
            case .confidentialContent: return "the copy is marked as confidential"
            case .superseded: return "something else was copied in the meantime"
            }
        default:
            return error.localizedDescription
        }
    }
}
