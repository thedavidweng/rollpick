import CryptoKit
import Foundation

public enum CullEngineError: Error, Equatable, Sendable {
    case incompleteResults
}

public struct CullEngineOptions: Codable, Equatable, Sendable {
    public let thresholds: ThresholdPolicy?
    public let enableBurstClustering: Bool
    public let burstClusterer: BurstClusterer?

    public init(
        thresholds: ThresholdPolicy? = nil,
        enableBurstClustering: Bool = false,
        burstClusterer: BurstClusterer? = nil
    ) {
        self.thresholds = thresholds
        self.enableBurstClustering = enableBurstClustering
        self.burstClusterer = burstClusterer
    }
}

public struct CullEngine: Sendable {
    public struct Progress: Codable, Equatable, Sendable {
        public let completed: Int
        public let total: Int
        public let cachedHits: Int
        public let apiCalls: Int
        public let totalInputTokens: Int
        public let currentStem: String?
        public let totalOutputTokens: Int
        public let totalCost: Double?

        public init(
            completed: Int,
            total: Int,
            cachedHits: Int,
            apiCalls: Int,
            totalInputTokens: Int,
            currentStem: String?,
            totalOutputTokens: Int = 0,
            totalCost: Double? = nil
        ) {
            self.completed = completed
            self.total = total
            self.cachedHits = cachedHits
            self.apiCalls = apiCalls
            self.totalInputTokens = totalInputTokens
            self.currentStem = currentStem
            self.totalOutputTokens = totalOutputTokens
            self.totalCost = totalCost
        }
    }

    public let maxDecodeConcurrency: Int
    public let maxNetworkConcurrency: Int
    public let maximumPixelSize: Int
    /// The preview size sent for scoring. It is part of every cache key, so the app and CLI must agree on it.
    public static let defaultMaximumPixelSize = 1_536
    public let apiVersion: String
    public let enablesBurstChampionPass: Bool

    private let renditionExtractor: any RenditionExtractor
    private let decisionsClient: DecisionsAPIClient
    private let answerCache: any AnswerCache
    private let featurePrintExtractor: (any FeaturePrintExtractor)?
    private let evaluator: DecisionEvaluator

    public init(
        renditionExtractor: any RenditionExtractor,
        decisionsClient: DecisionsAPIClient,
        answerCache: any AnswerCache,
        featurePrintExtractor: (any FeaturePrintExtractor)? = nil,
        evaluator: DecisionEvaluator = DecisionEvaluator(),
        maxDecodeConcurrency: Int = 4,
        maxNetworkConcurrency: Int = 16,
        maximumPixelSize: Int = CullEngine.defaultMaximumPixelSize,
        apiVersion: String = "v1beta",
        enablesBurstChampionPass: Bool = true
    ) {
        self.renditionExtractor = renditionExtractor
        self.decisionsClient = decisionsClient
        self.answerCache = answerCache
        self.featurePrintExtractor = featurePrintExtractor
        self.evaluator = evaluator
        self.maxDecodeConcurrency = max(1, maxDecodeConcurrency)
        self.maxNetworkConcurrency = max(1, maxNetworkConcurrency)
        self.maximumPixelSize = max(1, maximumPixelSize)
        self.apiVersion = apiVersion
        self.enablesBurstChampionPass = enablesBurstChampionPass
    }

