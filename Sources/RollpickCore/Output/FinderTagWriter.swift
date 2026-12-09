import Foundation

public struct FinderTagPlan: Equatable, Sendable {
    public let fileURL: URL
    public let existingTags: [String]
    public let plannedTags: [String]
    public let addedTags: [String]
    public let removedTags: [String]
    public let didWrite: Bool

    public init(
        fileURL: URL,
        existingTags: [String],
        plannedTags: [String],
        addedTags: [String],
        removedTags: [String],
        didWrite: Bool
    ) {
        self.fileURL = fileURL
        self.existingTags = existingTags
        self.plannedTags = plannedTags
        self.addedTags = addedTags
        self.removedTags = removedTags
        self.didWrite = didWrite
    }
}

public struct FinderTagWriter: Sendable {
    public static let defaultManagedTagNames = [
        "Green",
        "Yellow",
        "Red",
        "Rollpick:Pick",
        "Rollpick:Review",
        "Rollpick:Reject",
    ]

    public static let defaultConfig = FinderTagConfig(
        pickTag: "Rollpick:Pick",
        reviewTag: "Rollpick:Review",
        rejectTag: "Rollpick:Reject"
    )

    public let config: FinderTagConfig
    public let managedTagNames: [String]

    public init(config: FinderTagConfig = FinderTagWriter.defaultConfig, managedTagNames: [String]? = nil) {
        self.config = config
        var managed = managedTagNames ?? Self.defaultManagedTagNames
        managed.append(contentsOf: [config.pickTag, config.reviewTag, config.rejectTag])
        if config.includeColorLabels {
            managed.append(contentsOf: MetadataColorLabel.allCases.map(Self.canonicalFinderTagName))
        }
        self.managedTagNames = Self.deduplicated(managed.filter { !$0.isEmpty })
    }

    public func tags(for fileURL: URL) throws -> [String] {
        try fileURL.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
    }

    public func plannedTags(
        existingTags: [String],
        verdict: CullVerdict,
        colorLabel: MetadataColorLabel? = nil
    ) -> [String] {
        let managed = Set(managedTagNames)
        let preservedUserTags = existingTags.filter { !managed.contains($0) }
        return Self.deduplicated(preservedUserTags + desiredTags(verdict: verdict, colorLabel: colorLabel))
    }

    @discardableResult
    public func applyTags(
        to fileURL: URL,
        verdict: CullVerdict,
        colorLabel: MetadataColorLabel? = nil,
        dryRun: Bool = false
    ) throws -> FinderTagPlan {
        let existingTags = try tags(for: fileURL)
        let plannedTags = plannedTags(existingTags: existingTags, verdict: verdict, colorLabel: colorLabel)
        if !dryRun, plannedTags != existingTags {
            try (fileURL as NSURL).setResourceValue(plannedTags, forKey: .tagNamesKey)
        }
        return FinderTagPlan(
            fileURL: fileURL,
            existingTags: existingTags,
            plannedTags: plannedTags,
            addedTags: plannedTags.filter { !existingTags.contains($0) },
            removedTags: existingTags.filter { !plannedTags.contains($0) },
            didWrite: !dryRun
        )
    }

    private func desiredTags(verdict: CullVerdict, colorLabel: MetadataColorLabel?) -> [String] {
        var tags: [String]
        switch verdict {
        case .pick:
            tags = [config.pickTag]
        case .review:
            tags = [config.reviewTag]
        case .reject:
            tags = [config.rejectTag]
        }
        if config.includeColorLabels, let colorLabel {
            tags.append(Self.canonicalFinderTagName(colorLabel))
        }
        return tags.filter { !$0.isEmpty }
    }

    private static func canonicalFinderTagName(_ label: MetadataColorLabel) -> String {
        switch label {
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .purple: "Purple"
        case .gray: "Gray"
        }
    }

    private static func deduplicated(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }
}
