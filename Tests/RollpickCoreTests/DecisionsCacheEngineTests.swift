import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import RollpickCore

struct DecisionsCacheEngineTests {
    @Test func decisionsAPIClientSendsExactWireJSONForAllQuestionKinds() async throws {
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B")
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let rubric = makeTestRubric()
        let jpegData = Data([0x01, 0x02, 0x03])
        let request = client.buildSinglePhotoRequest(jpegData: jpegData, rubric: rubric)

        _ = try await client.createDecision(request)

        let recorded = try #require(await transport.requests().first)
        #expect(recorded.method == "POST")
        #expect(recorded.url?.absoluteString == "https://unit.test/v1beta/decisions")
        #expect(recorded.apiKey == "test-api-key")
        #expect(recorded.contentType == "application/json")

        let object = try #require(JSONSerialization.jsonObject(with: recorded.body) as? [String: Any])
        #expect(object["model"] as? String == rubric.model)
        let input = try #require(object["input"] as? [[String: Any]])
        #expect(input.count == 1)
        #expect(input[0]["type"] as? String == "image")
        #expect(input[0]["mime_type"] as? String == "image/jpeg")
        #expect(input[0]["resolution"] as? String == "high")
        #expect(input[0]["data"] as? String == jpegData.base64EncodedString())

        let questions = try #require(object["questions"] as? [String: Any])
        let gate = try #require(questions["test_gate"] as? [String: Any])
        #expect(gate["type"] as? String == "noul")
        #expect(gate["instructions"] as? String == "Is this a technical failure?")
        let gateCriteria = try #require(gate["criteria"] as? [String: Any])
        #expect(gateCriteria["true_description"] as? String == "The defect is present.")
        #expect(gateCriteria["false_description"] as? String == "The defect is absent.")

        let score = try #require(questions["composition"] as? [String: Any])
        #expect(score["type"] as? String == "score")
        #expect(score["instructions"] as? String == "Rate composition.")
        #expect(score["criteria"] as? [String] == ["poor", "weak", "good", "strong", "exceptional"])

        let burstRequest = client.buildBurstComparisonRequest(
            candidates: [
                (label: "A", jpegData: Data([0x0a])),
                (label: "B", jpegData: Data([0x0b])),
            ],
            rubric: rubric
        )
        let burstObject = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(burstRequest)) as? [String: Any]
        )
        let burstInput = try #require(burstObject["input"] as? [[String: Any]])
        #expect(burstInput.count == 4)
        #expect(burstInput[0]["type"] as? String == "text")
        #expect(burstInput[0]["text"] as? String == "Photo A")
        #expect(burstInput[1]["type"] as? String == "image")
        #expect(burstInput[2]["text"] as? String == "Photo B")
        #expect(burstInput[3]["type"] as? String == "image")
        let burstQuestions = try #require(burstObject["questions"] as? [String: Any])
        let choice = try #require(burstQuestions["burst_champion"] as? [String: Any])
        #expect(choice["type"] as? String == "choice")
        let choiceCriteria = try #require(choice["criteria"] as? [String: String])
        #expect(choiceCriteria.keys.contains("A"))
        #expect(choiceCriteria.keys.contains("B"))
        #expect(choiceCriteria.keys.contains("tie"))
    }


    @Test func systemOneClientSendsExactWireJSONAndBearerAuth() async throws {
        let responseBody = Data(#"{"answers":{},"usage":{"input_tokens":9,"output_tokens":0,"cost":0.000001}}"#.utf8)
        let transport = MockHTTPTransport(responses: [.init(statusCode: 200, body: responseBody)])
        let endpointURL = try #require(URL(string: "http://127.0.0.1:8080/v1/systemone"))
        let client = DecisionsAPIClient.systemOne(
            endpointURL: endpointURL,
            apiKey: "system-one-key",
            model: "openrouter/google/gemini-decision-1",
            transport: transport
        )
        let jpegData = Data([0x01, 0x02, 0x03])
        let request = CreateDecisionRequest(
            model: "unqualified-model",
            input: [
                .text("Photo A"),
                .image(data: jpegData, resolution: .high),
                .image(data: jpegData, resolution: .medium),
                .image(data: jpegData, resolution: .low),
                .image(data: jpegData, resolution: .ultraHigh),
            ],
            questions: [
                "gate": .noul(
                    instructions: "Is this a technical failure?",
                    criteria: NoulCriteria(
                        trueDescription: "The defect is present.",
                        falseDescription: "The defect is absent."
                    )
                ),
                "choice": .choice(
                    instructions: "Choose the strongest frame.",
                    criteria: ["A": "Choose Photo A.", "tie": "Choose tie."]
                ),
                "score": .score(
                    instructions: "Rate composition.",
                    criteria: ["poor", "strong"]
                ),
            ]
        )

        let response = try await client.createDecision(request)

        #expect(response.usage?.totalInputTokens == 9)
        #expect(response.usage?.totalOutputTokens == 0)
        #expect(response.usage?.cost == 0.000001)
        let recorded = try #require(await transport.requests().first)
        #expect(recorded.method == "POST")
        #expect(recorded.url == endpointURL)
        #expect(recorded.authorization == "Bearer system-one-key")
        #expect(recorded.apiKey == nil)
        #expect(recorded.contentType == "application/json")

        let object = try #require(JSONSerialization.jsonObject(with: recorded.body) as? [String: Any])
        #expect(object["model"] as? String == "openrouter/google/gemini-decision-1")
        #expect(object["input"] == nil)
        let state = try #require(object["state"] as? [Any])
        #expect(state.count == 5)
        #expect(state[0] as? String == "Photo A")

        let expectedDataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
        let highImage = try #require(state[1] as? [String: Any])
        #expect(highImage["type"] as? String == "image_url")
        let highImageURL = try #require(highImage["image_url"] as? [String: Any])
        #expect(highImageURL["url"] as? String == expectedDataURL)
        #expect(highImageURL["detail"] as? String == "high")

        let mediumImage = try #require(state[2] as? [String: Any])
        let mediumImageURL = try #require(mediumImage["image_url"] as? [String: Any])
        #expect(mediumImageURL["url"] as? String == expectedDataURL)
        #expect(mediumImageURL["detail"] == nil)

        let lowImage = try #require(state[3] as? [String: Any])
        let lowImageURL = try #require(lowImage["image_url"] as? [String: Any])
        #expect(lowImageURL["detail"] as? String == "low")

        let ultraHighImage = try #require(state[4] as? [String: Any])
        let ultraHighImageURL = try #require(ultraHighImage["image_url"] as? [String: Any])
        #expect(ultraHighImageURL["detail"] == nil)

        let questions = try #require(object["questions"] as? [String: Any])
        let gate = try #require(questions["gate"] as? [String: Any])
        #expect(gate["type"] as? String == "noul")
        let gateCriteria = try #require(gate["criteria"] as? [String: Any])
        #expect(gateCriteria["true"] as? String == "The defect is present.")
        #expect(gateCriteria["false"] as? String == "The defect is absent.")
        #expect(gateCriteria["true_description"] == nil)
        #expect(gateCriteria["false_description"] == nil)

        let choice = try #require(questions["choice"] as? [String: Any])
        #expect(choice["type"] as? String == "choice")
        #expect(choice["criteria"] as? [String: String] == ["A": "Choose Photo A.", "tie": "Choose tie."])
        let score = try #require(questions["score"] as? [String: Any])
        #expect(score["type"] as? String == "score")
        #expect(score["criteria"] as? [String] == ["poor", "strong"])
    }

    @Test func openRouterUsageAliasesAndCostDecode() throws {
        let body = Data(
            #"{"answers":{},"usage":{"cost":2.48e-05,"cost_details":{"upstream_inference_cost":2.48e-05},"input_tokens":248,"is_byok":false,"output_tokens":0}}"#.utf8
        )

        let response = try JSONDecoder().decode(CreateDecisionResponse.self, from: body)

        #expect(response.usage?.totalInputTokens == 248)
        #expect(response.usage?.totalOutputTokens == 0)
        #expect(response.usage?.cost == 2.48e-05)
    }

    @Test func googleNativeWireBytesRemainExact() async throws {
        let responseBody = Data(#"{"answers":{}}"#.utf8)
        let transport = MockHTTPTransport(responses: [.init(statusCode: 200, body: responseBody)])
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let request = CreateDecisionRequest(
            model: "test-model",
            input: [
                .text("Photo A"),
                .image(data: Data([0x01, 0x02]), resolution: .high),
            ],
            questions: [
                "gate": .noul(
                    instructions: "Is this a technical failure?",
                    criteria: NoulCriteria(trueDescription: "true text", falseDescription: "false text")
                )
            ]
        )

        _ = try await client.createDecision(request)

        let recorded = try #require(await transport.requests().first)
        let expectedBody = try JSONEncoder().encode(request)
        #expect(try canonicalJSONData(recorded.body) == canonicalJSONData(expectedBody))
        #expect(recorded.url?.absoluteString == "https://unit.test/v1beta/decisions")
        #expect(recorded.apiKey == "test-api-key")
        #expect(recorded.authorization == nil)
    }

    @Test func paymentRequiredThrowsImmediatelyWithoutRetrying() async throws {
        let errorBody = Data(#"{"error":{"message":"Payment is required"}}"#.utf8)
        let transport = MockHTTPTransport(
            responses: [
                .init(statusCode: 402, body: errorBody),
                .init(statusCode: 200, body: Data(#"{"answers":{}}"#.utf8)),
            ]
        )
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 4,
            baseRetryDelay: 0
        )

        do {
            _ = try await client.createDecision(emptyDecisionRequest())
            Issue.record("HTTP 402 must throw instead of producing a response")
        } catch DecisionsAPIError.paymentRequired(let message) {
            #expect(message == "Payment is required")
        }

        #expect(await transport.callCount() == 1)
    }

    @Test func rateLimitedRequestRetriesAndThenSucceeds() async throws {
        let answers: [String: DecisionAnswer] = [
            "test_gate": .noul(noul: 0.1, confidence: 0.95)
        ]
        let successBody = try JSONEncoder().encode(
            CreateDecisionResponse(
                answers: answers,
                usage: DecisionUsage(totalInputTokens: 11, totalTokens: 13)
            )
        )
        let transport = MockHTTPTransport(
            responses: [
                .init(statusCode: 429, body: Data(#"{"error":{"message":"slow down"}}"#.utf8), headers: ["Retry-After": "0"]),
                .init(statusCode: 200, body: successBody),
            ]
        )
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 2,
            baseRetryDelay: 0
        )

        let response = try await client.createDecision(emptyDecisionRequest())

        #expect(response.answers == answers)
        #expect(response.usage?.totalInputTokens == 11)
        #expect(await transport.callCount() == 2)
    }

    @Test func questionLevelSQLiteCacheEliminatesAndNarrowsAPIRequests() async throws {
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B")
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let cache = try SQLiteAnswerCache(path: ":memory:")
        let engine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: client,
            answerCache: cache,
            maxDecodeConcurrency: 1,
            maxNetworkConcurrency: 1
        )
        let asset = makeAsset(stem: "cache-frame")
        let rubric = makeTestRubric()

        let firstReport = try await engine.cull(assets: [asset], rubric: rubric)
        #expect(await transport.callCount() == 1)
        #expect(firstReport.evaluations.first?.cachedQuestionCount == 0)
        #expect(await cache.stats().entryCount == 2)

        let secondReport = try await engine.cull(assets: [asset], rubric: rubric)
        #expect(await transport.callCount() == 1)
        #expect(secondReport.evaluations.first?.cachedQuestionCount == 2)
        #expect(await cache.stats().entryCount == 2)

        let changedRubric = replacingHighestScoreDescription(in: rubric, questionID: "composition")
        _ = try await engine.cull(assets: [asset], rubric: changedRubric)
        #expect(await transport.callCount() == 2)

        let finalRequest = try #require(await transport.requests().last)
        let request = try JSONDecoder().decode(CreateDecisionRequest.self, from: finalRequest.body)
        #expect(request.questions.count == 1)
        #expect(request.questions["composition"] != nil)
        #expect(request.questions["test_gate"] == nil)
        #expect(await cache.stats().entryCount == 3)

        await cache.purge()
        #expect(await cache.stats().entryCount == 0)
    }


    @Test func systemOneCacheKeysDoNotCollideWithGoogleNativeAndEmptyKeyOmitsAuth() async throws {
        let googleTransport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B")
        }
        let systemOneTransport = MockHTTPTransport { request in
            try makeAutomaticSystemOneDecisionResponse(for: request, selectedChoice: "B")
        }
        let cache = try SQLiteAnswerCache(path: ":memory:")
        let googleEngine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: DecisionsAPIClient(
                apiKey: "google-key",
                baseURL: try #require(URL(string: "https://unit.test")),
                transport: googleTransport,
                maxRetries: 0,
                baseRetryDelay: 0
            ),
            answerCache: cache,
            maxDecodeConcurrency: 1,
            maxNetworkConcurrency: 1
        )
        let systemOneClient = DecisionsAPIClient.systemOne(
            endpointURL: try #require(URL(string: "http://127.0.0.1:8080/v1/systemone")),
            apiKey: "",
            model: "test-model",
            transport: systemOneTransport
        )
        let systemOneEngine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: systemOneClient,
            answerCache: cache,
            maxDecodeConcurrency: 1,
            maxNetworkConcurrency: 1
        )
        let asset = makeAsset(stem: "wire-cache-frame")
        let rubric = makeTestRubric()

        _ = try await googleEngine.cull(assets: [asset], rubric: rubric)
        _ = try await systemOneEngine.cull(assets: [asset], rubric: rubric)
        _ = try await systemOneEngine.cull(assets: [asset], rubric: rubric)

        #expect(await googleTransport.callCount() == 1)
        #expect(await systemOneTransport.callCount() == 1)
        #expect(await cache.stats().entryCount == 4)
        let systemOneRequest = try #require(await systemOneTransport.requests().first)
        #expect(systemOneRequest.authorization == nil)
        #expect(systemOneRequest.apiKey == nil)
    }

    @Test func evaluatorHardGatesConfidenceAndReevaluationAreDeterministic() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let evaluator = DecisionEvaluator(now: { fixedDate })
        let rubric = makeTestRubric()
        let asset = makeAsset(stem: "evaluate-frame")
        let highAestheticAnswers: [String: DecisionAnswer] = [
            "composition": .score(
                score: 4,
                probabilities: ["4": 1],
                legend: ["4": "exceptional"],
                confidence: 0.95
            )
        ]

        let rejected = evaluator.evaluate(
            asset: asset,
            answers: highAestheticAnswers.merging(["test_gate": .noul(noul: 0.9, confidence: 0.95)]) { _, new in new },
            rubric: rubric
        )
        #expect(rejected.verdict == .reject)
        #expect(rejected.starRating == 0)
        #expect(rejected.colorLabel == .red)
        #expect(rejected.rejectReasons == ["test_gate"])
        #expect(rejected.weightedScore == 1)

        let uncertain = evaluator.evaluate(
            asset: asset,
            answers: highAestheticAnswers.merging(["test_gate": .noul(noul: 0.9, confidence: 0.4)]) { _, new in new },
            rubric: rubric
        )
        #expect(uncertain.verdict == .review)
        #expect(uncertain.colorLabel == .yellow)
        #expect(uncertain.rejectReasons.isEmpty)

        let passing = evaluator.evaluate(
            asset: asset,
            answers: highAestheticAnswers.merging(["test_gate": .noul(noul: 0.1, confidence: 0.95)]) { _, new in new },
            rubric: rubric
        )
        #expect(passing.verdict == .pick)
        #expect(passing.colorLabel == .green)
        #expect(passing.evaluatedAt == fixedDate)

        let initialPolicy = ThresholdPolicy(
            hardRejectThreshold: 0.8,
            minConfidence: 0.55,
            pickMinScore: 0.9,
            reviewMinScore: 0.5,
            starCutoffs: StarRatingCutoffs(one: 0.2, two: 0.4, three: 0.6, four: 0.8, five: 0.95)
        )
        let initialAnswers: [String: DecisionAnswer] = [
            "test_gate": .noul(noul: 0.1, confidence: 0.95),
            "composition": .score(
                score: 3,
                probabilities: ["3": 1],
                legend: ["3": "strong"],
                confidence: 0.95
            ),
        ]
        let initial = evaluator.evaluate(
            asset: asset,
            answers: initialAnswers,
            rubric: rubric,
            thresholds: initialPolicy
        )
        #expect(initial.verdict == .review)
        let initialReport = CullReport(
            model: rubric.model,
            rubricVersion: rubric.version,
            generatedAt: fixedDate,
            evaluations: [initial]
        )
        let calibratedPolicy = ThresholdPolicy(
            hardRejectThreshold: 0.8,
            minConfidence: 0.55,
            pickMinScore: 0.75,
            reviewMinScore: 0.5,
            starCutoffs: initialPolicy.starCutoffs
        )
        let reevaluated = evaluator.reevaluate(report: initialReport, rubric: rubric, thresholds: calibratedPolicy)
        #expect(reevaluated.evaluations.first?.verdict == .pick)
        #expect(reevaluated.evaluations.first?.weightedScore == initial.weightedScore)
        #expect(reevaluated.generatedAt == initialReport.generatedAt)
    }

    @Test func reevaluationKeepsStoredGateConfidencesWhenTheRejectThresholdIsLowered() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let evaluator = DecisionEvaluator(now: { fixedDate })
        let rubric = makeTestRubric()
        let asset = makeAsset(stem: "confidence-frame")
        // The gate answer is confident, but 0.6 is below the initial 0.8 reject threshold, so the gate does not fire.
        let answers: [String: DecisionAnswer] = [
            "test_gate": .noul(noul: 0.6, confidence: 0.95),
            "composition": .score(
                score: 4,
                probabilities: ["4": 1],
                legend: ["4": "exceptional"],
                confidence: 0.95
            ),
        ]
        let initial = evaluator.evaluate(asset: asset, answers: answers, rubric: rubric)
        #expect(initial.verdict == .pick)
        #expect(initial.gateConfidences == ["test_gate": 0.95])

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let restored = try decoder.decode(PhotoEvaluation.self, from: encoder.encode(initial))
        #expect(restored == initial)

        let lowered = ThresholdPolicy(
            hardRejectThreshold: 0.5,
            minConfidence: 0.55,
            pickMinScore: 0.75,
            reviewMinScore: 0.5,
            starCutoffs: rubric.thresholds.starCutoffs
        )
        let fresh = evaluator.evaluate(asset: asset, answers: answers, rubric: rubric, thresholds: lowered)
        #expect(fresh.verdict == .reject)

        let report = CullReport(
            model: rubric.model,
            rubricVersion: rubric.version,
            generatedAt: fixedDate,
            evaluations: [restored]
        )
        let reevaluated = try #require(evaluator.reevaluate(report: report, rubric: rubric, thresholds: lowered).evaluations.first)
        #expect(reevaluated.verdict == .reject)
        #expect(reevaluated.rejectReasons == ["test_gate"])
        #expect(reevaluated.gateConfidences == ["test_gate": 0.95])

        // Raising the threshold back restores the original verdict.
        let raised = try #require(
            evaluator.reevaluate(report: report, rubric: rubric, thresholds: rubric.thresholds).evaluations.first
        )
        #expect(raised.verdict == .pick)
    }

    @Test func evaluatorComparesNormalizedThresholdsWithoutNativeRescaling() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric()
        let asset = makeAsset(stem: "normalized-threshold-frame")
        let policy = ThresholdPolicy(
            hardRejectThreshold: 0.8,
            minConfidence: 0.55,
            pickMinScore: 0.8,
            reviewMinScore: 0.5,
            starCutoffs: StarRatingCutoffs(one: 0.2, two: 0.4, three: 0.6, four: 0.8, five: 0.95)
        )
        let evaluation = evaluator.evaluate(
            asset: asset,
            answers: [
                "test_gate": .noul(noul: 0.1, confidence: 0.95),
                "composition": .score(
                    score: 3,
                    probabilities: ["3": 1],
                    legend: ["3": "strong"],
                    confidence: 0.95
                ),
            ],
            rubric: rubric,
            thresholds: policy
        )

        #expect(evaluation.weightedScore == 0.75)
        #expect(evaluation.verdict == .review)
        #expect(evaluation.starRating == 3)
    }

    @Test func evaluatorCapsOnlyNonChampionsInResolvedBursts() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric()
        let highAnswers: [String: DecisionAnswer] = [
            "test_gate": .noul(noul: 0.1, confidence: 0.95),
            "composition": .score(
                score: 4,
                probabilities: ["4": 1],
                legend: ["4": "exceptional"],
                confidence: 0.95
            ),
        ]

        func evaluate(
            stem: String,
            burstGroupID: String?,
            isChampion: Bool = false,
            hasResolvedChampion: Bool = false,
            answers: [String: DecisionAnswer]? = nil
        ) -> PhotoEvaluation {
            evaluator.evaluate(
                asset: makeAsset(stem: stem, burstGroupID: burstGroupID),
                answers: answers ?? highAnswers,
                rubric: rubric,
                isBurstChampion: isChampion,
                hasResolvedBurstChampion: hasResolvedChampion
            )
        }

        let champion = evaluate(stem: "champion", burstGroupID: "burst-1", isChampion: true, hasResolvedChampion: true)
        let nonChampion = evaluate(stem: "non-champion", burstGroupID: "burst-1", hasResolvedChampion: true)
        let unresolved = evaluate(stem: "unresolved", burstGroupID: "burst-2")
        let ungrouped = evaluate(stem: "ungrouped", burstGroupID: nil, hasResolvedChampion: true)

        #expect(champion.verdict == .pick)
        #expect(champion.starRating == 5)
        #expect(nonChampion.verdict == .review)
        #expect(nonChampion.starRating == 4)
        #expect(unresolved.verdict == .pick)
        #expect(unresolved.starRating == 5)
        #expect(ungrouped.verdict == .pick)

        var gatedAnswers = highAnswers
        gatedAnswers["test_gate"] = .noul(noul: 0.9, confidence: 0.95)
        let gatedNonChampion = evaluate(
            stem: "gated-non-champion",
            burstGroupID: "burst-1",
            hasResolvedChampion: true,
            answers: gatedAnswers
        )
        #expect(gatedNonChampion.verdict == .reject)
        #expect(gatedNonChampion.starRating == 0)

        var lowAnswers = highAnswers
        lowAnswers["composition"] = .score(
            score: 1,
            probabilities: ["1": 1],
            legend: ["1": "weak"],
            confidence: 0.95
        )
        let lowNonChampion = evaluate(
            stem: "low-non-champion",
            burstGroupID: "burst-1",
            hasResolvedChampion: true,
            answers: lowAnswers
        )
        #expect(lowNonChampion.verdict == .reject)
        #expect(lowNonChampion.starRating == 0)
    }

    @Test func evaluatorExplainsLowScoreRejectsAndLeavesManualEvaluationsUntouched() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric(hardGateIDs: ["z_gate", "a_gate"])
        let asset = makeAsset(stem: "low-score-frame")

        func answers(gateNoul: Double) -> [String: DecisionAnswer] {
            [
                "z_gate": .noul(noul: gateNoul, confidence: 0.95),
                "a_gate": .noul(noul: gateNoul, confidence: 0.95),
                "composition": .score(
                    score: 1,
                    probabilities: ["1": 1],
                    legend: ["1": "weak"],
                    confidence: 0.95
                ),
            ]
        }

        let gatedLowScore = evaluator.evaluate(asset: asset, answers: answers(gateNoul: 0.9), rubric: rubric)
        #expect(gatedLowScore.verdict == .reject)
        #expect(gatedLowScore.rejectReasons == ["a_gate", "z_gate", "low_score"])

        let lowScoreOnly = evaluator.evaluate(asset: asset, answers: answers(gateNoul: 0.1), rubric: rubric)
        #expect(lowScoreOnly.verdict == .reject)
        #expect(lowScoreOnly.rejectReasons == ["low_score"])

        let manual = makeEvaluation(
            id: "manual-frame",
            stem: "manual-frame",
            verdict: .review,
            weightedScore: 0,
            rejectReasons: ["manual"]
        )
        let manualReport = CullReport(
            model: rubric.model,
            rubricVersion: rubric.version,
            generatedAt: Date(timeIntervalSince1970: 0),
            evaluations: [manual]
        )
        let reevaluated = evaluator.reevaluate(report: manualReport, rubric: rubric, thresholds: rubric.thresholds)
        #expect(reevaluated.evaluations == [manual])
    }

    @Test func reevaluationCapsOnlyNonChampionsInResolvedBursts() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric()
        let report = CullReport(
            model: rubric.model,
            rubricVersion: rubric.version,
            generatedAt: Date(timeIntervalSince1970: 0),
            evaluations: [
                makeEvaluation(
                    id: "champion",
                    stem: "champion",
                    verdict: .pick,
                    weightedScore: 0.95,
                    isBurstChampion: true,
                    burstGroupID: "burst-1"
                ),
                makeEvaluation(
                    id: "non-champion",
                    stem: "non-champion",
                    verdict: .pick,
                    weightedScore: 0.95,
                    burstGroupID: "burst-1"
                ),
                makeEvaluation(
                    id: "unresolved",
                    stem: "unresolved",
                    verdict: .pick,
                    weightedScore: 0.95,
                    burstGroupID: "burst-2"
                ),
                makeEvaluation(id: "ungrouped", stem: "ungrouped", verdict: .pick, weightedScore: 0.95),
            ]
        )

        let reevaluated = evaluator.reevaluate(report: report, rubric: rubric, thresholds: rubric.thresholds)

        #expect(reevaluated.evaluations.map(\.verdict) == [.pick, .review, .pick, .pick])
        #expect(reevaluated.evaluations.map(\.starRating) == [5, 4, 5, 5])
    }

    @Test func evaluatorBlendsNoulQualityWeightIntoWeightedScoreAndHardRejectWins() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric(hardGateQualityWeight: 0.5, compositionWeight: 1.5)
        let asset = makeAsset(stem: "quality-weight-frame")
        let aestheticAnswer: DecisionAnswer = .score(
            score: 3,
            probabilities: ["3": 1],
            legend: ["3": "strong"],
            confidence: 0.95
        )

        let passing = evaluator.evaluate(
            asset: asset,
            answers: [
                "test_gate": .noul(noul: 0.2, confidence: 0.95),
                "composition": aestheticAnswer,
            ],
            rubric: rubric
        )
        #expect(abs(passing.weightedScore - 0.7625) < 0.000_000_001)
        #expect(passing.verdict == .pick)

        let rejected = evaluator.evaluate(
            asset: asset,
            answers: [
                "test_gate": .noul(noul: 0.9, confidence: 0.95),
                "composition": aestheticAnswer,
            ],
            rubric: rubric
        )
        #expect(abs(rejected.weightedScore - 0.5875) < 0.000_000_001)
        #expect(rejected.verdict == .reject)
        #expect(rejected.starRating == 0)
        #expect(rejected.rejectReasons == ["test_gate"])
    }

    @Test func canonicalQuestionHashesIgnoreScoringWeightsAndGateThreshold() throws {
        let baseKeys = RubricLoader.questionCacheKeys(for: makeTestRubric())
        let tunedKeys = RubricLoader.questionCacheKeys(
            for: makeTestRubric(
                hardGateThreshold: 0.65,
                hardGateQualityWeight: 0.7,
                compositionWeight: 0.25
            )
        )

        #expect(baseKeys == tunedKeys)
    }

    @Test func weightTuningReusesSQLiteAnswersWithoutAdditionalAPICalls() async throws {
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B")
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let cache = try SQLiteAnswerCache(path: ":memory:")
        let engine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: client,
            answerCache: cache,
            maxDecodeConcurrency: 1,
            maxNetworkConcurrency: 1
        )
        let asset = makeAsset(stem: "weight-tuning-frame")

        let firstReport = try await engine.cull(assets: [asset], rubric: makeTestRubric())
        let tunedReport = try await engine.cull(
            assets: [asset],
            rubric: makeTestRubric(hardGateQualityWeight: 0.65, compositionWeight: 0.35)
        )

        #expect(await transport.callCount() == 1)
        #expect(firstReport.evaluations.first?.cachedQuestionCount == 0)
        #expect(tunedReport.evaluations.first?.cachedQuestionCount == 2)
        #expect(abs((firstReport.evaluations.first?.weightedScore ?? 0) - 0.875) < 0.000_000_001)
        #expect(abs((tunedReport.evaluations.first?.weightedScore ?? 0) - 0.89125) < 0.000_000_001)
        #expect(await cache.stats().entryCount == 2)
    }

    @Test func reportPickMinReclassificationUsesNormalizedWeightedScore() throws {
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let rubric = makeTestRubric()
        let evaluations = [0.64, 0.65, 0.66].enumerated().map { index, weightedScore in
            makeEvaluation(
                id: "threshold-\(index)",
                stem: "threshold-\(index)",
                verdict: .review,
                weightedScore: weightedScore
            )
        }
        let report = CullReport(
            model: rubric.model,
            rubricVersion: rubric.version,
            generatedAt: Date(timeIntervalSince1970: 0),
            evaluations: evaluations
        )
        let policy = ThresholdPolicy(
            hardRejectThreshold: 0.8,
            minConfidence: 0.55,
            pickMinScore: 0.65,
            reviewMinScore: 0.48,
            starCutoffs: rubric.thresholds.starCutoffs
        )

        let reevaluated = evaluator.reevaluate(report: report, rubric: rubric, thresholds: policy)

        #expect(reevaluated.evaluations.map(\.verdict) == [.review, .pick, .pick])
        #expect(reevaluated.evaluations.map(\.weightedScore) == [0.64, 0.65, 0.66])
    }

    @Test func evaluatorUsesDefaultRubricNormalizedScoreScale() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let packageRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let rubric = try RubricLoader.load(
            url: packageRoot
                .appendingPathComponent("rubrics")
                .appendingPathComponent("default-photography.json")
        )
        let evaluator = DecisionEvaluator(now: { Date(timeIntervalSince1970: 0) })
        let asset = makeAsset(stem: "default-rubric-frame")

        func answers(score rawScore: Double) -> [String: DecisionAnswer] {
            var answers: [String: DecisionAnswer] = [:]
            for gate in rubric.hardGates {
                answers[gate.id] = .noul(noul: 0.1, confidence: 0.95)
            }
            for scoreQuestion in rubric.aestheticScores {
                answers[scoreQuestion.id] = .score(
                    score: rawScore,
                    probabilities: [:],
                    legend: [:],
                    confidence: 0.95
                )
            }
            return answers
        }

        let strong = evaluator.evaluate(asset: asset, answers: answers(score: 4), rubric: rubric)
        let competent = evaluator.evaluate(asset: asset, answers: answers(score: 3), rubric: rubric)
        let marginal = evaluator.evaluate(asset: asset, answers: answers(score: 2), rubric: rubric)

        #expect(abs(strong.weightedScore - 0.957_471_264_367_816) < 0.000_000_001)
        #expect(strong.verdict == .pick)
        #expect(abs(competent.weightedScore - 0.813_793_103_448_276) < 0.000_000_001)
        #expect(competent.verdict == .pick)
        #expect(abs(marginal.weightedScore - 0.670_114_942_528_736) < 0.000_000_001)
        #expect(marginal.verdict == .pick)
    }

    @Test func cullEngineBurstChampionPassCrownsWinningFrame() async throws {
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B", aestheticScore: 4)
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let cache = try SQLiteAnswerCache(path: ":memory:")
        let engine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: client,
            answerCache: cache,
            maxDecodeConcurrency: 2,
            maxNetworkConcurrency: 2
        )
        let assets = [
            makeAsset(stem: "frame-a", burstGroupID: "burst-1"),
            makeAsset(stem: "frame-b", burstGroupID: "burst-1"),
        ]

        let report = try await engine.cull(assets: assets, rubric: makeTestRubric())

        #expect(report.evaluations.count == 2)
        let nonChampion = try #require(report.evaluations.first { $0.stem == "frame-a" })
        let champion = try #require(report.evaluations.first { $0.stem == "frame-b" })
        #expect(nonChampion.isBurstChampion == false)
        #expect(nonChampion.verdict == .review)
        #expect(nonChampion.starRating == 4)
        #expect(champion.isBurstChampion)
        #expect(champion.verdict == .pick)
        #expect(champion.starRating == 5)
        #expect(report.evaluations.filter { $0.verdict == .pick }.count == 1)
        #expect(await transport.callCount() == 3)

        let burstRequestRecord = try #require(await transport.requests().last)
        let burstRequest = try JSONDecoder().decode(CreateDecisionRequest.self, from: burstRequestRecord.body)
        #expect(Set(burstRequest.questions.keys) == ["burst_champion"])
        #expect(burstRequest.input.count == 4)
        #expect(burstRequest.input[0] == .text("Photo A"))
        #expect(burstRequest.input[2] == .text("Photo B"))
    }

    @Test func cullEngineLeavesUnresolvedBurstVerdictsUncapped() async throws {
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "tie", aestheticScore: 4)
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let engine = CullEngine(
            renditionExtractor: StaticRenditionExtractor(),
            decisionsClient: client,
            answerCache: try SQLiteAnswerCache(path: ":memory:"),
            maxDecodeConcurrency: 2,
            maxNetworkConcurrency: 2
        )
        let assets = [
            makeAsset(stem: "tie-frame-a", burstGroupID: "burst-1"),
            makeAsset(stem: "tie-frame-b", burstGroupID: "burst-1"),
        ]

        let report = try await engine.cull(assets: assets, rubric: makeTestRubric())

        #expect(report.evaluations.allSatisfy { !$0.isBurstChampion })
        #expect(report.evaluations.map(\.verdict) == [.pick, .pick])
        #expect(report.evaluations.map(\.starRating) == [5, 5])
    }

    @Test func scanAndCullBurstClusteringDecodesEachAssetOnce() async throws {
        let jpegData = try makeFeaturePrintJPEGData()
        let renditionExtractor = CountingRenditionExtractor(jpegData: jpegData)
        let transport = MockHTTPTransport { request in
            try makeAutomaticDecisionResponse(for: request, selectedChoice: "B")
        }
        let client = DecisionsAPIClient(
            apiKey: "test-api-key",
            baseURL: try #require(URL(string: "https://unit.test")),
            transport: transport,
            maxRetries: 0,
            baseRetryDelay: 0
        )
        let engine = CullEngine(
            renditionExtractor: renditionExtractor,
            decisionsClient: client,
            answerCache: try SQLiteAnswerCache(path: ":memory:"),
            featurePrintExtractor: VisionFeaturePrintExtractor(),
            maxDecodeConcurrency: 2,
            maxNetworkConcurrency: 1
        )
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let assets = (0..<4).map { index in
            makeAsset(
                stem: "single-pass-frame-\(index)",
                captureDate: baseDate.addingTimeInterval(Double(index) * 0.5)
            )
        }

        let report = try await engine.scanAndCull(
            assets: assets,
            rubric: makeTestRubric(),
            options: CullEngineOptions(
                enableBurstClustering: true,
                burstClusterer: BurstClusterer(maxVisualDistance: 0.55)
            )
        )

        #expect(await renditionExtractor.count() == 4)
        #expect(Set(report.evaluations.compactMap(\.burstGroupID)).count == 1)
        #expect(report.evaluations.count == 4)
        #expect(report.evaluations.filter { $0.isBurstChampion }.count == 1)
    }

    @Test func evalRunnerComputesExactAUCForPerfectSeparationAndTies() throws {
        let runner = EvalRunner()
        let perfectManifest = EvalManifest(
            version: "test",
            samples: [
                makeSample(id: "positive-1", shoot: "shoot", stem: "positive-1", label: .positive),
                makeSample(id: "positive-2", shoot: "shoot", stem: "positive-2", label: .positive),
                makeSample(id: "negative-1", shoot: "shoot", stem: "negative-1", label: .negative),
                makeSample(id: "negative-2", shoot: "shoot", stem: "negative-2", label: .negative),
            ]
        )
        let perfectReport = CullReport(
            model: "test-model",
            rubricVersion: "test",
            generatedAt: Date(timeIntervalSince1970: 0),
            evaluations: [
                makeEvaluation(id: "shoot/positive-1", stem: "positive-1", verdict: .pick, weightedScore: 0.95),
                makeEvaluation(id: "shoot/positive-2", stem: "positive-2", verdict: .pick, weightedScore: 0.8),
                makeEvaluation(id: "shoot/negative-1", stem: "negative-1", verdict: .review, weightedScore: 0.3),
                makeEvaluation(id: "shoot/negative-2", stem: "negative-2", verdict: .reject, weightedScore: 0.9),
            ]
        )

        let perfectMetrics = runner.evaluate(manifest: perfectManifest, report: perfectReport)
        #expect(perfectMetrics.auc == 1)
        #expect(perfectMetrics.confusionMatrix.truePositives == 2)
        #expect(perfectMetrics.confusionMatrix.falsePositives == 0)
        #expect(perfectMetrics.confusionMatrix.falseNegatives == 0)
        #expect(perfectMetrics.confusionMatrix.trueNegatives == 2)
        #expect(perfectMetrics.probabilityHistogram.binEdges.count == 11)
        #expect(perfectMetrics.probabilityHistogram.counts.count == 20)
        #expect(perfectMetrics.probabilityHistogram.positiveCounts.reduce(0, +) == 2)
        #expect(perfectMetrics.probabilityHistogram.negativeCounts.reduce(0, +) == 2)

        let tiedManifest = EvalManifest(
            version: "test",
            samples: [
                makeSample(id: "positive", shoot: "shoot", stem: "positive", label: .positive),
                makeSample(id: "negative", shoot: "shoot", stem: "negative", label: .negative),
            ]
        )
        let tiedReport = CullReport(
            model: "test-model",
            rubricVersion: "test",
            generatedAt: Date(timeIntervalSince1970: 0),
            evaluations: [
                makeEvaluation(id: "positive", stem: "positive", verdict: .review, weightedScore: 0.5),
                makeEvaluation(id: "negative", stem: "negative", verdict: .review, weightedScore: 0.5),
            ]
        )
        #expect(runner.evaluate(manifest: tiedManifest, report: tiedReport).auc == 0.5)

        let sweep = runner.sweepThresholds(manifest: perfectManifest, report: perfectReport, rubric: makeTestRubric())
        #expect(sweep.count == 21)
        #expect(sweep.first?.threshold == 0)
        #expect(sweep.last?.threshold == 1)
        #expect(sweep.allSatisfy { $0.precision >= 0 && $0.precision <= 1 })
    }

    private func makeAsset(stem: String, burstGroupID: String? = nil, captureDate: Date? = nil) -> LogicalAsset {
        LogicalAsset(
            captureStem: stem,
            primaryFileURL: URL(fileURLWithPath: "/tmp/\(stem).jpg"),
            captureDate: captureDate,
            burstGroupID: burstGroupID,
            fileSizeBytes: 3
        )
    }

    private func makeSample(id: String, shoot: String, stem: String, label: SampleLabel) -> LabeledSample {
        LabeledSample(
            id: id,
            shoot: shoot,
            stem: stem,
            primaryPath: "\(shoot)/\(stem).jpg",
            label: label,
            evidenceTier: .pixelVerified
        )
    }

    private func makeEvaluation(
        id: String,
        stem: String,
        verdict: CullVerdict,
        weightedScore: Double,
        isBurstChampion: Bool = false,
        burstGroupID: String? = nil,
        rejectReasons: [String] = []
    ) -> PhotoEvaluation {
        // Every answer of the test rubric, so re-evaluation treats the photo as fully scored.
        let rubric = makeTestRubric()
        return PhotoEvaluation(
            assetID: id,
            stem: stem,
            verdict: verdict,
            starRating: verdict == .reject ? 0 : 3,
            colorLabel: verdict == .reject ? .red : .yellow,
            gateResults: Dictionary(uniqueKeysWithValues: rubric.hardGates.map { ($0.id, 0.0) }),
            scoreResults: Dictionary(uniqueKeysWithValues: rubric.aestheticScores.map { ($0.id, weightedScore) }),
            weightedScore: weightedScore,
            minConfidence: 0.55,
            rejectReasons: rejectReasons,
            isBurstChampion: isBurstChampion,
            burstGroupID: burstGroupID,
            evaluatedAt: Date(timeIntervalSince1970: 0)
        )
    }
}

