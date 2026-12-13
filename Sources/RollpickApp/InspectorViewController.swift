import AppKit
import RollpickCore

struct QuestionBreakdown: Equatable, Sendable {
    let id: String
    let value: Double
    let confidence: Double?
}

struct PhotoAIBreakdown: Equatable, Sendable {
    let gates: [QuestionBreakdown]
    let scores: [QuestionBreakdown]
}

enum AnswerBreakdownLoader {
    static func load(
        asset: LogicalAsset,
        rubric: RubricConfig,
        cache: SQLiteAnswerCache,
        apiVersion: String,
        model: String,
        maximumPixelSize: Int
    ) async -> PhotoAIBreakdown? {
        let extractor = ImageIORenditionExtractor()
        let extracted = await Task.detached(priority: .userInitiated) {
            try? await extractor.extractRendition(for: asset, maximumPixelSize: maximumPixelSize)
        }.value
        guard let rendition = extracted else {
            return nil
        }

        let questionCacheKeys = RubricLoader.questionCacheKeys(for: rubric)
        var gates: [QuestionBreakdown] = []
        for gate in rubric.hardGates {
            guard let questionCacheKey = questionCacheKeys[gate.id] else {
                continue
            }
            let key = cacheKey(
                renditionSHA256: rendition.sha256Hex,
                rubric: rubric,
                questionHash: questionCacheKey,
                apiVersion: apiVersion,
                model: model
            )
            if let answer = try? await cache.cachedAnswer(forKey: key), case let .noul(noul, confidence) = answer {
                gates.append(QuestionBreakdown(id: gate.id, value: noul, confidence: confidence))
            } else {
                gates.append(QuestionBreakdown(id: gate.id, value: 0, confidence: nil))
            }
        }

        var scores: [QuestionBreakdown] = []
        for score in rubric.aestheticScores {
            guard let questionCacheKey = questionCacheKeys[score.id] else {
                continue
            }
            let key = cacheKey(
                renditionSHA256: rendition.sha256Hex,
                rubric: rubric,
                questionHash: questionCacheKey,
                apiVersion: apiVersion,
                model: model
            )
            if let answer = try? await cache.cachedAnswer(forKey: key), case let .score(rawScore, _, _, confidence) = answer {
                let maximumScore = max(1, score.levels.count - 1)
                scores.append(
                    QuestionBreakdown(
                        id: score.id,
                        value: min(1, max(0, rawScore / Double(maximumScore))),
                        confidence: confidence
                    )
                )
            } else {
                scores.append(QuestionBreakdown(id: score.id, value: 0, confidence: nil))
            }
        }
        return PhotoAIBreakdown(gates: gates, scores: scores)
    }

    private static func cacheKey(
        renditionSHA256: String,
        rubric: RubricConfig,
        questionHash: String,
        apiVersion: String,
        model: String
    ) -> String {
        SQLiteAnswerCache.makeCacheKey(
            renditionSHA256: renditionSHA256,
            model: model,
            apiVersion: apiVersion,
            resolution: rubric.resolution,
            canonicalQuestionHash: questionHash
        )
    }
}

/// Lets the inspector register one undo step per drag instead of one per slider tick.
@MainActor
final class TrackingSlider: NSSlider {
    var onTrackingBegan: (@MainActor () -> Void)?
    private(set) var isTracking = false

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        onTrackingBegan?()
        super.mouseDown(with: event)
        isTracking = false
    }
}

@MainActor
final class InspectorViewController: NSViewController {
    private let store: CullSessionStore
    private let providerSettings = DecisionsProviderSettings(defaults: .standard)
    private var answerCache: SQLiteAnswerCache?
    private var selectedRow: PhotoGridRow?
    private var breakdown: PhotoAIBreakdown?
    private var breakdownTask: Task<Void, Never>?
    private var showsAnswerDetail = false
    private var showsThresholds = false
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let detailStack = NSStackView()
    private let thresholdSection = NSStackView()
    private let thresholdBody = NSStackView()
    private let thresholdDisclosure = NSButton()
    private let resetThresholdsButton = NSButton(title: "Reset", target: nil, action: nil)
    private let fitThresholdsButton = NSButton(title: "Fit to My Marks", target: nil, action: nil)
    private let hardSlider = TrackingSlider()
    private let pickSlider = TrackingSlider()
    private let reviewSlider = TrackingSlider()
    private let hardValueLabel = NSTextField(labelWithString: "")
    private let pickValueLabel = NSTextField(labelWithString: "")
    private let reviewValueLabel = NSTextField(labelWithString: "")

