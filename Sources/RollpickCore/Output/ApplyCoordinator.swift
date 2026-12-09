import Foundation

public struct ApplyCoordinator: MetadataOutputWriter, Sendable {
    public let xmpMerger: XMPMerger
    public let finderTagWriter: FinderTagWriter
    public let photoKitAdapter: PhotoKitAdapter

    public init(
        xmpMerger: XMPMerger = XMPMerger(),
        finderTagWriter: FinderTagWriter = FinderTagWriter(),
        photoKitAdapter: PhotoKitAdapter = PhotoKitAdapter()
    ) {
        self.xmpMerger = xmpMerger
        self.finderTagWriter = finderTagWriter
        self.photoKitAdapter = photoKitAdapter
    }

    public func writeMetadata(
        _ update: XMPMetadataUpdate,
        for asset: LogicalAsset,
        options: ApplyOptions
    ) async throws -> [ApplyAction] {
        await makeActions(
            for: update,
            asset: asset,
            options: options,
            assetID: asset.captureStem,
            photoKitLocalIdentifier: nil
        )
    }

    public func apply(
        evaluations: [PhotoEvaluation],
        assets: [LogicalAsset],
        options: ApplyOptions
    ) async -> ApplySummary {
        let assetsByCaptureStem = Dictionary(assets.map { ($0.captureStem, $0) }, uniquingKeysWith: { first, _ in first })
        let assetsByPrimaryStem = Dictionary(
            assets.map { ($0.primaryFileURL.deletingPathExtension().lastPathComponent, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var actions: [ApplyAction] = []
        var errors: [String] = []
        for evaluation in evaluations {
            guard let asset = assetsByCaptureStem[evaluation.stem]
                ?? assetsByPrimaryStem[evaluation.stem]
                ?? assetsByPrimaryStem[evaluation.assetID]
                ?? assetsByCaptureStem[evaluation.assetID]
            else {
                let message = "No logical asset found for evaluation \(evaluation.assetID)"
                errors.append(message)
                actions.append(
                    ApplyAction(
                        assetID: evaluation.assetID,
                        kind: .skip,
                        didWrite: false,
                        message: message
                    )
                )
                continue
            }

            let update = metadataUpdate(for: evaluation)
            let assetActions = await makeActions(
                for: update,
                asset: asset,
                options: options,
                assetID: evaluation.assetID,
                photoKitLocalIdentifier: nil
            )
            actions.append(contentsOf: assetActions)
            if !options.dryRun {
                errors.append(contentsOf: assetActions.compactMap { action in
                    guard !action.didWrite, action.kind != .skip else {
                        return nil
                    }
                    return action.message
                })
            }
        }
        return ApplySummary(actions: actions, errors: errors, dryRun: options.dryRun)
    }

    private func makeActions(
        for update: XMPMetadataUpdate,
        asset: LogicalAsset,
        options: ApplyOptions,
        assetID: String,
        photoKitLocalIdentifier: String?
    ) async -> [ApplyAction] {
        var result: [ApplyAction] = []
        if options.writeXMP {
            result.append(contentsOf: xmpActions(update: update, asset: asset, options: options, assetID: assetID))
        }
        if options.embedJPEGXMP {
            result.append(contentsOf: jpegEmbeddingNotes(asset: asset, assetID: assetID, dryRun: options.dryRun))
        }
        if options.writeFinderTags {
            result.append(contentsOf: finderTagActions(update: update, asset: asset, options: options, assetID: assetID))
        }
        if options.writePhotoKitRatings, let rating = update.rating {
            if options.dryRun {
                result.append(
                    ApplyAction(
                        assetID: assetID,
                        kind: .writePhotoKitRating,
                        destinationURL: asset.primaryFileURL,
                        didWrite: false,
                        message: "dry-run: would write Photos rating \(rating)"
                    )
                )
            } else {
                result.append(
                    await photoKitAdapter.writeRating(
                        assetID: assetID,
                        starRating: rating,
                        localIdentifier: photoKitLocalIdentifier,
                        originalFilename: asset.primaryFileURL.lastPathComponent,
                        creationDate: asset.captureDate,
                        destinationURL: asset.primaryFileURL
                    )
                )
            }
        }
        return result
    }

    private func xmpActions(
        update: XMPMetadataUpdate,
        asset: LogicalAsset,
        options: ApplyOptions,
        assetID: String
    ) -> [ApplyAction] {
        xmpTargetFiles(for: asset).map { fileURL in
            let sidecarURL = xmpMerger.sidecarURL(for: fileURL)
            if options.dryRun {
                return ApplyAction(
                    assetID: assetID,
                    kind: .writeXMPSidecar,
                    destinationURL: sidecarURL,
                    didWrite: false,
                    message: "dry-run: would write XMP sidecar"
                )
            }
            do {
                try xmpMerger.writeSidecar(update: update, for: fileURL)
                return ApplyAction(
                    assetID: assetID,
                    kind: .writeXMPSidecar,
                    destinationURL: sidecarURL,
                    didWrite: true,
                    message: nil
                )
            } catch {
                return ApplyAction(
                    assetID: assetID,
                    kind: .writeXMPSidecar,
                    destinationURL: sidecarURL,
                    didWrite: false,
                    message: "XMP sidecar write failed: \(error.localizedDescription)"
                )
            }
        }
    }

    private func finderTagActions(
        update: XMPMetadataUpdate,
        asset: LogicalAsset,
        options: ApplyOptions,
        assetID: String
    ) -> [ApplyAction] {
        uniqueURLs(asset.allFileURLs).flatMap { fileURL in
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return [
                    ApplyAction(
                        assetID: assetID,
                        kind: .skip,
                        destinationURL: fileURL,
                        didWrite: false,
                        message: "Finder tags skipped: file does not exist"
                    )
                ]
            }
            guard let pickFlag = update.pickFlag else {
                return [
                    ApplyAction(
                        assetID: assetID,
                        kind: .skip,
                        destinationURL: fileURL,
                        didWrite: false,
                        message: "Finder tags skipped: update has no pick flag"
                    )
                ]
            }
            do {
                let verdict = verdict(for: pickFlag)
                let plan = try finderTagWriter.applyTags(
                    to: fileURL,
                    verdict: verdict,
                    colorLabel: update.colorLabel,
                    dryRun: options.dryRun
                )
                return [
                    ApplyAction(
                        assetID: assetID,
                        kind: .writeFinderTags,
                        destinationURL: fileURL,
                        didWrite: plan.didWrite,
                        message: options.dryRun ? "dry-run: planned Finder tags \(plan.plannedTags.joined(separator: ","))" : nil
                    )
                ]
            } catch {
                return [
                    ApplyAction(
                        assetID: assetID,
                        kind: .writeFinderTags,
                        destinationURL: fileURL,
                        didWrite: false,
                        message: "Finder tag write failed: \(error.localizedDescription)"
                    )
                ]
            }
        }
    }

    private func jpegEmbeddingNotes(asset: LogicalAsset, assetID: String, dryRun: Bool) -> [ApplyAction] {
        jpegFiles(for: asset).map { fileURL in
            ApplyAction(
                assetID: assetID,
                kind: .skip,
                destinationURL: fileURL,
                didWrite: false,
                message: dryRun
                    ? "dry-run: JPEG XMP embedding skipped; JPEG bytes would remain unchanged"
                    : "JPEG XMP embedding skipped; JPEG bytes left unchanged"
            )
        }
    }

    private func metadataUpdate(for evaluation: PhotoEvaluation) -> XMPMetadataUpdate {
        let pickFlag: PickFlag
        switch evaluation.verdict {
        case .pick:
            pickFlag = .pick
        case .review:
            pickFlag = .unflagged
        case .reject:
            pickFlag = .reject
        }
        let rating = evaluation.starRating == -1 || (0...5).contains(evaluation.starRating) ? evaluation.starRating : nil
        return XMPMetadataUpdate(
            rating: rating,
            pickFlag: pickFlag,
            colorLabel: evaluation.colorLabel,
            keywords: ["rollpick/\(evaluation.verdict.rawValue)"]
        )
    }

    private func verdict(for pickFlag: PickFlag) -> CullVerdict {
        switch pickFlag {
        case .pick:
            .pick
        case .reject:
            .reject
        case .unflagged:
            .review
        }
    }

    private func xmpTargetFiles(for asset: LogicalAsset) -> [URL] {
        let rawFiles = uniqueURLs(
            (asset.primaryFormat == .raw ? [asset.primaryFileURL] : []) + asset.pairedRawFileURLs.filter {
                AssetFormat(fileExtension: $0.pathExtension) == .raw
            }
        )
        return rawFiles.isEmpty ? [asset.primaryFileURL] : rawFiles
    }

    private func jpegFiles(for asset: LogicalAsset) -> [URL] {
        uniqueURLs(
            (asset.primaryFormat == .jpeg ? [asset.primaryFileURL] : []) + asset.pairedJPEGFileURLs.filter {
                AssetFormat(fileExtension: $0.pathExtension) == .jpeg
            }
        )
    }

    private func uniqueURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var result: [URL] = []
        for url in urls where seen.insert(url.standardizedFileURL.path).inserted {
            result.append(url)
        }
        return result
    }
}

public extension ApplySummary {
    var plannedCount: Int {
        actions.count { $0.kind != .skip }
    }

    var appliedCount: Int {
        writtenCount
    }

    var skippedCount: Int {
        actions.count { $0.kind == .skip }
    }

    var failedCount: Int {
        dryRun ? 0 : actions.count { !$0.didWrite && $0.kind != .skip }
    }
}