private struct StaticRenditionExtractor: RenditionExtractor {
    func extractRendition(for asset: LogicalAsset, maximumPixelSize: Int) async throws -> RenditionResult {
        let jpegData = Data("synthetic-jpeg-\(asset.captureStem)-\(maximumPixelSize)".utf8)
        let sha256Hex = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()
        return RenditionResult(
            jpegData: jpegData,
            width: 1_600,
            height: 1_200,
            decodeMs: 0,
            encodeMs: 0,
            usedFallbackFullDecode: false,
            sha256Hex: sha256Hex
        )
    }
}

private actor CountingRenditionExtractor: RenditionExtractor {
    private let sourceJPEGData: Data
    private var extractCount = 0

    init(jpegData: Data) {
        sourceJPEGData = jpegData
    }

    func extractRendition(for asset: LogicalAsset, maximumPixelSize: Int) async throws -> RenditionResult {
        extractCount += 1
        let sha256Hex = SHA256.hash(data: sourceJPEGData).map { String(format: "%02x", $0) }.joined()
        return RenditionResult(
            jpegData: sourceJPEGData,
            width: 512,
            height: 384,
            decodeMs: 0,
            encodeMs: 0,
            usedFallbackFullDecode: false,
            sha256Hex: sha256Hex
        )
    }

    func count() -> Int {
        extractCount
    }
}

