import AppKit
import RollpickCore

/// Large view of the selected photo inside the main window. It mirrors the grid selection, so marking,
/// undo, auto-advance and the inspector all keep working while it is open.
@MainActor
final class PhotoViewerView: NSView {
    static let displayPixelSize = 2048

    private let imageView = NSImageView()
    private let infoBar = NSVisualEffectView()
    private let positionLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let verdictLabel = NSTextField(labelWithString: "")
    private let starsLabel = NSTextField(labelWithString: "")
    private let reasonLabel = NSTextField(labelWithString: "")
    private var loadTask: Task<Void, Never>?
    private var shownURL: URL?

    var onClose: (@MainActor () -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Photo viewer")

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.translatesAutoresizingMaskIntoConstraints = false
        // A full-size rendition must never push the window larger; the photo scales into whatever space there is.
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            imageView.setContentCompressionResistancePriority(.init(1), for: orientation)
            imageView.setContentHuggingPriority(.init(1), for: orientation)
        }
        addSubview(imageView)

        infoBar.material = .hudWindow
        infoBar.blendingMode = .withinWindow
        infoBar.state = .active
        infoBar.wantsLayer = true
        infoBar.layer?.cornerRadius = 15
        infoBar.layer?.masksToBounds = true
        infoBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(infoBar)

        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        positionLabel.textColor = .secondaryLabelColor
        verdictLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        starsLabel.font = .systemFont(ofSize: 12)
        reasonLabel.font = .systemFont(ofSize: 12)
        reasonLabel.textColor = .secondaryLabelColor
        reasonLabel.lineBreakMode = .byTruncatingTail
        reasonLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [nameLabel, positionLabel, Self.divider(), verdictLabel, starsLabel, reasonLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        infoBar.addSubview(stack)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            imageView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),
            imageView.bottomAnchor.constraint(equalTo: infoBar.topAnchor, constant: -12),

            infoBar.centerXAnchor.constraint(equalTo: centerXAnchor),
            infoBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            infoBar.heightAnchor.constraint(equalToConstant: 30),
            infoBar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            infoBar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            stack.leadingAnchor.constraint(equalTo: infoBar.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: infoBar.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),
        ])
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose?()
        } else {
            super.mouseDown(with: event)
        }
    }

    /// Shows `row`, reusing the grid thumbnail until the sharper rendition arrives; `neighbors` are prefetched.
    func show(_ row: PhotoGridRow, position: Int, count: Int, neighbors: [URL]) {
        nameLabel.stringValue = row.asset.captureStem
        positionLabel.stringValue = "\(position + 1) of \(count)"
        configureVerdict(row.evaluation)

        let url = row.asset.primaryFileURL
        guard url != shownURL else {
            return
        }
        shownURL = url
        loadTask?.cancel()
        let cache = ThumbnailCache.shared
        imageView.image = cache.cachedImage(for: url, maximumPixelSize: 512)
        loadTask = Task { @MainActor [weak self] in
            let image = await cache.image(for: url, maximumPixelSize: Self.displayPixelSize)
            guard !Task.isCancelled, let self, self.shownURL == url, let image else {
                return
            }
            self.imageView.image = image
            for neighbor in neighbors {
                _ = await cache.image(for: neighbor, maximumPixelSize: Self.displayPixelSize)
            }
        }
        setAccessibilityLabel("Photo viewer, \(row.asset.captureStem), \(position + 1) of \(count)")
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        shownURL = nil
        imageView.image = nil
    }

    private func configureVerdict(_ evaluation: PhotoEvaluation?) {
        guard let evaluation else {
            verdictLabel.stringValue = "Not culled"
            verdictLabel.textColor = .secondaryLabelColor
            starsLabel.isHidden = true
            reasonLabel.isHidden = true
            return
        }
        verdictLabel.stringValue = evaluation.verdict.title
        verdictLabel.textColor = switch evaluation.verdict {
        case .pick: .systemGreen
        case .review: .labelColor
        case .reject: .systemRed
        }
        starsLabel.isHidden = false
        starsLabel.stringValue = String(repeating: "★", count: evaluation.starRating)
            + String(repeating: "☆", count: 5 - evaluation.starRating)
        let reasons = evaluation.rejectReasons.filter { $0 != "manual" }.map(PhotoEvaluation.displayName(forReason:))
        reasonLabel.stringValue = reasons.joined(separator: ", ")
        reasonLabel.isHidden = reasons.isEmpty
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
    }

    private static func divider() -> NSView {
        let view = NSBox()
        view.boxType = .separator
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 14).isActive = true
        return view
    }
}

extension PhotoEvaluation {
    /// Plain-language name for a reject reason id such as `unintended_blur`.
    static func displayName(forReason id: String) -> String {
        switch id {
        case "low_score": return "Low overall score"
        default:
            let words = id.replacingOccurrences(of: "_", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }
}