    var onKeepBestOfBurst: (@MainActor () -> Void)?
    var onFitThresholdsToMarks: (@MainActor () -> Void)?

    init(store: CullSessionStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 640))

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 10
        contentStack.addArrangedSubview(detailStack)
        configureThresholdSection()
        contentStack.addArrangedSubview(thresholdSection)

        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)
        scrollView.documentView = documentView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),

            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            detailStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
            thresholdSection.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    func setAnswerCache(_ cache: SQLiteAnswerCache?) {
        answerCache = cache
    }

    func select(row: PhotoGridRow?) {
        let isSamePhoto = row?.asset.captureStem == selectedRow?.asset.captureStem
        selectedRow = row
        if !isSamePhoto {
            loadBreakdown(for: row)
        }
        rebuildDetailSections()
    }

    func refresh() {
        syncThresholds()
        rebuildDetailSections()
    }

    private func loadBreakdown(for row: PhotoGridRow?) {
        breakdown = nil
        breakdownTask?.cancel()
        guard let row, let answerCache, row.evaluation != nil else {
            return
        }
        let cache = answerCache
        breakdownTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            let provider = providerSettings.provider
            let loaded = await AnswerBreakdownLoader.load(
                asset: row.asset,
                rubric: self.store.rubric,
                cache: cache,
                apiVersion: provider.cacheAPIVersion,
                model: providerSettings.effectiveModelOverride(
                    provider: provider,
                    rubricModel: self.store.rubric.model
                ) ?? self.store.rubric.model,
                maximumPixelSize: CullEngine.defaultMaximumPixelSize
            )
            guard !Task.isCancelled, self.selectedRow?.asset.captureStem == row.asset.captureStem else {
                return
            }
            self.breakdown = loaded
            if self.showsAnswerDetail {
                self.rebuildDetailSections()
            }
        }
    }

    private func rebuildDetailSections() {
        detailStack.arrangedSubviews.forEach { view in
            detailStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        guard let row = selectedRow else {
            guard store.rootURL == nil || !store.assets.isEmpty else {
                return
            }
            detailStack.addArrangedSubview(sectionTitle(store.rootURL == nil ? "No Folder Open" : "No Photo Selected"))
            detailStack.addArrangedSubview(secondaryLabel(
                store.rootURL == nil
                    ? "Open or drop a photo folder to see each photo’s details and AI scores here."
                    : "Select a photo to see its details and AI scores."
            ))
            return
        }

        let title = NSTextField(labelWithString: row.asset.captureStem)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.toolTip = row.asset.primaryFileURL.lastPathComponent
        detailStack.addArrangedSubview(title)
        detailStack.addArrangedSubview(decisionControl(for: row))
        detailStack.addArrangedSubview(ratingControl(for: row))
        if row.burstGroupID != nil, store.count(forBurstOf: row) > 1 {
            let keepButton = NSButton(title: "Keep This Frame, Reject Rest of Burst", target: self, action: #selector(keepBestOfBurst(_:)))
            keepButton.bezelStyle = .rounded
            keepButton.toolTip = "Press B in the grid · ⌘Z to undo"
            detailStack.addArrangedSubview(keepButton)
        }
        detailStack.setCustomSpacing(16, after: detailStack.arrangedSubviews.last ?? title)

        detailStack.addArrangedSubview(sectionTitle("Photo"))
        detailStack.addArrangedSubview(metadataRow("Camera", row.asset.cameraModel ?? "Unknown"))
        detailStack.addArrangedSubview(metadataRow("Lens", row.asset.lensModel ?? "Unknown"))
        detailStack.addArrangedSubview(metadataRow("Captured", formatted(date: row.asset.captureDate)))
        detailStack.addArrangedSubview(metadataRow("Files", pairingDescription(for: row.asset)))
        if let burst = row.burstBadge {
            detailStack.addArrangedSubview(metadataRow("Burst", burst))
        }
        detailStack.setCustomSpacing(16, after: detailStack.arrangedSubviews.last ?? title)

        detailStack.addArrangedSubview(sectionTitle("AI Scores"))
        guard let evaluation = row.evaluation, !(evaluation.gateResults.isEmpty && evaluation.scoreResults.isEmpty) else {
            detailStack.addArrangedSubview(secondaryLabel(
                row.evaluation == nil
                    ? "Not scored yet. Run AI Cull (⌘R) to check eyes, focus, exposure, and composition."
                    : "Marked by hand. Run AI Cull (⌘R) to add AI scores; your mark is kept."
            ))
            return
        }

        detailStack.addArrangedSubview(scoreBar(title: "Overall", value: evaluation.weightedScore, confidence: nil))
        let flagged = evaluation.rejectReasons.filter { $0 != "manual" }
        if !flagged.isEmpty {
            let reasons = flagged.map(PhotoEvaluation.displayName(forReason:)).joined(separator: ", ")
            let label = secondaryLabel("Flagged: \(reasons)")
            label.textColor = .systemRed
            detailStack.addArrangedSubview(label)
        }
        if let burst = row.burstBadge, !evaluation.isBurstChampion, store.burstHasChampion(row) {
            detailStack.addArrangedSubview(secondaryLabel("AI Cull preferred another frame of \(burst). Press B to keep this one instead."))
        }

        let answerCount = evaluation.gateResults.count + evaluation.scoreResults.count
        detailStack.addArrangedSubview(disclosureRow(
            title: showsAnswerDetail ? "Hide \(answerCount) answers" : "Show all \(answerCount) answers",
            isExpanded: showsAnswerDetail,
            action: #selector(toggleAnswerDetail(_:))
        ))
        guard showsAnswerDetail else {
            return
        }

        detailStack.addArrangedSubview(subsectionTitle("Hard gates · chance of a problem"))
        for gate in store.rubric.hardGates {
            guard let value = evaluation.gateResults[gate.id] else {
                continue
            }
            let confidence = breakdown?.gates.first(where: { $0.id == gate.id })?.confidence
            let threshold = DecisionEvaluator.effectiveThreshold(for: gate, rubric: store.rubric, policy: store.thresholds)
            detailStack.addArrangedSubview(scoreBar(title: gate.id, value: value, confidence: confidence, gateThreshold: threshold))
        }
        detailStack.addArrangedSubview(subsectionTitle("Aesthetic scores"))
        for score in store.rubric.aestheticScores {
            guard let value = evaluation.scoreResults[score.id] else {
                continue
            }
            let confidence = breakdown?.scores.first(where: { $0.id == score.id })?.confidence
            detailStack.addArrangedSubview(scoreBar(title: score.id, value: value, confidence: confidence))
        }
        if breakdown == nil, answerCache != nil {
            detailStack.addArrangedSubview(secondaryLabel("Loading confidence…"))
        }
    }

    private func decisionControl(for row: PhotoGridRow) -> NSView {
        let control = NSSegmentedControl(
            labels: CullVerdict.allOrdered.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(decisionChanged(_:))
        )
        for (index, verdict) in CullVerdict.allOrdered.enumerated() {
            control.setToolTip("\(verdict.title) (\(verdict.shortcut))", forSegment: index)
            control.setWidth(78, forSegment: index)
        }
        control.selectedSegment = row.evaluation.flatMap { CullVerdict.allOrdered.firstIndex(of: $0.verdict) } ?? -1
        control.setAccessibilityLabel("Decision")
        return control
    }

    private func ratingControl(for row: PhotoGridRow) -> NSView {
        let indicator = NSLevelIndicator()
        indicator.levelIndicatorStyle = .rating
        indicator.minValue = 0
        indicator.maxValue = 5
        indicator.isEditable = true
        indicator.integerValue = row.evaluation?.starRating ?? 0
        indicator.target = self
        indicator.action = #selector(ratingChanged(_:))
        indicator.toolTip = "Click a star or press 1–5 · 0 clears"
        indicator.setAccessibilityLabel("Star rating")
        let label = secondaryLabel("Rating")
        label.widthAnchor.constraint(equalToConstant: 58).isActive = true
        let stack = NSStackView(views: [label, indicator])
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    private func configureThresholdSection() {
        thresholdSection.orientation = .vertical
        thresholdSection.alignment = .leading
        thresholdSection.spacing = 10

        thresholdDisclosure.bezelStyle = .disclosure
        thresholdDisclosure.setButtonType(.pushOnPushOff)
        thresholdDisclosure.title = ""
        thresholdDisclosure.target = self
        thresholdDisclosure.action = #selector(toggleThresholds(_:))
        thresholdDisclosure.setAccessibilityLabel("Thresholds")
        let header = NSStackView(views: [thresholdDisclosure, clickableTitle("Thresholds", action: #selector(toggleThresholds(_:)))])
        header.orientation = .horizontal
        header.spacing = 4
        thresholdSection.addArrangedSubview(makeSeparator())
        thresholdSection.addArrangedSubview(header)

        thresholdBody.orientation = .vertical
        thresholdBody.alignment = .leading
        thresholdBody.spacing = 8
        thresholdBody.addArrangedSubview(secondaryLabel("Re-sorts photos instantly from saved AI answers. No new API calls."))
        addSliderRow(
            title: "Reject at",
            tooltip: "A photo is rejected when any hard gate (closed eyes, blur, …) is at least this likely.",
            slider: hardSlider,
            valueLabel: hardValueLabel
        )
        addSliderRow(
            title: "Pick at",
            tooltip: "Photos with an overall score at or above this become picks.",
            slider: pickSlider,
            valueLabel: pickValueLabel
        )
        addSliderRow(
            title: "Review at",
            tooltip: "Photos scoring between this and the pick score go to Review; lower scores are rejected.",
            slider: reviewSlider,
            valueLabel: reviewValueLabel
        )
        resetThresholdsButton.bezelStyle = .rounded
        resetThresholdsButton.controlSize = .small
        resetThresholdsButton.target = self
        resetThresholdsButton.action = #selector(resetThresholds(_:))
        resetThresholdsButton.toolTip = "Go back to the rubric’s thresholds"
        fitThresholdsButton.bezelStyle = .rounded
        fitThresholdsButton.controlSize = .small
        fitThresholdsButton.target = self
        fitThresholdsButton.action = #selector(fitThresholdsToMarks(_:))
        fitThresholdsButton.toolTip = "Set Pick and Review so the AI agrees with as many of your Pick, Review and Reject marks as it can. Mark at least one Pick and one Review or Reject first."
        let thresholdButtons = NSStackView(views: [fitThresholdsButton, resetThresholdsButton])
        thresholdButtons.orientation = .horizontal
        thresholdButtons.spacing = 8
        thresholdBody.addArrangedSubview(thresholdButtons)
        thresholdSection.addArrangedSubview(thresholdBody)
    }

    private func addSliderRow(title: String, tooltip: String, slider: TrackingSlider, valueLabel: NSTextField) {
        let label = secondaryLabel(title)
        label.toolTip = tooltip
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(thresholdSliderChanged(_:))
        slider.toolTip = tooltip
        slider.setAccessibilityLabel(title)
        slider.onTrackingBegan = { [weak self] in
            self?.store.registerThresholdUndoPoint()
        }
        slider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        let row = NSStackView(views: [label, slider, valueLabel])
        row.orientation = .horizontal
        row.spacing = 8
        thresholdBody.addArrangedSubview(row)
    }

    /// Gates read as a chance of a problem (`56%`) and turn red at the reject threshold; scores read out of 100.
    private func scoreBar(title: String, value: Double, confidence: Double?, gateThreshold: Double? = nil) -> NSView {
        let label = secondaryLabel(humanized(title))
        label.textColor = .labelColor
        let clamped = min(1, max(0, value))
        let valueText = gateThreshold == nil ? "\(Int((clamped * 100).rounded()))" : "\(Int((clamped * 100).rounded()))%"
        let number = secondaryLabel(valueText)
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.alignment = .right
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [label, spacer, number])
        header.orientation = .horizontal
        header.spacing = 6

        let bar = ScoreBarView(value: clamped, threshold: gateThreshold)
        if let gateThreshold, clamped >= gateThreshold {
            label.textColor = .systemRed
            number.textColor = .systemRed
        }
        var tooltip = gateThreshold.map { "Rejects at \(Int(($0 * 100).rounded()))%" } ?? "Out of 100"
        if let confidence {
            tooltip += String(format: " · model confidence %.0f%%", confidence * 100)
        }
        bar.toolTip = tooltip
        let row = NSStackView(views: [header, bar])
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 3
        header.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        bar.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true
        row.setAccessibilityElement(true)
        row.setAccessibilityLabel("\(humanized(title)) \(valueText)")
        let container = NSStackView(views: [row])
        row.widthAnchor.constraint(equalToConstant: 270).isActive = true
        return container
    }

    private func disclosureRow(title: String, isExpanded: Bool, action: Selector) -> NSView {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.image = NSImage(systemSymbolName: isExpanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 11)
        return button
    }

    private func clickableTitle(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .semibold)
        return button
    }

    private func metadataRow(_ title: String, _ value: String) -> NSView {
        let label = secondaryLabel(title)
        label.widthAnchor.constraint(equalToConstant: 58).isActive = true
        let valueLabel = secondaryLabel(value)
        valueLabel.textColor = .labelColor
        let row = NSStackView(views: [label, valueLabel])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    private func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func subsectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func secondaryLabel(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 270
        return label
    }

    private func makeSeparator() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.widthAnchor.constraint(equalToConstant: 270).isActive = true
        return separator
    }

    private func syncThresholds() {
        thresholdSection.isHidden = !store.hasAIReport
        thresholdDisclosure.state = showsThresholds ? .on : .off
        thresholdBody.isHidden = !showsThresholds
        resetThresholdsButton.isEnabled = !store.thresholdsMatchRubric
        fitThresholdsButton.isEnabled = store.canFitThresholdsToMarks
        guard !hardSlider.isTracking, !pickSlider.isTracking, !reviewSlider.isTracking else {
            return
        }
        hardSlider.doubleValue = store.thresholds.hardRejectThreshold
        pickSlider.doubleValue = store.thresholds.pickMinScore
        reviewSlider.doubleValue = store.thresholds.reviewMinScore
        updateSliderLabels()
    }

    private func updateSliderLabels() {
        hardValueLabel.stringValue = String(format: "%.0f%%", hardSlider.doubleValue * 100)
        pickValueLabel.stringValue = String(format: "%.2f", pickSlider.doubleValue)
        reviewValueLabel.stringValue = String(format: "%.2f", reviewSlider.doubleValue)
    }

    private func humanized(_ id: String) -> String {
        let words = id.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    @objc private func decisionChanged(_ sender: NSSegmentedControl) {
        guard let row = selectedRow, CullVerdict.allOrdered.indices.contains(sender.selectedSegment) else {
            return
        }
        store.setVerdict(CullVerdict.allOrdered[sender.selectedSegment], for: row.asset.captureStem)
    }

    @objc private func ratingChanged(_ sender: NSLevelIndicator) {
        guard let row = selectedRow else {
            return
        }
        store.setStarRating(sender.integerValue, for: row.asset.captureStem)
    }

    @objc private func keepBestOfBurst(_ sender: Any?) {
        onKeepBestOfBurst?()
    }

    @objc private func toggleAnswerDetail(_ sender: Any?) {
        showsAnswerDetail.toggle()
        rebuildDetailSections()
    }

    @objc private func toggleThresholds(_ sender: Any?) {
        showsThresholds.toggle()
        syncThresholds()
    }

    @objc private func thresholdSliderChanged(_ sender: TrackingSlider) {
        updateSliderLabels()
        store.updateThresholds(
            hardReject: hardSlider.doubleValue,
            pick: pickSlider.doubleValue,
            review: reviewSlider.doubleValue,
            registersUndo: !sender.isTracking
        )
    }

    @objc private func fitThresholdsToMarks(_ sender: Any?) {
        onFitThresholdsToMarks?()
    }

    @objc private func resetThresholds(_ sender: Any?) {
        store.resetThresholds()
    }

    private func formatted(date: Date?) -> String {
        guard let date else {
            return "Unknown"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func pairingDescription(for asset: LogicalAsset) -> String {
        var parts = [asset.primaryFormat.rawValue.uppercased()]
        if !asset.pairedRawFileURLs.isEmpty {
            parts.append("+\(asset.pairedRawFileURLs.count) RAW")
        }
        if !asset.pairedJPEGFileURLs.isEmpty {
            parts.append("+\(asset.pairedJPEGFileURLs.count) JPEG")
        }
        return parts.joined(separator: " ")
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool {
        true
    }
}

extension CullVerdict {
    static let allOrdered: [CullVerdict] = [.pick, .review, .reject]

    var shortcut: String {
        switch self {
        case .pick: "P"
        case .review: "U"
        case .reject: "X"
        }
    }
}

/// Thin score track. Gate bars mark their reject threshold and turn red once the answer reaches it.
@MainActor
final class ScoreBarView: NSView {
    private let value: Double
    private let threshold: Double?

    init(value: Double, threshold: Double?) {
        self.value = value
        self.threshold = threshold
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 6).isActive = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        let track = bounds.insetBy(dx: 0, dy: 1)
        let radius = track.height / 2
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let flagged = threshold.map { value >= $0 } ?? false
        let fill: NSColor = threshold == nil ? .controlAccentColor : (flagged ? .systemRed : .secondaryLabelColor)
        fill.setFill()
        var filled = track
        filled.size.width = max(track.height, track.width * value)
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()

        guard let threshold else {
            return
        }
        NSColor.labelColor.setFill()
        let x = (track.minX + track.width * threshold).rounded() - 0.5
        NSRect(x: x, y: bounds.minY, width: 1, height: bounds.height).fill()
    }
}