private func makeFeaturePrintJPEGData() throws -> Data {
    let width = 512
    let height = 384
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    for index in stride(from: 0, to: pixels.count, by: 4) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        pixels[index] = UInt8((state >> 16) & 0xff)
        pixels[index + 1] = UInt8((state >> 32) & 0xff)
        pixels[index + 2] = UInt8((state >> 48) & 0xff)
        pixels[index + 3] = 255
    }
    let data = Data(pixels)
    guard let provider = CGDataProvider(data: data as CFData),
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
        let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    else {
        throw FeaturePrintJPEGFixtureError.imageFixtureFailed
    }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        output,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw FeaturePrintJPEGFixtureError.imageFixtureFailed
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw FeaturePrintJPEGFixtureError.imageFixtureFailed
    }
    return output as Data
}

private enum FeaturePrintJPEGFixtureError: Error {
    case imageFixtureFailed
}

private actor MockHTTPTransport: HTTPTransport {
    struct RecordedRequest: Sendable {
        let url: URL?
        let method: String?
        let apiKey: String?
        let authorization: String?
        let contentType: String?
        let body: Data
    }

    struct QueuedResponse: Sendable {
        let statusCode: Int
        let body: Data
        let headers: [String: String]

        init(statusCode: Int, body: Data, headers: [String: String] = [:]) {
            self.statusCode = statusCode
            self.body = body
            self.headers = headers
        }
    }

    typealias Handler = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private var handler: Handler?
    private var queuedResponses: [QueuedResponse]
    private var recordedRequests: [RecordedRequest] = []

    init(handler: @escaping Handler) {
        self.handler = handler
        self.queuedResponses = []
    }

    init(responses: [QueuedResponse]) {
        self.handler = nil
        self.queuedResponses = responses
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        recordedRequests.append(
            RecordedRequest(
                url: request.url,
                method: request.httpMethod,
                apiKey: request.value(forHTTPHeaderField: "x-goog-api-key"),
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                contentType: request.value(forHTTPHeaderField: "Content-Type"),
                body: request.httpBody ?? Data()
            )
        )
        if let handler {
            return try await handler(request)
        }
        guard !queuedResponses.isEmpty else {
            throw DecisionsAPIError.invalidResponse
        }
        let queued = queuedResponses.removeFirst()
        return (
            queued.body,
            makeHTTPURLResponse(url: request.url, statusCode: queued.statusCode, headers: queued.headers)
        )
    }

    func callCount() -> Int {
        recordedRequests.count
    }

    func requests() -> [RecordedRequest] {
        recordedRequests
    }
}