    public func cull(
        assets: [LogicalAsset],
        rubric: RubricConfig,
        thresholds: ThresholdPolicy? = nil,
        progress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> CullReport {
        try await scanAndCull(
            assets: assets,
            rubric: rubric,
            options: CullEngineOptions(thresholds: thresholds),
            progress: progress
        )
    }

    public func scanAndCull(
        assets: [LogicalAsset],
        rubric: RubricConfig,
        options: CullEngineOptions = CullEngineOptions(),
        progress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> CullReport {
        try Task.checkCancellation()
        let decodeSemaphore = AsyncSemaphore(permits: maxDecodeConcurrency)
        let renditionProvider: @Sendable (LogicalAsset) async throws -> RenditionBox
        let assetsToEvaluate: [LogicalAsset]

        if options.enableBurstClustering {
            let clusterer = options.burstClusterer ?? BurstClusterer()
            let preparedRenditions = try await prepareRenditions(assets: assets, clusterer: clusterer)
            let featurePrints = preparedRenditions.compactMapValues { $0.featurePrint }
            assetsToEvaluate = try clusterer.cluster(
                assets: assets,
                featurePrintsByPrimaryURL: featurePrints
            ).assets
            renditionProvider = { asset in
                guard let prepared = preparedRenditions[asset.primaryFileURL] else {
                    throw CullEngineError.incompleteResults
                }
                return prepared.rendition
            }
        } else {
            assetsToEvaluate = assets
            renditionProvider = { asset in
                try await self.extractRenditionBox(for: asset, decodeSemaphore: decodeSemaphore)
            }
        }

        return try await performCull(
            assets: assetsToEvaluate,
            rubric: rubric,
            thresholds: options.thresholds,
            progress: progress,
            renditionProvider: renditionProvider
        )
    }

    private func performCull(
        assets: [LogicalAsset],
        rubric: RubricConfig,
        thresholds: ThresholdPolicy?,
        progress: (@Sendable (Progress) -> Void)?,
        renditionProvider: @escaping @Sendable (LogicalAsset) async throws -> RenditionBox
    ) async throws -> CullReport {
        let tracker = ProgressTracker(total: assets.count, sink: progress)
        let networkSemaphore = AsyncSemaphore(permits: maxNetworkConcurrency)
        let questionCacheKeys = RubricLoader.questionCacheKeys(for: rubric)

        var stageOneResults: [StageOneResult?] = Array(repeating: nil, count: assets.count)
        try await withThrowingTaskGroup(of: StageOneResult.self) { group in
            for (index, asset) in assets.enumerated() {
                group.addTask {
                    let rendition = try await renditionProvider(asset)
                    let result = try await self.evaluateAsset(
                        asset: asset,
                        index: index,
                        rubric: rubric,
                        thresholds: thresholds,
                        questionCacheKeys: questionCacheKeys,
                        networkSemaphore: networkSemaphore,
                        rendition: rendition
                    )
                    await tracker.photoCompleted(
                        stem: asset.captureStem,
                        cachedHits: result.cachedHits,
                        apiCalls: result.apiCalls,
                        inputTokens: result.inputTokens,
                        outputTokens: result.outputTokens,
                        cost: result.cost
                    )
                    return result
                }
            }
            for try await result in group {
                stageOneResults[result.index] = result
            }
        }

        let compactResults = stageOneResults.compactMap { $0 }
        guard compactResults.count == assets.count else {
            throw CullEngineError.incompleteResults
        }
        try Task.checkCancellation()

        let finalResults = try await applyBurstChampions(
            to: compactResults,
            rubric: rubric,
            thresholds: thresholds,
            questionCacheKeys: questionCacheKeys,
            networkSemaphore: networkSemaphore,
            tracker: tracker
        )

        return CullReport(
            model: decisionsClient.effectiveModel(fallback: rubric.model),
            rubricVersion: rubric.version,
            generatedAt: Date(),
            evaluations: finalResults.sorted { $0.index < $1.index }.map(\.evaluation)
        )
    }

    private func extractRenditionBox(for asset: LogicalAsset, decodeSemaphore: AsyncSemaphore) async throws -> RenditionBox {
        try Task.checkCancellation()
        await decodeSemaphore.wait()
        do {
            try Task.checkCancellation()
            let rendition = try await renditionExtractor.extractRendition(
                for: asset,
                maximumPixelSize: maximumPixelSize
            )
            await decodeSemaphore.signal()
            return RenditionBox(rendition)
        } catch {
            await decodeSemaphore.signal()
            throw error
        }
    }

    private func prepareRenditions(
        assets: [LogicalAsset],
        clusterer: BurstClusterer
    ) async throws -> [URL: PreparedRendition] {
        let shouldExtractFeaturePrints = clusterer.maxVisualDistance != nil
        let preparedResults = try await concurrentMap(assets, maxConcurrent: maxDecodeConcurrency) { asset in
            try Task.checkCancellation()
            let renditionResult = try await self.renditionExtractor.extractRendition(
                for: asset,
                maximumPixelSize: self.maximumPixelSize
            )
            var featurePrint: Data?
            if shouldExtractFeaturePrints, let featurePrintExtractor = self.featurePrintExtractor {
                featurePrint = try? await featurePrintExtractor.featurePrint(forJPEGData: renditionResult.jpegData)
            }
            try Task.checkCancellation()
            return PreparedRendition(
                rendition: RenditionBox(renditionResult),
                featurePrint: featurePrint
            )
        }
        var results: [URL: PreparedRendition] = [:]
        for (asset, prepared) in zip(assets, preparedResults) {
            results[asset.primaryFileURL] = prepared
        }
        return results
    }

    private func concurrentMap<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        maxConcurrent: Int,
        operation: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        guard !inputs.isEmpty else {
            return []
        }
        var results = [Output?](repeating: nil, count: inputs.count)
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var nextIndex = 0
            let initialTaskCount = min(max(1, maxConcurrent), inputs.count)
            while nextIndex < initialTaskCount {
                let index = nextIndex
                group.addTask {
                    (index, try await operation(inputs[index]))
                }
                nextIndex += 1
            }
            while let (index, output) = try await group.next() {
                results[index] = output
                if nextIndex < inputs.count {
                    let newIndex = nextIndex
                    group.addTask {
                        (newIndex, try await operation(inputs[newIndex]))
                    }
                    nextIndex += 1
                }
            }
        }
        let outputs = results.compactMap { $0 }
        guard outputs.count == inputs.count else {
            throw CullEngineError.incompleteResults
        }
        return outputs
    }

