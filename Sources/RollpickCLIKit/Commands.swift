import Darwin
import Foundation
import RollpickCore

private struct VerdictCounts: Codable {
    let pick: Int
    let review: Int
    let reject: Int
}

private struct ScanSummaryOutput: Codable {
    let assetCount: Int
    let burstCount: Int
    let verdicts: VerdictCounts
    let cacheHits: Int
    let apiCalls: Int
    let totalInputTokens: Int
    let totalOutputTokens: Int
    let totalCost: Double?
    let cacheEntryCount: Int
    let elapsedMilliseconds: Double
    let reportPath: String
    let cachePath: String
    let model: String
    let rubricVersion: String
}

private struct StarHistogramEntry: Codable {
    let stars: Int
    let count: Int
}

private struct EvaluationDigest: Codable {
    let stem: String
    let verdict: CullVerdict
    let starRating: Int
    let weightedScore: Double
    let rejectReasons: [String]
}

private struct ReportSummaryOutput: Codable {
    let verdicts: VerdictCounts
    let starHistogram: [StarHistogramEntry]
    let topPicks: [EvaluationDigest]
    let topRejects: [EvaluationDigest]
    let outputPath: String?
    let manualOverrideCount: Int
    let fit: ThresholdFit?
}

private struct SweepRow: Codable {
    let threshold: Double
    let precision: Double
    let recall: Double
    let f1: Double
}

private struct EvalCommandOutput: Codable {
    let metrics: EvalMetrics
    let sweep: [SweepRow]?
}

private struct BenchMeasurement {
    let fileURL: URL
    let format: AssetFormat
    let decodeMs: Double
    let encodeMs: Double
    let width: Int
    let height: Int
    let usedFallbackFullDecode: Bool
    let visionMs: Double?
}

private struct BenchFileOutput: Codable {
    let file: String
    let format: String
    let decodeMs: Double
    let encodeMs: Double
    let width: Int
    let height: Int
    let usedFallbackFullDecode: Bool
    let visionMs: Double?
}

private struct BenchFormatOutput: Codable {
    let format: String
    let count: Int
    let medianDecodeMs: Double
    let meanDecodeMs: Double
    let medianEncodeMs: Double
    let meanEncodeMs: Double
    let medianOutputWidth: Double
    let medianOutputHeight: Double
    let fallbackFullDecodeCount: Int
    let medianVisionMs: Double?
    let meanVisionMs: Double?
}

private struct BenchCommandOutput: Codable {
    let directory: String
    let maximumPixelSize: Int
    let assetCount: Int
    let formats: [BenchFormatOutput]
    let files: [BenchFileOutput]
}

private struct RubricValidationOutput: Codable {
    let path: String
    let version: String
    let model: String
    let resolution: String
    let hardGateCount: Int
    let qualityWeightedGateCount: Int
    let qualityWeightedGates: [String]
    let scoreDimensionCount: Int
    let scoreWeightSum: Double
    let thresholdPolicy: ThresholdPolicy
    let cacheableQuestionCount: Int
}

struct ScanProgressEvent: Codable, Equatable {
    struct Progress: Codable, Equatable {
        let completed: Int
        let total: Int
        let cacheHits: Int
        let apiCalls: Int
    }

    let progress: Progress

    init(engineProgress: CullEngine.Progress) {
        progress = Progress(
            completed: engineProgress.completed,
            total: engineProgress.total,
            cacheHits: engineProgress.cachedHits,
            apiCalls: engineProgress.apiCalls
        )
    }
}