private func makeAutomaticSystemOneDecisionResponse(
    for request: URLRequest,
    selectedChoice: String
) throws -> (Data, HTTPURLResponse) {
    let object = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
    let questions = object?["questions"] as? [String: [String: Any]] ?? [:]
    var answers: [String: DecisionAnswer] = [:]
    for (questionID, question) in questions {
        switch question["type"] as? String {
        case "noul":
            answers[questionID] = .noul(noul: 0.1, confidence: 0.95)
        case "score":
            answers[questionID] = .score(
                score: 3.5,
                probabilities: ["3": 1],
                legend: ["3": "strong"],
                confidence: 0.95
            )
        case "choice":
            answers[questionID] = .choice(
                choice: selectedChoice,
                probabilities: [selectedChoice: 1],
                confidence: 0.95
            )
        default:
            continue
        }
    }
    let body = try JSONEncoder().encode(
        CreateDecisionResponse(
            answers: answers,
            usage: DecisionUsage(totalInputTokens: 7, totalOutputTokens: 2, totalTokens: 9)
        )
    )
    return (body, makeHTTPURLResponse(url: request.url, statusCode: 200))
}

private func makeAutomaticDecisionResponse(
    for request: URLRequest,
    selectedChoice: String,
    aestheticScore: Double = 3.5
) throws -> (Data, HTTPURLResponse) {
    let decisionRequest = try JSONDecoder().decode(CreateDecisionRequest.self, from: request.httpBody ?? Data())
    var answers: [String: DecisionAnswer] = [:]
    for (questionID, question) in decisionRequest.questions {
        switch question {
        case .noul:
            answers[questionID] = .noul(noul: 0.1, confidence: 0.95)
        case .score:
            answers[questionID] = .score(
                score: aestheticScore,
                probabilities: ["3": 1],
                legend: ["3": "strong"],
                confidence: 0.95
            )
        case .choice:
            answers[questionID] = .choice(
                choice: selectedChoice,
                probabilities: [selectedChoice: 1],
                confidence: 0.95
            )
        }
    }
    let body = try JSONEncoder().encode(
        CreateDecisionResponse(
            answers: answers,
            usage: DecisionUsage(totalInputTokens: 7, totalOutputTokens: 2, totalTokens: 9)
        )
    )
    return (body, makeHTTPURLResponse(url: request.url, statusCode: 200))
}

