import AppKit
import RollpickCore

@MainActor
final class PhotoGridItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("PhotoGridItem")

    private var thumbnailCache: ThumbnailCache { .shared }
    private let imageContainer = NSView()
    private let photoImageView = NSImageView()
    private let placeholderView = NSImageView()
    private let verdictPill = NSTextField(labelWithString: "")
    private let starsLabel = NSTextField(labelWithString: "")
    private let burstLabel = NSTextField(labelWithString: "")
    private let captionBar = NSView()
    private let captionLabel = NSTextField(labelWithString: "")
    private var thumbnailTask: Task<Void, Never>?
    private var currentURL: URL?

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 250))
        view.wantsLayer = true

        imageContainer.wantsLayer = true
        imageContainer.layer?.cornerRadius = 8
        imageContainer.layer?.masksToBounds = true
        imageContainer.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        imageContainer.layer?.borderWidth = 1
        imageContainer.layer?.borderColor = NSColor.separatorColor.cgColor
        imageContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(imageContainer)

        photoImageView.imageScaling = .scaleProportionallyUpOrDown
        photoImageView.imageAlignment = .alignCenter
        photoImageView.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.addSubview(photoImageView)

        placeholderView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 28, weight: .light))
        placeholderView.contentTintColor = .tertiaryLabelColor
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.addSubview(placeholderView)

        captionBar.wantsLayer = true
        captionBar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        captionBar.translatesAutoresizingMaskIntoConstraints = false
        imageContainer.addSubview(captionBar)

        captionLabel.font = .systemFont(ofSize: 11, weight: .medium)
        captionLabel.textColor = .white
        captionLabel.lineBreakMode = .byTruncatingMiddle
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionBar.addSubview(captionLabel)

        configureBadge(verdictPill)
        configureBadge(starsLabel)
        configureBadge(burstLabel)
        for overlayBadge in [starsLabel, burstLabel] {
            overlayBadge.textColor = .white
            overlayBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        }
        starsLabel.textColor = .systemYellow
        imageContainer.addSubview(verdictPill)
        imageContainer.addSubview(starsLabel)
        imageContainer.addSubview(burstLabel)

        NSLayoutConstraint.activate([
            imageContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            imageContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            imageContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            imageContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),

            photoImageView.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            photoImageView.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            photoImageView.topAnchor.constraint(equalTo: imageContainer.topAnchor),
            photoImageView.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor),

            placeholderView.centerXAnchor.constraint(equalTo: imageContainer.centerXAnchor),
            placeholderView.centerYAnchor.constraint(equalTo: imageContainer.centerYAnchor, constant: -10),

            captionBar.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor),
            captionBar.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor),
            captionBar.bottomAnchor.constraint(equalTo: imageContainer.bottomAnchor),
            captionBar.heightAnchor.constraint(equalToConstant: 28),

            captionLabel.leadingAnchor.constraint(equalTo: captionBar.leadingAnchor, constant: 8),
            captionLabel.trailingAnchor.constraint(equalTo: captionBar.trailingAnchor, constant: -8),
            captionLabel.centerYAnchor.constraint(equalTo: captionBar.centerYAnchor),

            verdictPill.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor, constant: 8),
            verdictPill.topAnchor.constraint(equalTo: imageContainer.topAnchor, constant: 8),
            verdictPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 54),
            verdictPill.heightAnchor.constraint(equalToConstant: 20),

            starsLabel.trailingAnchor.constraint(equalTo: imageContainer.trailingAnchor, constant: -8),
            starsLabel.topAnchor.constraint(equalTo: imageContainer.topAnchor, constant: 8),
            starsLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            starsLabel.heightAnchor.constraint(equalToConstant: 20),

            burstLabel.leadingAnchor.constraint(equalTo: imageContainer.leadingAnchor, constant: 8),
            burstLabel.bottomAnchor.constraint(equalTo: captionBar.topAnchor, constant: -8),
            burstLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
            burstLabel.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        currentURL = nil
        photoImageView.image = nil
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
            verdictPill.isHidden = false
            verdictPill.stringValue = "  \(evaluation.verdict.title)  "
            verdictPill.layer?.backgroundColor = color(for: evaluation.verdict).cgColor
            verdictPill.textColor = evaluation.verdict == .reject ? .white : .black
            verdictPill.toolTip = verdictTooltip(evaluation)
            let rating = evaluation.starRating
            starsLabel.isHidden = rating == 0
            starsLabel.stringValue = " " + String(repeating: "★", count: rating) + " "
            starsLabel.toolTip = "\(rating) of 5 stars · press 0–5 to change"
            accessibilityParts.append(evaluation.verdict.title)
            if rating > 0 {
                accessibilityParts.append("\(rating) stars")
            }
            imageContainer.alphaValue = evaluation.verdict == .reject ? 0.55 : 1
        } else {
            verdictPill.isHidden = true
            starsLabel.isHidden = true
            accessibilityParts.append("not culled yet")
            imageContainer.alphaValue = 1
        }

        if let burstBadge = row.burstBadge {
            burstLabel.stringValue = "  \(burstBadge)  "
            burstLabel.isHidden = false
            burstLabel.toolTip = row.evaluation?.isBurstChampion == true
                ? "AI Cull chose this as the strongest frame of its burst."
                : "One of several similar frames. Press B to keep this frame and reject the rest."
            accessibilityParts.append(burstBadge)
        } else {
            burstLabel.isHidden = true
        }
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
            self.photoImageView.image = image
            self.placeholderView.isHidden = image != nil
        }
        updateSelectionAppearance()
    }

    private func verdictTooltip(_ evaluation: PhotoEvaluation) -> String {
        let reasons = evaluation.rejectReasons.filter { $0 != "manual" }
        if evaluation.gateResults.isEmpty && evaluation.scoreResults.isEmpty {
            return "Marked by hand · press P, U, or X to change"
        }
        let score = String(format: "AI score %.2f", evaluation.weightedScore)
        guard !reasons.isEmpty else {
            return score
        }
        return "\(score) · " + reasons.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
    }

    private func configureBadge(_ label: NSTextField) {
        label.font = .systemFont(ofSize: 10, weight: .bold)
        label.textColor = .black
        label.alignment = .center
        label.drawsBackground = false
        label.wantsLayer = true
        label.layer?.cornerRadius = 10
        label.layer?.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
    }

    private func updateSelectionAppearance() {
        imageContainer.layer?.borderWidth = isSelected ? 3 : 1
        imageContainer.layer?.borderColor = isSelected ? NSColor.controlAccentColor.cgColor : NSColor.separatorColor.cgColor
    }

    private func color(for verdict: CullVerdict) -> NSColor {
        switch verdict {
        case .pick: .systemGreen
        case .review: .systemYellow
        case .reject: .systemRed
        }
    }
}
