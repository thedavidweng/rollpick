import AppKit
import RollpickCore

@MainActor
final class PhotoGridItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("PhotoGridItem")
    /// Height of the filename row under each square thumbnail.
    static let captionHeight: CGFloat = 22

    private var thumbnailCache: ThumbnailCache { .shared }
    private let selectionRing = NSView()
    /// 4:3 slot that keeps the grid aligned; `photoView` sits inside it at the photo's own aspect ratio.
    static let slotAspect: CGFloat = 4.0 / 3.0
    private let slotView = NSView()
    private let photoView = NSView()
    private var aspectConstraint: NSLayoutConstraint?
    private let placeholderView = NSImageView()
    private let verdictBadge = NSImageView()
    private let starsLabel = NSTextField(labelWithString: "")
    private let burstBadge = NSTextField(labelWithString: "")
    private let captionBackground = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var currentURL: URL?

    override func loadView() {
        let rootView = AppearanceObservingView(frame: NSRect(x: 0, y: 0, width: 180, height: 202))
        rootView.onAppearanceChange = { [weak self] in
            self?.updateSelectionAppearance()
        }
        rootView.onAccessibilityPress = { [weak self] in
            self?.onActivate?()
        }
        view = rootView

        selectionRing.wantsLayer = true
        selectionRing.layer?.cornerRadius = 9
        selectionRing.layer?.borderWidth = 3
        selectionRing.isHidden = true
        selectionRing.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(selectionRing)

        slotView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(slotView)

        photoView.wantsLayer = true
        photoView.layer?.cornerRadius = 4
        photoView.layer?.masksToBounds = true
        photoView.layer?.contentsGravity = .resizeAspectFill
        photoView.translatesAutoresizingMaskIntoConstraints = false
        slotView.addSubview(photoView)

        placeholderView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 24, weight: .light))
        placeholderView.contentTintColor = .tertiaryLabelColor
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        photoView.addSubview(placeholderView)

        verdictBadge.translatesAutoresizingMaskIntoConstraints = false
        verdictBadge.wantsLayer = true
        verdictBadge.shadow = Self.badgeShadow
        photoView.addSubview(verdictBadge)

        for badge in [starsLabel, burstBadge] {
            badge.font = .systemFont(ofSize: 10, weight: .semibold)
            badge.textColor = .white
            badge.alignment = .center
            badge.wantsLayer = true
            badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
            badge.layer?.cornerRadius = 8
            badge.layer?.masksToBounds = true
            badge.translatesAutoresizingMaskIntoConstraints = false
            photoView.addSubview(badge)
        }

        captionLabel.font = .systemFont(ofSize: 11)
        captionLabel.textColor = .secondaryLabelColor
        captionLabel.alignment = .center
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionBackground.wantsLayer = true
        captionBackground.layer?.cornerRadius = 4
        captionBackground.translatesAutoresizingMaskIntoConstraints = false
        captionBackground.addSubview(captionLabel)
        view.addSubview(captionBackground)

        let fillWidth = photoView.widthAnchor.constraint(equalTo: slotView.widthAnchor)
        fillWidth.priority = .defaultHigh
        let fillHeight = photoView.heightAnchor.constraint(equalTo: slotView.heightAnchor)
        fillHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            slotView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5),
            slotView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5),
            slotView.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            slotView.heightAnchor.constraint(equalTo: slotView.widthAnchor, multiplier: 1 / Self.slotAspect),

            photoView.centerXAnchor.constraint(equalTo: slotView.centerXAnchor),
            photoView.centerYAnchor.constraint(equalTo: slotView.centerYAnchor),
            photoView.widthAnchor.constraint(lessThanOrEqualTo: slotView.widthAnchor),
            photoView.heightAnchor.constraint(lessThanOrEqualTo: slotView.heightAnchor),
            fillWidth,
            fillHeight,

            selectionRing.leadingAnchor.constraint(equalTo: photoView.leadingAnchor, constant: -4),
            selectionRing.trailingAnchor.constraint(equalTo: photoView.trailingAnchor, constant: 4),
            selectionRing.topAnchor.constraint(equalTo: photoView.topAnchor, constant: -4),
            selectionRing.bottomAnchor.constraint(equalTo: photoView.bottomAnchor, constant: 4),

            placeholderView.centerXAnchor.constraint(equalTo: photoView.centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: photoView.centerYAnchor),

            verdictBadge.leadingAnchor.constraint(equalTo: photoView.leadingAnchor, constant: 6),
            verdictBadge.topAnchor.constraint(equalTo: photoView.topAnchor, constant: 6),

            burstBadge.trailingAnchor.constraint(equalTo: photoView.trailingAnchor, constant: -6),
            burstBadge.topAnchor.constraint(equalTo: photoView.topAnchor, constant: 6),
            burstBadge.heightAnchor.constraint(equalToConstant: 16),

            starsLabel.leadingAnchor.constraint(equalTo: photoView.leadingAnchor, constant: 6),
            starsLabel.bottomAnchor.constraint(equalTo: photoView.bottomAnchor, constant: -6),
            starsLabel.heightAnchor.constraint(equalToConstant: 16),

            captionBackground.topAnchor.constraint(equalTo: slotView.bottomAnchor, constant: 6),
            captionBackground.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            captionBackground.widthAnchor.constraint(lessThanOrEqualTo: photoView.widthAnchor),
            captionLabel.leadingAnchor.constraint(equalTo: captionBackground.leadingAnchor, constant: 5),
            captionLabel.trailingAnchor.constraint(equalTo: captionBackground.trailingAnchor, constant: -5),
            captionLabel.topAnchor.constraint(equalTo: captionBackground.topAnchor, constant: 1),
            captionLabel.bottomAnchor.constraint(equalTo: captionBackground.bottomAnchor, constant: -1),
        ])
        setPhotoAspect(3.0 / 2.0)
    }

    /// Called when VoiceOver or another assistive app presses this photo.
    var onActivate: (@MainActor () -> Void)?
    private(set) var representedStem: String?

    /// The whole frame stays visible so edge problems the AI flags can be checked from the grid.
    private func setPhotoAspect(_ aspect: CGFloat) {
        guard aspectConstraint?.multiplier != aspect else {
            return
        }
        aspectConstraint?.isActive = false
        aspectConstraint = photoView.widthAnchor.constraint(equalTo: photoView.heightAnchor, multiplier: aspect)
        aspectConstraint?.isActive = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        currentURL = nil
        onActivate = nil
        photoView.layer?.contents = nil
        placeholderView.isHidden = false
        isSelected = false
    }

    override var isSelected: Bool {
        didSet {
            updateSelectionAppearance()
        }
    }

    func configure(row: PhotoGridRow) {
        let url = row.asset.primaryFileURL
        currentURL = url
        representedStem = row.asset.captureStem
        captionLabel.stringValue = row.asset.captureStem

        var accessibilityParts = [row.asset.captureStem]
        if let evaluation = row.evaluation {
            verdictBadge.isHidden = evaluation.verdict == .review
            verdictBadge.image = Self.badgeImage(for: evaluation.verdict)
            verdictBadge.toolTip = verdictTooltip(evaluation)
            let rating = evaluation.starRating
            starsLabel.isHidden = rating == 0
            starsLabel.stringValue = " " + String(repeating: "★", count: rating) + " "
            starsLabel.toolTip = "\(rating) of 5 stars · press 0–5 to change"
            accessibilityParts.append(evaluation.verdict.title)
            if rating > 0 {
                accessibilityParts.append("\(rating) stars")
            }
            photoView.alphaValue = evaluation.verdict == .reject ? 0.4 : 1
        } else {
            verdictBadge.isHidden = true
            starsLabel.isHidden = true
            accessibilityParts.append("not culled yet")
            photoView.alphaValue = 1
        }

        if let badge = row.burstBadge {
            burstBadge.stringValue = "  \(badge)  "
            burstBadge.isHidden = false
            burstBadge.toolTip = row.evaluation?.isBurstChampion == true
                ? "AI Cull chose this as the strongest frame of its burst."
                : "One of several similar frames. Press B to keep this frame and reject the rest."
            accessibilityParts.append(badge)
        } else {
            burstBadge.isHidden = true
        }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.cell)
        view.setAccessibilityLabel(accessibilityParts.joined(separator: ", "))

        thumbnailTask?.cancel()
        thumbnailTask = Task { @MainActor [weak self, thumbnailCache] in
            guard let self else {
                return
            }
            let image = await thumbnailCache.image(for: url, maximumPixelSize: 512)
            guard !Task.isCancelled, self.currentURL == url else {
                return
            }
            self.photoView.layer?.contents = image
            self.placeholderView.isHidden = image != nil
            if let image, image.size.height > 0 {
                self.setPhotoAspect(image.size.width / image.size.height)
            }
        }
        updateSelectionAppearance()
    }

    private func verdictTooltip(_ evaluation: PhotoEvaluation) -> String {
        let reasons = evaluation.rejectReasons.filter { $0 != "manual" }
        if evaluation.gateResults.isEmpty && evaluation.scoreResults.isEmpty {
            return "\(evaluation.verdict.title) · marked by hand · press P, U, or X to change"
        }
        let score = String(format: "\(evaluation.verdict.title) · AI score %.2f", evaluation.weightedScore)
        guard !reasons.isEmpty else {
            return score
        }
        return "\(score) · " + reasons.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
    }

    private func updateSelectionAppearance() {
        selectionRing.isHidden = !isSelected
        view.setAccessibilitySelected(isSelected)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            selectionRing.layer?.borderColor = NSColor.controlAccentColor.cgColor
            photoView.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            captionBackground.layer?.backgroundColor = isSelected ? NSColor.controlAccentColor.cgColor : nil
        }
        captionLabel.textColor = isSelected ? .white : .secondaryLabelColor
        captionLabel.font = .systemFont(ofSize: 11, weight: isSelected ? .medium : .regular)
    }

    private static let badgeShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        return shadow
    }()

    /// Review is the undecided state, so only picks and rejects carry a badge.
    private static func badgeImage(for verdict: CullVerdict) -> NSImage? {
        let (symbol, fill): (String, NSColor)
        switch verdict {
        case .pick: (symbol, fill) = ("checkmark.circle.fill", .systemGreen)
        case .reject: (symbol, fill) = ("xmark.circle.fill", .systemRed)
        case .review: return nil
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            .applying(.init(paletteColors: [.white, fill]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: verdict.title)?
            .withSymbolConfiguration(configuration)
    }
}

/// Layer colors are resolved once, so views that set them re-resolve when light/dark mode changes.
@MainActor
final class AppearanceObservingView: NSView {
    var onAppearanceChange: (@MainActor () -> Void)?
    var onAccessibilityPress: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onAccessibilityPress else {
            return false
        }
        onAccessibilityPress()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
