import Foundation
import Vision

public struct BurstGroup: Codable, Equatable, Sendable {
    public let id: String
    public let primaryFileURLs: [URL]
    public let startDate: Date?
    public let endDate: Date?
    public let count: Int

    public init(id: String, primaryFileURLs: [URL], startDate: Date?, endDate: Date?) {
        self.id = id
        self.primaryFileURLs = primaryFileURLs
        self.startDate = startDate
        self.endDate = endDate
        self.count = primaryFileURLs.count
    }
}

public enum BurstClusteringError: Error, Equatable, Sendable {
    case invalidSerializedFeaturePrint
}

public struct BurstClusterer: Codable, Equatable, Sendable {
    public let maxTimeGapSeconds: TimeInterval
    public let maxVisualDistance: Float?
    public let minBurstSize: Int

    public init(
        maxTimeGapSeconds: TimeInterval = 2.5,
        maxVisualDistance: Float? = 0.55,
        minBurstSize: Int = 2
    ) {
        self.maxTimeGapSeconds = max(0, maxTimeGapSeconds)
        self.maxVisualDistance = maxVisualDistance
        self.minBurstSize = max(1, minBurstSize)
    }

    public func cluster(
        assets inputAssets: [LogicalAsset],
        featurePrintsByPrimaryURL featurePrints: [URL: Data] = [:]
    ) throws -> (assets: [LogicalAsset], groups: [BurstGroup]) {
        let assets = inputAssets.sorted(by: isOrderedBefore)
        guard !assets.isEmpty else {
            return ([], [])
        }

        var observations: [URL: VNFeaturePrintObservation] = [:]
        if maxVisualDistance != nil {
            for (url, data) in featurePrints {
                guard let observation = try NSKeyedUnarchiver.unarchivedObject(
                    ofClass: VNFeaturePrintObservation.self,
                    from: data
                ) else {
                    throw BurstClusteringError.invalidSerializedFeaturePrint
                }
                observations[url] = observation
            }
        }

        var clusters: [[Int]] = []
        var currentCluster = [0]
        for index in 1..<assets.count {
            if try belongsToSameBurst(
                previous: assets[index - 1],
                current: assets[index],
                observations: observations
            ) {
                currentCluster.append(index)
            } else {
                clusters.append(currentCluster)
                currentCluster = [index]
            }
        }
        clusters.append(currentCluster)

        var burstIDByIndex: [Int: String] = [:]
        var groups: [BurstGroup] = []
        var burstNumber = 1
        for memberIndices in clusters where memberIndices.count >= minBurstSize {
            let id = String(format: "burst-%04d", burstNumber)
            burstNumber += 1
            for index in memberIndices {
                burstIDByIndex[index] = id
            }
            let memberAssets = memberIndices.map { assets[$0] }
            let dates = memberAssets.compactMap(\.captureDate)
            groups.append(
                BurstGroup(
                    id: id,
                    primaryFileURLs: memberAssets.map(\.primaryFileURL),
                    startDate: dates.min(),
                    endDate: dates.max()
                )
            )
        }

        let updatedAssets = assets.indices.map { index in
            copy(assets[index], burstGroupID: burstIDByIndex[index])
        }
        return (updatedAssets, groups)
    }

    private func belongsToSameBurst(
        previous: LogicalAsset,
        current: LogicalAsset,
        observations: [URL: VNFeaturePrintObservation]
    ) throws -> Bool {
        guard let previousDate = previous.captureDate,
            let currentDate = current.captureDate,
            abs(currentDate.timeIntervalSince(previousDate)) <= maxTimeGapSeconds
        else {
            return false
        }

        if let maxVisualDistance,
            let previousPrint = observations[previous.primaryFileURL],
            let currentPrint = observations[current.primaryFileURL]
        {
            var distance: Float = 0
            try previousPrint.computeDistance(&distance, to: currentPrint)
            return distance <= maxVisualDistance
        }
        return true
    }

    private func copy(_ asset: LogicalAsset, burstGroupID: String?) -> LogicalAsset {
        LogicalAsset(
            captureStem: asset.captureStem,
            primaryFileURL: asset.primaryFileURL,
            pairedRawFileURLs: asset.pairedRawFileURLs,
            pairedJPEGFileURLs: asset.pairedJPEGFileURLs,
            captureDate: asset.captureDate,
            cameraModel: asset.cameraModel,
            lensModel: asset.lensModel,
            burstGroupID: burstGroupID,
            fileSizeBytes: asset.fileSizeBytes
        )
    }

    private func isOrderedBefore(_ lhs: LogicalAsset, _ rhs: LogicalAsset) -> Bool {
        switch (lhs.captureDate, rhs.captureDate) {
        case let (leftDate?, rightDate?) where leftDate != rightDate:
            return leftDate < rightDate
        case (nil, .some):
            return true
        case (.some, nil):
            return false
        default:
            return lhs.primaryFileURL.path < rhs.primaryFileURL.path
        }
    }
}