private func canonicalJSONData(_ data: Data) throws -> Data {
    let object = try JSONSerialization.jsonObject(with: data)
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

private func makeHTTPURLResponse(url: URL?, statusCode: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
    guard let url, let response = HTTPURLResponse(
        url: url,
        statusCode: statusCode,
        httpVersion: "HTTP/2",
        headerFields: headers
    ) else {
        preconditionFailure("test response must be constructible")
    }
    return response
}

private func emptyDecisionRequest() -> CreateDecisionRequest {
    CreateDecisionRequest(model: "test-model", input: [], questions: [:])
}

private func makeTestRubric(
    hardGateThreshold: Double = 0.8,
    hardGateQualityWeight: Double? = nil,
    compositionWeight: Double = 1,
    hardGateIDs: [String] = ["test_gate"]
) -> RubricConfig {
    RubricConfig(
        version: "test-rubric",
        model: "test-model",
        resolution: .high,
        hardGates: hardGateIDs.map { gateID in
            NoulQuestionSpec(
                id: gateID,
                instructions: "Is this a technical failure?",
                criteria: NoulCriteria(
                    trueDescription: "The defect is present.",
                    falseDescription: "The defect is absent."
                ),
                threshold: hardGateThreshold,
                qualityWeight: hardGateQualityWeight
            )
        },
        aestheticScores: [
            ScoreQuestionSpec(
                id: "composition",
                instructions: "Rate composition.",
                weight: compositionWeight,
                levels: [
                    ScoreLevelSpec(score: 0, description: "poor"),
                    ScoreLevelSpec(score: 1, description: "weak"),
                    ScoreLevelSpec(score: 2, description: "good"),
                    ScoreLevelSpec(score: 3, description: "strong"),
                    ScoreLevelSpec(score: 4, description: "exceptional"),
                ]
            )
        ],
        burstComparison: ChoiceQuestionSpec(
            id: "burst_champion",
            instructions: "Choose the strongest burst frame.",
            minimumFrames: 2,
            maximumFrames: 6,
            tieBreakers: ["sharpness", "expression"]
        ),
        thresholds: ThresholdPolicy(
            hardRejectThreshold: 0.8,
            minConfidence: 0.55,
            pickMinScore: 0.75,
            reviewMinScore: 0.5,
            starCutoffs: StarRatingCutoffs(one: 0.2, two: 0.4, three: 0.6, four: 0.8, five: 0.95)
        )
    )
}

private func replacingHighestScoreDescription(in rubric: RubricConfig, questionID: String) -> RubricConfig {
    let scores = rubric.aestheticScores.map { question in
        guard question.id == questionID else {
            return question
        }
        return ScoreQuestionSpec(
            id: question.id,
            instructions: question.instructions,
            weight: question.weight,
            levels: question.levels.map { level in
                if level.score == question.levels.count - 1 {
                    ScoreLevelSpec(score: level.score, description: "changed exceptional description")
                } else {
                    level
                }
            }
        )
    }
    return RubricConfig(
        version: rubric.version,
        model: rubric.model,
        resolution: rubric.resolution,
        hardGates: rubric.hardGates,
        aestheticScores: scores,
        burstComparison: rubric.burstComparison,
        thresholds: rubric.thresholds
    )
}