private final class ScanProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let isEnabled: Bool
    private let emitsJSON: Bool
    private let total: Int
    private var latestProgress: CullEngine.Progress?
    private var lastRenderTime: TimeInterval?
    private var lastJSONRenderTime: TimeInterval?
    private var didRender = false
    private var didFinish = false

    init(isEnabled: Bool, emitsJSON: Bool, total: Int) {
        self.isEnabled = isEnabled
        self.emitsJSON = emitsJSON
        self.total = total
    }

    func record(_ progress: CullEngine.Progress) {
        lock.lock()
        latestProgress = progress
        let now = Date().timeIntervalSince1970
        var renderedLine: String?
        if isEnabled {
            let shouldRender = lastRenderTime.map { now - $0 >= 0.1 } ?? true
            if shouldRender {
                lastRenderTime = now
                didRender = true
                renderedLine = "\r" + line(for: progress) + "\u{1B}[0K"
            }
        }
        var renderedJSONLine: String?
        if emitsJSON {
            let shouldRenderJSON = lastJSONRenderTime.map { now - $0 >= 0.5 } ?? true
            if shouldRenderJSON {
                lastJSONRenderTime = now
                renderedJSONLine = Self.jsonLine(for: progress)
            }
        }
        lock.unlock()
        if let renderedLine {
            write(renderedLine)
        }
        if let renderedJSONLine {
            write(renderedJSONLine + "\n")
        }
    }

    func latest() -> CullEngine.Progress? {
        lock.lock()
        defer { lock.unlock() }
        return latestProgress
    }

    func finish(finalJSON: Bool = false) {
        lock.lock()
        let shouldClear = isEnabled && didRender
        let finalProgress = latestProgress ?? CullEngine.Progress(
            completed: total,
            total: total,
            cachedHits: 0,
            apiCalls: 0,
            totalInputTokens: 0,
            currentStem: nil
        )
        let finalJSONLine = finalJSON && emitsJSON && !didFinish ? Self.jsonLine(for: finalProgress) : nil
        didFinish = true
        didRender = false
        lock.unlock()
        if shouldClear {
            write("\r\u{1B}[2K")
        }
        if let finalJSONLine {
            write(finalJSONLine + "\n")
        }
    }

    private func line(for progress: CullEngine.Progress) -> String {
        let tokenCount = progress.totalInputTokens + progress.totalOutputTokens
        var line = "Scanning \(progress.completed)/\(progress.total)"
            + " | cache: \(progress.cachedHits)"
            + " | api: \(progress.apiCalls)"
            + " | tokens: \(groupedInteger(tokenCount))"
        if let currentStem = progress.currentStem, !currentStem.isEmpty {
            line += " | \(currentStem)"
        }
        return line
    }

    private func groupedInteger(_ value: Int) -> String {
        let sign = value < 0 ? "-" : ""
        var remaining = value.magnitude
        var groups: [String] = []
        while remaining >= 1_000 {
            groups.insert(String(format: "%03d", Int(remaining % 1_000)), at: 0)
            remaining /= 1_000
        }
        groups.insert(String(remaining), at: 0)
        return sign + groups.joined(separator: ",")
    }

    private static func jsonLine(for progress: CullEngine.Progress) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try! encoder.encode(ScanProgressEvent(engineProgress: progress))
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ string: String) {
        FileHandle.standardError.write(Data(string.utf8))
    }
}