    private func evaluateAsset(
        asset: LogicalAsset,
        index: Int,
        rubric: RubricConfig,
        thresholds: ThresholdPolicy?,
        questionCacheKeys: [String: String],
        networkSemaphore: AsyncSemaphore,
        rendition: RenditionBox
    ) async throws -> StageOneResult {
        try Task.checkCancellation()

        let questionIDs = rubric.hardGates.map(\.id) + rubric.aestheticScores.map(\.id)
        var answers: [String: DecisionAnswer] = [:]
        var missingQuestionIDs: Set<String> = []
        var cacheKeysByQuestionID: [String: String] = [:]
        var cachedHits = 0

        for questionID in questionIDs {
            guard let canonicalHash = questionCacheKeys[questionID] else {
                continue
            }
            let cacheKey = SQLiteAnswerCache.makeCacheKey(
                renditionSHA256: rendition.sha256Hex,
                model: decisionsClient.effectiveModel(fallback: rubric.model),
                apiVersion: cacheVersion(),
                resolution: rubric.resolution,
                canonicalQuestionHash: canonicalHash
            )
            cacheKeysByQuestionID[questionID] = cacheKey
            if let cachedAnswer = try await answerCache.cachedAnswer(forKey: cacheKey) {
                answers[questionID] = cachedAnswer
                cachedHits += 1
            } else {
                missingQuestionIDs.insert(questionID)
            }
            try Task.checkCancellation()
        }

        var usage: DecisionUsage?
        var apiCalls = 0
        if !missingQuestionIDs.isEmpty {
            let request = decisionsClient.buildSinglePhotoRequest(
                jpegData: rendition.jpegData(),
                rubric: rubric,
                questionKeys: missingQuestionIDs
            )
            try Task.checkCancellation()
            await networkSemaphore.wait()
            do {
                try Task.checkCancellation()
            } catch {
                await networkSemaphore.signal()
                throw error
            }
            let response: CreateDecisionResponse
            do {
                response = try await decisionsClient.createDecision(request)
                await networkSemaphore.signal()
            } catch {
                await networkSemaphore.signal()
                throw error
            }
            apiCalls = 1
            usage = response.usage

            for questionID in missingQuestionIDs {
                guard let answer = response.answers[questionID], let cacheKey = cacheKeysByQuestionID[questionID] else {
                    continue
                }
                answers[questionID] = answer
                try await storeAnswerInCache(answer, forKey: cacheKey, rubric: rubric)
            }
        }

        let evaluation = evaluator.evaluate(
            asset: asset,
            answers: answers,
            rubric: rubric,
            thresholds: thresholds,
            isBurstChampion: false,
            tokenUsage: usage,
            cachedQuestionCount: cachedHits
        )
        let retainsJPEGForBurst = asset.burstGroupID != nil && evaluation.verdict != .reject
        if !retainsJPEGForBurst {
            rendition.releaseJPEGData()
        }
        return StageOneResult(
            index: index,
            asset: asset,
            rendition: rendition,
            renditionSHA256: rendition.sha256Hex,
            answers: answers,
            evaluation: evaluation,
            cachedHits: cachedHits,
            apiCalls: apiCalls,
            inputTokens: usage?.totalInputTokens ?? 0,
            outputTokens: usage?.totalOutputTokens ?? 0,
            cost: usage?.cost
        )
    }

