import AppKit
import RollpickCore

@MainActor
final class PhotoGridItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("PhotoGridItem")
    /// Height of the filename row under each square thumbnail.
    static let captionHeight: CGFloat = 22

    private var thumbnailCache: ThumbnailCache { .shared }
    private let selectionRing = NSView()
    private let photoView = NSView()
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
        view = rootView

        selectionRing.wantsLayer = true
        selectionRing.layer?.cornerRadius = 9
        selectionRing.layer?.borderWidth = 3
        selectionRing.isHidden = true
        selectionRing.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(selectionRing)

        photoView.wantsLayer = true
        photoView.layer?.cornerRadius = 5
        photoView.layer?.masksToBounds = true
        photoView.layer?.contentsGravity = .resizeAspectFill
        photoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(photoView)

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
            badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            badge.layer?.cornerRadius = 8
            badge.layer?.masksToBounds = true
            badge.translatesAutoresizingMaskIntoConstraints = false
            photoView.addSubview(badge)
        }
        starsLabel.textColor = .systemYellow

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

        NSLayoutConstraint.activate([
            photoView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5),
            photoView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5),
            photoView.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            photoView.heightAnchor.constraint(equalTo: photoView.widthAnchor),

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

            captionBackground.topAnchor.constraint(equalTo: photoView.bottomAnchor, constant: 6),
            captionBackground.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            captionBackground.widthAnchor.constraint(lessThanOrEqualTo: photoView.widthAnchor),
            captionLabel.leadingAnchor.constraint(equalTo: captionBackground.leadingAnchor, constant: 5),
            captionLabel.trailingAnchor.constraint(equalTo: captionBackground.trailingAnchor, constant: -5),
            captionLabel.topAnchor.constraint(equalTo: captionBackground.topAnchor, constant: 1),
            captionLabel.bottomAnchor.constraint(equalTo: captionBackground.bottomAnchor, constant: -1),
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        currentURL = nil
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
        captionLabel.stringValue = row.asset.captureStem

        var accessibilityParts = [row.asset.captureStem]
        if let evaluation = row.evaluation {
            verdictBadge.isHidden = false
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
            photoView.alphaValue = evaluation.verdict == .reject ? 0.45 : 1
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
        view.setAccessibilityRole(.image)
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

    private static func badgeImage(for verdict: CullVerdict) -> NSImage? {
        let (symbol, glyph, fill): (String, NSColor, NSColor) = switch verdict {
        case .pick: ("checkmark.circle.fill", .white, .systemGreen)
        case .review: ("questionmark.circle.fill", .black, .systemYellow)
        case .reject: ("xmark.circle.fill", .white, .systemRed)
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
            .applying(.init(paletteColors: [glyph, fill]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: verdict.title)?
            .withSymbolConfiguration(configuration)
    }
}

/// Layer colors are resolved once, so views that set them re-resolve when light/dark mode changes.
@MainActor
final class AppearanceObservingView: NSView {
    var onAppearanceChange: (@MainActor () -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