enum CLICommands {
    static func scan(_ command: ScanCommand) async throws {
        let rootURL = try validatedDirectoryURL(command.directory)
        let maximumPixelSize = command.maximumPixelSize
        let burstGap = command.burstGap
        let decodeConcurrency = command.decodeConcurrency
        let networkConcurrency = command.networkConcurrency
        let burstEnabled = command.burst
        let rubric = try RubricResolver.load(path: command.rubric)
        let providerConfiguration = try ProviderCLI.scanConfiguration(
            for: command,
            rubricModel: rubric.model,
            dependencies: .live()
        )

        let started = ContinuousClock.now
        let assets = try DirectoryScanner().scan(rootURL: rootURL)

        let sessionStore = CLISession.store
        let cacheURL = command.cache.map { CLIPath.url($0) } ?? sessionStore.cacheURL
        let reportURL = command.report.map { CLIPath.url($0) } ?? sessionStore.sessionURL(for: rootURL)
        try FileManager.default.createDirectory(
            at: cacheURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let transport = URLSessionHTTPTransport(maximumConnectionsPerHost: networkConcurrency)
        let decisionsClient = DecisionsAPIClient(
            apiKey: providerConfiguration.key,
            baseURL: providerConfiguration.endpointURL,
            wireFormat: providerConfiguration.provider.wireFormat,
            endpointURL: providerConfiguration.endpointURL,
            authMode: providerConfiguration.provider.authMode,
            modelOverride: providerConfiguration.modelOverride,
            transport: transport
        )
        let answerCache = try SQLiteAnswerCache(path: cacheURL.path)
        let engine = CullEngine(
            renditionExtractor: ImageIORenditionExtractor(),
            decisionsClient: decisionsClient,
            answerCache: answerCache,
            featurePrintExtractor: burstEnabled ? VisionFeaturePrintExtractor() : nil,
            maxDecodeConcurrency: decodeConcurrency,
            maxNetworkConcurrency: networkConcurrency,
            maximumPixelSize: maximumPixelSize,
            enablesBurstChampionPass: burstEnabled
        )
        let manualOverrides = try manualOverridesToKeep(
            at: command.report == nil ? sessionStore.existingSessionURL(for: rootURL) : reportURL
        )
        let progressReporter = ScanProgressReporter(
            isEnabled: !command.json && !command.progressJson && isatty(STDERR_FILENO) != 0,
            emitsJSON: command.progressJson,
            total: assets.count
        )
        defer {
            progressReporter.finish()
        }
        let report = try await engine.scanAndCull(
            assets: assets,
            rubric: rubric,
            options: CullEngineOptions(
                enableBurstClustering: burstEnabled,
                burstClusterer: BurstClusterer(maxTimeGapSeconds: burstGap)
            )
        ) { progress in
            progressReporter.record(progress)
        }
        progressReporter.finish(finalJSON: true)
        let burstCount = Set(report.evaluations.compactMap(\.burstGroupID)).count
        let session = TriageSession(
            report: report,
            rubric: rubric,
            stemOrder: assets.map(\.captureStem),
            manualOverrides: manualOverrides
        )
        if let persisted = session.makePersistedSession() {
            try SessionReportStore.save(persisted, to: reportURL)
        } else {
            try CLIFormat.writeJSON(report, to: reportURL)
        }
        if command.report == nil {
            sessionStore.removeCopiesOutsideConfiguredLocation(folder: rootURL)
        }

        let elapsedMs = CLIFormat.milliseconds(started.duration(to: ContinuousClock.now))
        let cacheStats = await answerCache.stats()
        let progress = progressReporter.latest()
        let cacheHits = progress?.cachedHits ?? report.evaluations.reduce(0) { $0 + $1.cachedQuestionCount }
        let apiCalls = progress?.apiCalls ?? 0
        let totalInputTokens = progress?.totalInputTokens
            ?? report.evaluations.reduce(0) { $0 + ($1.tokenUsage?.totalInputTokens ?? 0) }
        let totalOutputTokens = progress?.totalOutputTokens
            ?? report.evaluations.reduce(0) { $0 + ($1.tokenUsage?.totalOutputTokens ?? 0) }
        let totalCost = progress?.totalCost
        let verdicts = verdictCounts(for: CullReport(
            model: report.model,
            rubricVersion: report.rubricVersion,
            generatedAt: report.generatedAt,
            evaluations: session.orderedEvaluations
        ))

        if command.json {
            try CLIFormat.printJSON(
                ScanSummaryOutput(
                    assetCount: assets.count,
                    burstCount: burstCount,
                    verdicts: verdicts,
                    cacheHits: cacheHits,
                    apiCalls: apiCalls,
                    totalInputTokens: totalInputTokens,
                    totalOutputTokens: totalOutputTokens,
                    totalCost: totalCost,
                    cacheEntryCount: cacheStats.entryCount,
                    elapsedMilliseconds: elapsedMs,
                    reportPath: reportURL.path,
                    cachePath: cacheURL.path,
                    model: report.model,
                    rubricVersion: report.rubricVersion
                )
            )
        } else {
            print("Scanned \(assets.count) asset(s) in \(CLIFormat.decimal(elapsedMs / 1_000, digits: 2))s")
            print("Report: \(reportURL.path)")
            print("Cache: \(cacheURL.path) (\(cacheStats.entryCount) entries)")
            print("Bursts: \(burstCount)")
            print("Picks: \(verdicts.pick)  Review: \(verdicts.review)  Rejects: \(verdicts.reject)")
            print(
                "Cache hits: \(cacheHits)  API calls: \(apiCalls)  Input tokens: \(totalInputTokens)  "
                    + "Output tokens: \(totalOutputTokens)  Cost: \(totalCost.map { CLIFormat.decimal($0, digits: 6) } ?? "unknown")"
            )
        }
    }

    static func rubricInit(_ command: RubricInitCommand) throws {
        guard let outputPath = command.outputPath else {
            print(DefaultRubric.json)
            return
        }
        let outputURL = CLIPath.url(outputPath)
        if !command.force, FileManager.default.fileExists(atPath: outputURL.path) {
            throw CLIError.runtime("rubric already exists at \(outputURL.path); pass --force to overwrite it")
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data((DefaultRubric.json + "\n").utf8).write(to: outputURL, options: .atomic)
        print("Wrote default rubric: \(outputURL.path)")
    }

    static func rubricValidate(_ command: RubricValidateCommand) throws {
        let rubricURL = CLIPath.url(command.path)
        let rubric: RubricConfig
        do {
            rubric = try RubricLoader.load(url: rubricURL)
        } catch {
            throw CLIError.invalidRubric(path: rubricURL.path, diagnostic: rubricLoadDiagnostic(error))
        }

        let qualityWeightedGates = rubric.hardGates.filter { ($0.qualityWeight ?? 0) > 0 }.map(\.id)
        let scoreWeightSum = rubric.aestheticScores.reduce(0) { $0 + $1.weight }
        let output = RubricValidationOutput(
            path: rubricURL.path,
            version: rubric.version,
            model: rubric.model,
            resolution: rubric.resolution.rawValue,
            hardGateCount: rubric.hardGates.count,
            qualityWeightedGateCount: qualityWeightedGates.count,
            qualityWeightedGates: qualityWeightedGates,
            scoreDimensionCount: rubric.aestheticScores.count,
            scoreWeightSum: scoreWeightSum,
            thresholdPolicy: rubric.thresholds,
            cacheableQuestionCount: RubricLoader.questionCacheKeys(for: rubric).count
        )

        if command.json {
            try CLIFormat.printJSON(output)
        } else {
            print("Rubric valid: \(rubricURL.path)")
            print("Version: \(rubric.version)  Model: \(rubric.model)  Resolution: \(rubric.resolution.rawValue)")
            let gateList = qualityWeightedGates.isEmpty ? "(none)" : qualityWeightedGates.joined(separator: ", ")
            print("Hard gates: \(rubric.hardGates.count) total; quality-weighted (\(qualityWeightedGates.count)): \(gateList)")
            print("Score dimensions: \(rubric.aestheticScores.count); weight sum: \(CLIFormat.decimal(scoreWeightSum))")
            let thresholds = rubric.thresholds
            let cutoffs = thresholds.starCutoffs
            print(
                "Thresholds: hardReject=\(CLIFormat.decimal(thresholds.hardRejectThreshold))"
                    + " minConfidence=\(CLIFormat.decimal(thresholds.minConfidence))"
                    + " pickMin=\(CLIFormat.decimal(thresholds.pickMinScore))"
                    + " reviewMin=\(CLIFormat.decimal(thresholds.reviewMinScore))"
                    + " starCutoffs=1:\(CLIFormat.decimal(cutoffs.one)),2:\(CLIFormat.decimal(cutoffs.two)),"
                    + "3:\(CLIFormat.decimal(cutoffs.three)),4:\(CLIFormat.decimal(cutoffs.four)),5:\(CLIFormat.decimal(cutoffs.five))"
            )
            print("Cacheable questions: \(output.cacheableQuestionCount)")
        }
    }

    private static func rubricLoadDiagnostic(_ error: Error) -> String {
        if let rubricError = error as? RubricLoaderError, let description = rubricError.errorDescription {
            return description
        }
        if let decodingError = error as? DecodingError {
            switch decodingError {
            case let .keyNotFound(key, context):
                return "missing required field '\(key.stringValue)' at \(decodingLocation(context))"
            case let .typeMismatch(_, context):
                return "type mismatch at \(decodingLocation(context)): \(context.debugDescription)"
            case let .valueNotFound(_, context):
                return "missing value at \(decodingLocation(context)): \(context.debugDescription)"
            case let .dataCorrupted(context):
                return "malformed JSON at \(decodingLocation(context)): \(context.debugDescription)"
            @unknown default:
                return error.localizedDescription
            }
        }
        if let localizedError = error as? LocalizedError, let description = localizedError.errorDescription {
            return description
        }
        return error.localizedDescription
    }

    private static func decodingLocation(_ context: DecodingError.Context) -> String {
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? "root" : path
    }

    static func report(_ command: ReportCommand) throws {
        let loaded = try TriageSessionSupport.load(reportInput: command.reportPath, rubricPath: command.rubric)
        if let scored = loaded.session.scoredRubricFingerprint, scored != RubricFingerprint.make(for: loaded.session.rubric) {
            throw CLIError.usage("this session was scored with a different rubric; pass --rubric with the rubric used for the scan")
        }
        var session = loaded.session
        if command.reset {
            session.resetThresholds()
        } else {
            session.updateThresholds(
                hardReject: command.hardReject ?? session.thresholds.hardRejectThreshold,
                pick: command.pickMin ?? session.thresholds.pickMinScore,
                review: command.reviewMin ?? session.thresholds.reviewMinScore,
                minConfidence: command.minConfidence ?? session.thresholds.minConfidence
            )
        }
        var fit: ThresholdFit?
        if command.fitToMarks {
            fit = session.fitThresholdsToMarks()
            guard fit != nil else {
                throw CLIError.usage("--fit-to-marks needs at least one photo marked Pick and one marked Review or Reject")
            }
        }
        let updatedSession: PersistedCullSession
        if let madeSession = session.makePersistedSession() {
            updatedSession = madeSession
        } else {
            guard loaded.persisted.evaluations.isEmpty,
                (loaded.persisted.baseEvaluations ?? []).isEmpty,
                (loaded.persisted.manualOverrides ?? [:]).isEmpty
            else {
                throw CLIError.runtime("session at \(loaded.url.path) has no effective evaluations")
            }
            updatedSession = PersistedCullSession(
                model: loaded.persisted.model,
                rubricVersion: loaded.persisted.rubricVersion,
                generatedAt: loaded.persisted.generatedAt,
                evaluations: [],
                thresholds: session.thresholds,
                rubricFingerprint: RubricFingerprint.make(for: session.rubric)
            )
        }

        let outputURL: URL?
        if command.write {
            try loaded.write(updatedSession)
            outputURL = loaded.writeURL
        } else if let out = command.out {
            outputURL = CLIPath.url(out)
            try SessionReportStore.save(updatedSession, to: CLIPath.url(out))
        } else {
            outputURL = nil
        }

        let updatedReport = CullReport(
            model: updatedSession.model,
            rubricVersion: updatedSession.rubricVersion,
            generatedAt: updatedSession.generatedAt,
            evaluations: updatedSession.evaluations
        )
        let verdicts = verdictCounts(for: updatedReport)
        let starHistogram = starHistogramEntries(for: updatedReport)
        let topPicks = digests(
            updatedReport.evaluations.filter { $0.verdict == .pick }.sorted { lhs, rhs in
                if lhs.weightedScore != rhs.weightedScore {
                    return lhs.weightedScore > rhs.weightedScore
                }
                return lhs.stem < rhs.stem
            }.prefix(5)
        )
        let topRejects = digests(
            updatedReport.evaluations.filter { $0.verdict == .reject }.sorted { lhs, rhs in
                if lhs.weightedScore != rhs.weightedScore {
                    return lhs.weightedScore > rhs.weightedScore
                }
                return lhs.stem < rhs.stem
            }.prefix(5)
        )
        let manualOverrideCount = updatedSession.manualOverrides?.count ?? 0

        if command.json {
            try CLIFormat.printJSON(
                ReportSummaryOutput(
                    verdicts: verdicts,
                    starHistogram: starHistogram,
                    topPicks: topPicks,
                    topRejects: topRejects,
                    outputPath: outputURL?.path,
                    manualOverrideCount: manualOverrideCount,
                    fit: fit
                )
            )
        } else {
            print("Verdicts: picks \(verdicts.pick), review \(verdicts.review), rejects \(verdicts.reject)")
            print("Stars: \(starHistogram.map { "\($0.stars):\($0.count)" }.joined(separator: " "))")
            print("Manual overrides: \(manualOverrideCount)")
            if let fit {
                print(
                    "Fitted to your marks: pick ≥ \(CLIFormat.decimal(fit.thresholds.pickMinScore, digits: 2)),"
                        + " review ≥ \(CLIFormat.decimal(fit.thresholds.reviewMinScore, digits: 2))"
                        + " · agrees with \(fit.agreeingMarks) of \(fit.markCount) marks (was \(fit.agreeingMarksBefore))"
                )
            }
            printDigestSection(title: "Top picks", digests: topPicks)
            printDigestSection(title: "Top rejects", digests: topRejects)
            if let outputURL {
                print("Updated session: \(outputURL.path)")
            } else {
                print("Updated session not written; pass --write or --out <path> to save it")
            }
        }
    }

    static func apply(_ command: ApplyCommand) async throws {
        let reportURL = TriageSessionSupport.reportURL(for: command.reportPath)
        let report = try loadReport(at: reportURL)
        let assetRootURL = try command.assetRoot.map(validatedDirectoryURL)
            ?? TriageSessionSupport.photoFolder(for: command.reportPath)
        let assets = try DirectoryScanner().scan(rootURL: assetRootURL)
        let options = ApplyOptions(
            writeXMP: command.xmp,
            embedJPEGXMP: false,
            writeFinderTags: command.finderTags,
            writePhotoKitRatings: command.photos,
            dryRun: !command.yes
        )
        let summary = await ApplyCoordinator().apply(
            evaluations: report.evaluations,
            assets: assets,
            options: options
        )

        if command.json {
            try CLIFormat.printJSON(summary)
        } else {
            print(summary.dryRun ? "Apply preview (dry-run)" : "Apply results")
            print("Asset root: \(assetRootURL.path)")
            print(
                "Actions: \(summary.plannedCount) planned, \(summary.appliedCount) written, "
                    + "\(summary.skippedCount) skipped, \(summary.failedCount) failed"
            )
            if summary.actions.isEmpty {
                print("No output actions selected; pass --xmp, --finder-tags, or --photos")
            }
            for action in summary.actions.prefix(12) {
                let destination = action.destinationURL?.path ?? "-"
                let state = action.didWrite ? "written" : (summary.dryRun ? "planned" : "not written")
                print("  \(CLIFormat.padded(action.kind.rawValue, width: 20)) \(CLIFormat.padded(state, width: 11)) \(destination)")
                if let message = action.message, !message.isEmpty {
                    print("      \(message)")
                }
            }
            if summary.actions.count > 12 {
                print("  ... \(summary.actions.count - 12) more action(s)")
            }
            if !summary.errors.isEmpty {
                print("Errors:")
                for error in summary.errors.prefix(10) {
                    print("  \(error)")
                }
                if summary.errors.count > 10 {
                    print("  ... \(summary.errors.count - 10) more error(s)")
                }
            }
        }

        if !summary.errors.isEmpty || summary.failedCount != 0 {
            throw CLIError.applyFailed
        }
    }

    static func evaluate(_ command: EvalCommand) throws {
        let runner = EvalRunner()
        let manifest = try runner.loadManifest(url: CLIPath.url(command.manifestPath))
        let report = try loadReport(at: CLIPath.url(command.reportPath))
        let metrics = runner.evaluate(manifest: manifest, report: report)
        var sweepRows: [SweepRow]?
        if command.sweep {
            let rubric = try RubricResolver.load(path: command.rubric)
            sweepRows = runner.sweepThresholds(manifest: manifest, report: report, rubric: rubric).map {
                SweepRow(threshold: $0.threshold, precision: $0.precision, recall: $0.recall, f1: $0.f1)
            }
        }

        if command.json {
            try CLIFormat.printJSON(EvalCommandOutput(metrics: metrics, sweep: sweepRows))
        } else {
            print("ROC-AUC: \(CLIFormat.decimal(metrics.auc))")
            print(
                "Precision: \(CLIFormat.decimal(metrics.precision))  Recall: \(CLIFormat.decimal(metrics.recall))  "
                    + "F1: \(CLIFormat.decimal(metrics.f1))  Accuracy: \(CLIFormat.decimal(metrics.accuracy))"
            )
            print("Confusion matrix:")
            print("  TP \(metrics.confusionMatrix.truePositives)  FP \(metrics.confusionMatrix.falsePositives)")
            print("  FN \(metrics.confusionMatrix.falseNegatives)  TN \(metrics.confusionMatrix.trueNegatives)")
            print("Positive probability histogram:")
            for line in CLIFormat.histogramLines(
                edges: metrics.probabilityHistogram.binEdges,
                counts: metrics.probabilityHistogram.positiveCounts
            ) {
                print(line)
            }
            print("Negative probability histogram:")
            for line in CLIFormat.histogramLines(
                edges: metrics.probabilityHistogram.binEdges,
                counts: metrics.probabilityHistogram.negativeCounts
            ) {
                print(line)
            }
            printIDSection(title: "Top false positives", ids: metrics.falsePositives)
            printIDSection(title: "Top false negatives", ids: metrics.falseNegatives)
            if let sweepRows {
                print("Threshold sweep:")
                print("  threshold  precision  recall  f1")
                for row in sweepRows {
                    print(
                        "  \(CLIFormat.padded(CLIFormat.decimal(row.threshold), width: 10))"
                            + " \(CLIFormat.padded(CLIFormat.decimal(row.precision), width: 10))"
                            + " \(CLIFormat.padded(CLIFormat.decimal(row.recall), width: 7))"
                            + " \(CLIFormat.decimal(row.f1))"
                    )
                }
            }
        }
    }

    static func bench(_ command: BenchCommand) async throws {
        let rootURL = try validatedDirectoryURL(command.directory)
        let maximumPixelSize = command.maximumPixelSize
        let limit = command.limit
        var assets = try DirectoryScanner().scan(rootURL: rootURL)
        if let limit {
            assets = Array(assets.prefix(limit))
        }
        guard !assets.isEmpty else {
            throw CLIError.runtime("no supported image assets found in \(rootURL.path)")
        }

        var fileURLs: [URL] = []
        var seenFileURLs: Set<URL> = []
        for asset in assets {
            for fileURL in asset.allFileURLs where seenFileURLs.insert(fileURL).inserted {
                fileURLs.append(fileURL)
            }
        }

        let extractor = ImageIORenditionExtractor()
        let visionExtractor = VisionFeaturePrintExtractor()
        let benchmarkVision = command.vision
        var measurements: [BenchMeasurement] = []
        for fileURL in fileURLs {
            let fileAsset = LogicalAsset(
                captureStem: fileURL.deletingPathExtension().lastPathComponent,
                primaryFileURL: fileURL,
                fileSizeBytes: 0
            )
            let rendition: RenditionResult
            do {
                rendition = try await extractor.extractRendition(for: fileAsset, maximumPixelSize: maximumPixelSize)
            } catch {
                throw CLIError.runtime("rendition failed for \(fileURL.lastPathComponent): \(error.localizedDescription)")
            }
            var visionMs: Double?
            if benchmarkVision {
                let started = ContinuousClock.now
                do {
                    _ = try await visionExtractor.featurePrint(forJPEGData: rendition.jpegData)
                } catch {
                    throw CLIError.runtime("Vision FeaturePrint failed for \(fileURL.lastPathComponent): \(error.localizedDescription)")
                }
                visionMs = CLIFormat.milliseconds(started.duration(to: ContinuousClock.now))
            }
            measurements.append(
                BenchMeasurement(
                    fileURL: fileURL,
                    format: fileAsset.primaryFormat,
                    decodeMs: rendition.decodeMs,
                    encodeMs: rendition.encodeMs,
                    width: rendition.width,
                    height: rendition.height,
                    usedFallbackFullDecode: rendition.usedFallbackFullDecode,
                    visionMs: visionMs
                )
            )
        }

        let rows = Dictionary(grouping: measurements) { $0.format }.map { format, rows in
            benchOutput(for: format, measurements: rows)
        }.sorted { $0.format < $1.format }
        if command.json {
            try CLIFormat.printJSON(
                BenchCommandOutput(
                    directory: rootURL.path,
                    maximumPixelSize: maximumPixelSize,
                    assetCount: measurements.count,
                    formats: rows,
                    files: measurements.map { measurement in
                        BenchFileOutput(
                            file: measurement.fileURL.path,
                            format: measurement.format.rawValue,
                            decodeMs: measurement.decodeMs,
                            encodeMs: measurement.encodeMs,
                            width: measurement.width,
                            height: measurement.height,
                            usedFallbackFullDecode: measurement.usedFallbackFullDecode,
                            visionMs: measurement.visionMs
                        )
                    }
                )
            )
        } else {
            print("Benchmarked \(measurements.count) asset(s) at max pixel size \(maximumPixelSize)")
            for row in rows {
                var line = "\(row.format): count=\(row.count)"
                    + " decodeMedianMs=\(CLIFormat.decimal(row.medianDecodeMs))"
                    + " decodeMeanMs=\(CLIFormat.decimal(row.meanDecodeMs))"
                    + " encodeMedianMs=\(CLIFormat.decimal(row.medianEncodeMs))"
                    + " encodeMeanMs=\(CLIFormat.decimal(row.meanEncodeMs))"
                    + " output=\(Int(row.medianOutputWidth))x\(Int(row.medianOutputHeight))"
                    + " fallbackFullDecode=\(row.fallbackFullDecodeCount)"
                if let medianVisionMs = row.medianVisionMs, let meanVisionMs = row.meanVisionMs {
                    line += " visionMedianMs=\(CLIFormat.decimal(medianVisionMs))"
                        + " visionMeanMs=\(CLIFormat.decimal(meanVisionMs))"
                }
                print(line)
            }
        }
    }

    static func validatedDirectoryURL(_ path: String) throws -> URL {
        let url = CLIPath.url(path)
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError.runtime("directory does not exist or is not a directory: \(url.path)")
        }
        return url
    }

    /// Manual marks in the session a scan is about to replace. An unreadable session stops the scan rather than
    /// silently discarding the marks in it.
    private static func manualOverridesToKeep(at url: URL?) throws -> [String: ManualTriageOverride] {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return [:]
        }
        do {
            return try SessionReportStore.load(url: url).manualOverrides ?? [:]
        } catch {
            throw CLIError.runtime(
                "could not read the existing session at \(url.path) to keep its manual marks: \(error.localizedDescription); move it aside to start fresh"
            )
        }
    }