    private func applyBurstChampions(
        to results: [StageOneResult],
        rubric: RubricConfig,
        thresholds: ThresholdPolicy?,
        questionCacheKeys: [String: String],
        networkSemaphore: AsyncSemaphore,
        tracker: ProgressTracker
    ) async throws -> [StageOneResult] {
        defer {
            for result in results {
                result.rendition.releaseJPEGData()
            }
        }
        guard enablesBurstChampionPass, let burstQuestionHash = questionCacheKeys[rubric.burstComparison.id] else {
            return results
        }

        let grouped = Dictionary(grouping: results) { result in
            result.asset.burstGroupID
        }
        let eligibleGroups = grouped.compactMap { groupID, members -> [StageOneResult]? in
            guard groupID != nil else {
                return nil
            }
            let survivors = members.filter { $0.evaluation.verdict != .reject }
            guard survivors.count >= rubric.burstComparison.minimumFrames,
                survivors.count <= min(rubric.burstComparison.maximumFrames, 6)
            else {
                return nil
            }
            return survivors.sorted { $0.asset.captureStem < $1.asset.captureStem }
        }

        guard !eligibleGroups.isEmpty else {
            return results
        }

        var updatedResults = results
        try await withThrowingTaskGroup(of: BurstChampionResult?.self) { group in
            for members in eligibleGroups {
                group.addTask {
                    try await self.evaluateBurstGroup(
                        members: members,
                        rubric: rubric,
                        burstQuestionHash: burstQuestionHash,
                        networkSemaphore: networkSemaphore,
                        tracker: tracker
                    )
                }
            }
            for try await burstResult in group {
                guard let burstResult else {
                    continue
                }
                for member in burstResult.members {
                    guard let position = updatedResults.firstIndex(where: { $0.index == member.index }) else {
                        continue
                    }
                    var updatedMember = member
                    let isChampion = member.index == burstResult.championIndex
                    updatedMember.evaluation = evaluator.evaluate(
                        asset: member.asset,
                        answers: member.answers,
                        rubric: rubric,
                        thresholds: thresholds,
                        isBurstChampion: isChampion,
                        hasResolvedBurstChampion: true,
                        tokenUsage: member.evaluation.tokenUsage,
                        cachedQuestionCount: member.evaluation.cachedQuestionCount
                    )
                    updatedResults[position] = updatedMember
                }
            }
        }
        return updatedResults
    }

    private func evaluateBurstGroup(
        members: [StageOneResult],
        rubric: RubricConfig,
        burstQuestionHash: String,
        networkSemaphore: AsyncSemaphore,
        tracker: ProgressTracker
    ) async throws -> BurstChampionResult? {
        try Task.checkCancellation()
        defer {
            for member in members {
                member.rendition.releaseJPEGData()
            }
        }
        let labels = ["A", "B", "C", "D", "E", "F"]
        var candidates: [(label: String, jpegData: Data)] = []
        for (index, member) in members.enumerated() {
            candidates.append((label: labels[index], jpegData: member.rendition.jpegData()))
        }
        // Candidate order is part of the key: the answer names a frame by its position label.
        let combinedSHA256 = sha256Hex(members.map { "\($0.renditionSHA256.utf8.count):\($0.renditionSHA256)" }.joined(separator: "|"))
        let cacheKey = SQLiteAnswerCache.makeCacheKey(
            renditionSHA256: combinedSHA256,
            model: decisionsClient.effectiveModel(fallback: rubric.model),
            apiVersion: cacheVersion(),
            resolution: rubric.resolution,
            canonicalQuestionHash: burstQuestionHash
        )

        let answer: DecisionAnswer
        let cacheHit: Bool
        var apiCalls = 0
        var inputTokens = 0
        var outputTokens = 0
        var cost: Double?
        if let cachedAnswer = try await answerCache.cachedAnswer(forKey: cacheKey) {
            answer = cachedAnswer
            cacheHit = true
        } else {
            let request = decisionsClient.buildBurstComparisonRequest(candidates: candidates, rubric: rubric)
            await networkSemaphore.wait()
            do {
                try Task.checkCancellation()
            } catch {
                await networkSemaphore.signal()
                throw error
            }
            let response: CreateDecisionResponse
            do {
                response = try await decisionsClient.createDecision(request)
                await networkSemaphore.signal()
            } catch {
                await networkSemaphore.signal()
                throw error
            }
            apiCalls = 1
            inputTokens = response.usage?.totalInputTokens ?? 0
            outputTokens = response.usage?.totalOutputTokens ?? 0
            cost = response.usage?.cost
            cacheHit = false
            guard let burstAnswer = response.answers[rubric.burstComparison.id] else {
                await tracker.burstCompleted(
                    stem: members.first?.asset.captureStem,
                    cacheHit: false,
                    apiCalls: apiCalls,
                    inputTokens: inputTokens,
                    outputTokens: outputTokens,
                    cost: cost
                )
                return nil
            }
            try await storeAnswerInCache(burstAnswer, forKey: cacheKey, rubric: rubric)
            answer = burstAnswer
        }
        await tracker.burstCompleted(
            stem: members.first?.asset.captureStem,
            cacheHit: cacheHit,
            apiCalls: apiCalls,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cost: cost
        )

        guard case let .choice(choice, _, _) = answer, choice != "tie",
            let selectedPosition = labels.firstIndex(of: choice), selectedPosition < members.count
        else {
            return nil
        }
        return BurstChampionResult(members: members, championIndex: members[selectedPosition].index)
    }

