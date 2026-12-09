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

@MainActor
final class InspectorViewController: NSViewController {
    private let store: CullSessionStore
    private var answerCache: SQLiteAnswerCache?
    private var selectedRow: PhotoGridRow?
    private var breakdown: PhotoAIBreakdown?
    private var breakdownTask: Task<Void, Never>?
    private var staticViewCount = 0
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let countsLabel = NSTextField(labelWithString: "")
    private let hardSlider = NSSlider()
    private let pickSlider = NSSlider()
    private let reviewSlider = NSSlider()
    private let hardValueLabel = NSTextField(labelWithString: "")
    private let pickValueLabel = NSTextField(labelWithString: "")
    private let reviewValueLabel = NSTextField(labelWithString: "")

    var onThresholdsChanged: (@MainActor (Double, Double, Double) -> Void)?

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
        contentStack.spacing = 12
        contentStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let documentView = NSView()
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

            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
        ])

        rebuildStaticContent()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    func setAnswerCache(_ cache: SQLiteAnswerCache?) {
        answerCache = cache
    }

    func select(row: PhotoGridRow?) {
        selectedRow = row
        breakdown = nil
        breakdownTask?.cancel()
        if let row, let answerCache {
            let cache = answerCache
            breakdownTask = Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                let provider = APISettingsStore.provider
                let loaded = await AnswerBreakdownLoader.load(
                    asset: row.asset,
                    rubric: self.store.rubric,
                    cache: cache,
                    apiVersion: APISettingsStore.cacheAPIVersion(provider: provider),
                    model: APISettingsStore.effectiveModelOverride(
                        provider: provider,
                        rubricModel: self.store.rubric.model
                    ) ?? self.store.rubric.model,
                    maximumPixelSize: 1_600
                )
                guard !Task.isCancelled, self.selectedRow?.asset.captureStem == row.asset.captureStem else {
                    return
                }
                self.breakdown = loaded
                self.rebuildDetailSections()
            }
        }
        rebuildDetailSections()
    }

    func refresh() {
        countsLabel.stringValue = "\(store.evaluatedCount) evaluated · \(store.pickCount) picks · \(store.reviewCount) review · \(store.rejectCount) rejects · \(store.burstCount) bursts · \(store.burstFrameCount) burst frames"
        syncSliders()
        rebuildDetailSections()
    }

    private func rebuildStaticContent() {
        contentStack.arrangedSubviews.forEach { view in
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let title = NSTextField(labelWithString: "Inspector")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        contentStack.addArrangedSubview(title)

        countsLabel.font = .systemFont(ofSize: 11)
        countsLabel.textColor = .secondaryLabelColor
        countsLabel.lineBreakMode = .byWordWrapping
        countsLabel.maximumNumberOfLines = 0
        contentStack.addArrangedSubview(countsLabel)
        contentStack.addArrangedSubview(makeSeparator())

        contentStack.addArrangedSubview(sectionTitle("Live Thresholds · 0 API calls"))
        addSliderRow(
            title: "Hard reject gate",
            slider: hardSlider,
            valueLabel: hardValueLabel,
            minimum: 0,
            maximum: 1,
            action: #selector(thresholdSliderChanged(_:))
        )
        addSliderRow(
            title: "Pick minimum score",
            slider: pickSlider,
            valueLabel: pickValueLabel,
            minimum: 0,
            maximum: 1,
            action: #selector(thresholdSliderChanged(_:))
        )
        addSliderRow(
            title: "Review minimum score",
            slider: reviewSlider,
            valueLabel: reviewValueLabel,
            minimum: 0,
            maximum: 1,
            action: #selector(thresholdSliderChanged(_:))
        )

        let resetButton = NSButton(title: "Reset Thresholds", target: self, action: #selector(resetThresholds(_:)))
        resetButton.bezelStyle = .rounded
        contentStack.addArrangedSubview(resetButton)
        contentStack.addArrangedSubview(makeSeparator())
        staticViewCount = contentStack.arrangedSubviews.count
    }

    private func rebuildDetailSections() {
        while contentStack.arrangedSubviews.count > staticViewCount {
            let view = contentStack.arrangedSubviews[staticViewCount]
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        guard let row = selectedRow else {
            let label = bodyLabel("Select a photo to inspect metadata and AI reasoning.")
            contentStack.addArrangedSubview(label)
            return
        }

        contentStack.addArrangedSubview(sectionTitle("Photo"))
        contentStack.addArrangedSubview(bodyLabel(row.asset.captureStem, bold: true))
        contentStack.addArrangedSubview(metadataRow("Camera", row.asset.cameraModel ?? "Unknown"))
        contentStack.addArrangedSubview(metadataRow("Lens", row.asset.lensModel ?? "Unknown"))
        contentStack.addArrangedSubview(metadataRow("Captured", formatted(date: row.asset.captureDate)))
        let pairing = pairingDescription(for: row.asset)
        contentStack.addArrangedSubview(metadataRow("Files", pairing))
        if let burst = row.burstBadge {
            contentStack.addArrangedSubview(metadataRow("Burst", burst))
        }
        contentStack.addArrangedSubview(makeSeparator())

        guard let evaluation = row.evaluation else {
            contentStack.addArrangedSubview(sectionTitle("AI Breakdown"))
            contentStack.addArrangedSubview(bodyLabel("Run Scan with Gemini to evaluate this photo."))
            return
        }

        contentStack.addArrangedSubview(sectionTitle("AI Breakdown"))
        contentStack.addArrangedSubview(metadataRow("Verdict", evaluation.verdict.rawValue.uppercased()))
        contentStack.addArrangedSubview(metadataRow("Stars", evaluation.starRating > 0 ? "★\(evaluation.starRating)" : "None"))
        contentStack.addArrangedSubview(scoreBar(title: "Weighted total", value: evaluation.weightedScore, confidence: nil))

        contentStack.addArrangedSubview(sectionTitle("Hard Gates"))
        if evaluation.gateResults.isEmpty {
            contentStack.addArrangedSubview(bodyLabel("No hard-gate answers are attached to this evaluation."))
        } else {
            for gate in store.rubric.hardGates {
                guard let value = evaluation.gateResults[gate.id] else {
                    continue
                }
                let confidence = breakdown?.gates.first(where: { $0.id == gate.id })?.confidence
                contentStack.addArrangedSubview(scoreBar(title: gate.id, value: value, confidence: confidence, qualityWeight: gate.qualityWeight))
            }
        }

        contentStack.addArrangedSubview(sectionTitle("Aesthetic Scores"))
        if evaluation.scoreResults.isEmpty {
            contentStack.addArrangedSubview(bodyLabel("No score answers are attached to this evaluation."))
        } else {
            for score in store.rubric.aestheticScores {
                guard let value = evaluation.scoreResults[score.id] else {
                    continue
                }
                let confidence = breakdown?.scores.first(where: { $0.id == score.id })?.confidence
                contentStack.addArrangedSubview(scoreBar(title: score.id, value: value, confidence: confidence))
            }
        }

        if breakdown == nil, answerCache != nil {
            contentStack.addArrangedSubview(bodyLabel("Loading per-question confidence…"))
        } else if breakdown == nil {
            contentStack.addArrangedSubview(bodyLabel("Confidence detail unavailable until the answer cache is initialized."))
        }
    }

    private func addSliderRow(
        title: String,
        slider: NSSlider,
        valueLabel: NSTextField,
        minimum: Double,
        maximum: Double,
        action: Selector
    ) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let label = bodyLabel(title)
        label.widthAnchor.constraint(equalToConstant: 126).isActive = true
        slider.minValue = minimum
        slider.maxValue = maximum
        slider.isContinuous = true
        slider.target = self
        slider.action = action
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 100).isActive = true
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.alignment = .right
        valueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        row.addArrangedSubview(label)
        row.addArrangedSubview(slider)
        row.addArrangedSubview(valueLabel)
        contentStack.addArrangedSubview(row)
    }

    private func scoreBar(title: String, value: Double, confidence: Double?, qualityWeight: Double? = nil) -> NSView {
        let row = NSStackView()
        row.orientation = .vertical
        row.alignment = .leading
        row.spacing = 3

        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 8
        let label = bodyLabel(title.replacingOccurrences(of: "_", with: " "))
        let valueText = qualityWeight == nil ? String(format: "%0.2f", value) : String(format: "P %0.2f", value)
        let confidenceText = confidence.map { String(format: " · confidence %0.2f", $0) } ?? " · confidence —"
        let number = bodyLabel(valueText + confidenceText)
        number.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        number.textColor = .secondaryLabelColor
        header.addArrangedSubview(label)
        header.addArrangedSubview(number)

        let bars = NSStackView()
        bars.orientation = .horizontal
        bars.spacing = 8
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = min(1, max(0, value))
        bar.controlSize = .small
        bar.widthAnchor.constraint(equalToConstant: 118).isActive = true
        bar.toolTip = qualityWeight == nil ? "Answer value" : "Hard-gate probability"

        let confidenceBar = NSProgressIndicator()
        confidenceBar.isIndeterminate = false
        confidenceBar.minValue = 0
        confidenceBar.maxValue = 1
        confidenceBar.doubleValue = min(1, max(0, confidence ?? 0))
        confidenceBar.controlSize = .small
        confidenceBar.widthAnchor.constraint(equalToConstant: 86).isActive = true
        confidenceBar.toolTip = "Confidence"
        confidenceBar.isHidden = confidence == nil

        bars.addArrangedSubview(bar)
        bars.addArrangedSubview(confidenceBar)
        row.addArrangedSubview(header)
        row.addArrangedSubview(bars)

        if let qualityWeight, qualityWeight > 0 {
            let continuousValue = min(1, max(0, 1 - value))
            let qualityLabel = bodyLabel(
                String(format: "quality weight %0.2f · continuous 1−P %0.2f", qualityWeight, continuousValue)
            )
            qualityLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            qualityLabel.textColor = .secondaryLabelColor
            row.addArrangedSubview(qualityLabel)
        }
        return row
    }

    private func metadataRow(_ title: String, _ value: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        let label = bodyLabel(title)
        label.textColor = .secondaryLabelColor
        label.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let valueLabel = bodyLabel(value)
        valueLabel.lineBreakMode = .byWordWrapping
        valueLabel.maximumNumberOfLines = 0
        row.addArrangedSubview(label)
        row.addArrangedSubview(valueLabel)
        return row
    }

    private func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private func bodyLabel(_ text: String, bold: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = bold ? .systemFont(ofSize: 12, weight: .semibold) : .systemFont(ofSize: 11)
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        return label
    }

    private func makeSeparator() -> NSView {
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.widthAnchor.constraint(equalToConstant: 260).isActive = true
        return separator
    }

    private func syncSliders() {
        hardSlider.doubleValue = store.thresholds.hardRejectThreshold
        pickSlider.doubleValue = store.thresholds.pickMinScore
        reviewSlider.doubleValue = store.thresholds.reviewMinScore
        updateSliderLabels()
    }

    private func updateSliderLabels() {
        hardValueLabel.stringValue = String(format: "%0.2f", hardSlider.doubleValue)
        pickValueLabel.stringValue = String(format: "%0.2f", pickSlider.doubleValue)
        reviewValueLabel.stringValue = String(format: "%0.2f", reviewSlider.doubleValue)
    }

    @objc private func thresholdSliderChanged(_ sender: NSSlider) {
        updateSliderLabels()
        onThresholdsChanged?(hardSlider.doubleValue, pickSlider.doubleValue, reviewSlider.doubleValue)
    }

    @objc private func resetThresholds(_ sender: Any?) {
        store.resetThresholds()
        syncSliders()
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