    static func loadReport(at url: URL) throws -> CullReport {
        do {
            return try JSONDecoder().decode(CullReport.self, from: Data(contentsOf: url))
        } catch {
            throw CLIError.runtime("could not decode CullReport at \(url.path): \(error.localizedDescription)")
        }
    }

    private static func verdictCounts(for report: CullReport) -> VerdictCounts {
        VerdictCounts(pick: report.pickCount, review: report.reviewCount, reject: report.rejectCount)
    }

    private static func starHistogramEntries(for report: CullReport) -> [StarHistogramEntry] {
        var counts: [Int: Int] = [:]
        for evaluation in report.evaluations {
            counts[evaluation.starRating, default: 0] += 1
        }
        return counts.keys.sorted().map { stars in
            StarHistogramEntry(stars: stars, count: counts[stars] ?? 0)
        }
    }

    private static func digests(_ evaluations: some Sequence<PhotoEvaluation>) -> [EvaluationDigest] {
        evaluations.map {
            EvaluationDigest(
                stem: $0.stem,
                verdict: $0.verdict,
                starRating: $0.starRating,
                weightedScore: $0.weightedScore,
                rejectReasons: $0.rejectReasons
            )
        }
    }

    private static func printDigestSection(title: String, digests: [EvaluationDigest]) {
        print("\(title):")
        guard !digests.isEmpty else {
            print("  (none)")
            return
        }
        for digest in digests {
            let reasons = digest.rejectReasons.isEmpty ? "" : " reasons=\(digest.rejectReasons.joined(separator: ","))"
            print(
                "  \(digest.stem) score=\(CLIFormat.decimal(digest.weightedScore)) stars=\(digest.starRating)"
                    + " verdict=\(digest.verdict.rawValue)\(reasons)"
            )
        }
    }