    private func storeAnswerInCache(_ answer: DecisionAnswer, forKey key: String, rubric: RubricConfig) async throws {
        if let sqliteCache = answerCache as? SQLiteAnswerCache {
            try await sqliteCache.storeAnswer(
                answer,
                forKey: key,
                model: decisionsClient.effectiveModel(fallback: rubric.model),
                apiVersion: cacheVersion()
            )
        } else {
            try await answerCache.storeAnswer(answer, forKey: key)
        }
    }

    private func cacheVersion() -> String {
        guard decisionsClient.wireFormat != .googleNative else {
            return apiVersion
        }
        return "\(apiVersion):\(decisionsClient.wireFormat.rawValue)"
    }

    private func sha256Hex(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct PreparedRendition: Sendable {
    let rendition: RenditionBox
    let featurePrint: Data?
}

private final class RenditionBox: @unchecked Sendable {
    let sha256Hex: String

    private let lock = NSLock()
    private var storedJPEGData: Data?

    init(_ rendition: RenditionResult) {
        sha256Hex = rendition.sha256Hex
        storedJPEGData = rendition.jpegData
    }

    func jpegData() -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard let storedJPEGData else {
            preconditionFailure("rendition JPEG data released before final use")
        }
        return storedJPEGData
    }

    func releaseJPEGData() {
        lock.lock()
        storedJPEGData = nil
        lock.unlock()
    }
}

private struct StageOneResult: Sendable {
    let index: Int
    let asset: LogicalAsset
    let rendition: RenditionBox
    let renditionSHA256: String
    let answers: [String: DecisionAnswer]
    var evaluation: PhotoEvaluation
    let cachedHits: Int
    let apiCalls: Int
    let inputTokens: Int
    let outputTokens: Int
    let cost: Double?
}

private struct BurstChampionResult: Sendable {
    let members: [StageOneResult]
    let championIndex: Int
}

private actor ProgressTracker {
    private var completed = 0
    private var cachedHits = 0
    private var apiCalls = 0
    private var totalInputTokens = 0
    private var totalOutputTokens = 0
    private var totalCost: Double?
    private let total: Int
    private let sink: (@Sendable (CullEngine.Progress) -> Void)?

    init(total: Int, sink: (@Sendable (CullEngine.Progress) -> Void)?) {
        self.total = total
        self.sink = sink
    }

    func photoCompleted(stem: String, cachedHits: Int, apiCalls: Int, inputTokens: Int, outputTokens: Int, cost: Double?) {
        completed += 1
        self.cachedHits += cachedHits
        self.apiCalls += apiCalls
        totalInputTokens += inputTokens
        totalOutputTokens += outputTokens
        addCost(cost)
        emit(currentStem: stem)
    }

    func burstCompleted(stem: String?, cacheHit: Bool, apiCalls: Int, inputTokens: Int, outputTokens: Int, cost: Double?) {
        cachedHits += cacheHit ? 1 : 0
        self.apiCalls += apiCalls
        totalInputTokens += inputTokens
        totalOutputTokens += outputTokens
        addCost(cost)
        emit(currentStem: stem)
    }

    private func addCost(_ cost: Double?) {
        guard let cost else {
            return
        }
        totalCost = (totalCost ?? 0) + cost
    }

    private func emit(currentStem: String?) {
        sink?(
            CullEngine.Progress(
                completed: completed,
                total: total,
                cachedHits: cachedHits,
                apiCalls: apiCalls,
                totalInputTokens: totalInputTokens,
                currentStem: currentStem,
                totalOutputTokens: totalOutputTokens,
                totalCost: totalCost
            )
        )
    }
}

private actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) {
        self.permits = max(0, permits)
    }

    func wait() async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func signal() {
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume()
        } else {
            permits += 1
        }
    }
}