    private static func printIDSection(title: String, ids: [String]) {
        print("\(title):")
        guard !ids.isEmpty else {
            print("  (none)")
            return
        }
        for id in ids.prefix(10) {
            print("  \(id)")
        }
        if ids.count > 10 {
            print("  ... \(ids.count - 10) more")
        }
    }

    private static func benchOutput(for format: AssetFormat, measurements: [BenchMeasurement]) -> BenchFormatOutput {
        let visionValues = measurements.compactMap(\.visionMs)
        return BenchFormatOutput(
            format: format.rawValue,
            count: measurements.count,
            medianDecodeMs: median(measurements.map(\.decodeMs)),
            meanDecodeMs: mean(measurements.map(\.decodeMs)),
            medianEncodeMs: median(measurements.map(\.encodeMs)),
            meanEncodeMs: mean(measurements.map(\.encodeMs)),
            medianOutputWidth: median(measurements.map { Double($0.width) }),
            medianOutputHeight: median(measurements.map { Double($0.height) }),
            fallbackFullDecodeCount: measurements.count { $0.usedFallbackFullDecode },
            medianVisionMs: visionValues.isEmpty ? nil : median(visionValues),
            meanVisionMs: visionValues.isEmpty ? nil : mean(visionValues)
        )
    }

    private static func median(_ values: [Double]) -> Double {
        let sortedValues = values.sorted()
        guard !sortedValues.isEmpty else {
            return 0
        }
        let middle = sortedValues.count / 2
        if sortedValues.count.isMultiple(of: 2) {
            return (sortedValues[middle - 1] + sortedValues[middle]) / 2
        }
        return sortedValues[middle]
    }

    private static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else {
            return 0
        }
        return values.reduce(0, +) / Double(values.count)
    }
}
