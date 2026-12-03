import XCTest
@testable import CosignCore

final class FakeModelRunner: ModelRunnerProtocol, @unchecked Sendable {
    var handler: (ModelCallRequest) async throws -> ModelCallResponse

    init(handler: @escaping (ModelCallRequest) async throws -> ModelCallResponse) {
        self.handler = handler
    }

    func call(_ request: ModelCallRequest) async throws -> ModelCallResponse {
        try await handler(request)
    }
}

final class CosignCoreTests: XCTestCase {
    func testAGYModelCatalogParsing() {
        let sample = """
        Fetching available models...
        gemini-4-neon-high\tGemini 4 Neon (High)
        gemini-4-hydrogen-high\tGemini 4 Hydrogen (High)
        gemini-4-carbon-medium\tGemini 4 Carbon (Medium)
        """
        let models = ModelDiscoveryService.parseAGYModelsOutput(sample)
        XCTAssertEqual(models.count, 3)
        XCTAssertEqual(models[0].id, "gemini-4-neon-high")
        XCTAssertEqual(models[0].familyGroup, "Gemini 4 Neon")
        XCTAssertEqual(models[1].familyGroup, "Gemini 4 Hydrogen")
        XCTAssertEqual(models[2].familyGroup, "Gemini 4 Carbon")
        XCTAssertTrue(models[0].effortEmbeddedInID)
    }

    func testCodexAndClaudeCatalogParsing() throws {
        let codexJSON = """
        {
          "models": [
            {"slug": "gpt-6.2-sol", "display_name": "GPT-6.2-Sol", "visibility": "list"},
            {"slug": "gpt-reserve", "display_name": "Hidden", "visibility": "hide"}
          ]
        }
        """.data(using: .utf8)!
        let codexModels = ModelDiscoveryService.parseCodexModelsCache(codexJSON)
        XCTAssertEqual(codexModels.count, 1)
        XCTAssertEqual(codexModels.first?.id, "gpt-6.2-sol")

        let claudeJSON = """
        {
          "catalog": {
            "config": {
              "models": [
                {
                  "id": "claude-opus-5-5",
                  "name": "Opus 5.5",
                  "thinking": {
                    "effort_options": [{"id": "low"}, {"id": "high"}, {"id": "max"}]
                  }
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!
        let claudeModels = ModelDiscoveryService.parseClaudeCatalogJSON(claudeJSON)
        XCTAssertEqual(claudeModels.count, 1)
        XCTAssertEqual(claudeModels.first?.displayName, "Claude Opus 5.5")
        XCTAssertEqual(claudeModels.first?.supportedEfforts, [.low, .high, .max])
    }

    func testJSONExtractorHandlesMarkdownFences() {
        let wrapped = """
        Here is my JSON response:
        ```json
        {
          "stance": "challenging",
          "spoken_take": "[chuckle] Hold on Marcus, that assumes zero latency."
        }
        ```
        """
        let obj = JSONExtractor.parseObject(wrapped)
        XCTAssertEqual(obj?["stance"] as? String, "challenging")
        XCTAssertEqual(obj?["spoken_take"] as? String, "[chuckle] Hold on Marcus, that assumes zero latency.")
    }

    func testInterviewThenAutomaticDebateToVerdictFlow() async throws {
        let personas = DefaultRoster.personas
        let moderator = personas.first { $0.role == .moderator }!
        let debaters = Array(personas.filter { $0.role == .debater }.prefix(3))

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("INTAKE TRIAGE") {
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                return ModelCallResponse(rawText: """
                {
                  "session_title": "Local AI Council App",
                  "needs_interview": true,
                  "spoken_intro": "Love the spark here—two quick questions before the panel locks horns.",
                  "thought_process": "Scope and audience are unspecified.",
                  "questions": [
                    {
                      "asked_by": "Marcus",
                      "question": "Is this strictly a personal Mac tool or commercial SaaS?",
                      "why_it_matters": "Changes auth and hosting completely.",
                      "quick_options": ["Personal Mac app", "Commercial SaaS"]
                    }
                  ]
                }
                """, durationMs: 42)
            } else if req.systemPrompt.contains("ROUND 1") {
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                return ModelCallResponse(rawText: """
                {
                  "stance": "opening",
                  "spoken_take": "Keep it 100% local on macOS and lean into subscription CLIs.",
                  "thought_process": "Deep opening analysis.",
                  "key_points": ["Zero API burn", "Fast iteration"],
                  "tools_used": "Inspected iSmith/Makefile"
                }
                """, durationMs: 55)
            } else if req.systemPrompt.contains("DIRECT THE FLOOR") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "spoken_take": "Sable and Marcus, hash out how CLI permissions work without colliding.",
                  "thought_process": "Focusing the room.",
                  "key_points": ["Write safety"]
                }
                """, durationMs: 30)
            } else if req.systemPrompt.contains("DIRECT EXCHANGE ON THE FLOOR") {
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                return ModelCallResponse(rawText: """
                {
                  "stance": "replying",
                  "target_persona": "Sable",
                  "spoken_take": "Good catch Sable—Vera holds the write lock until we converge.",
                  "thought_process": "Sequential write lock.",
                  "key_points": ["Single writer"]
                }
                """, durationMs: 40)
            } else if req.systemPrompt.contains("LIVE INTER-PERSONA DEBATE") {
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                if req.systemPrompt.contains("Sable") {
                    return ModelCallResponse(rawText: """
                    {
                      "stance": "challenging",
                      "target_persona": "Marcus",
                      "spoken_take": "[chuckle] Marcus, what stops three parallel CLIs from editing the same file?",
                      "direct_question_for_peer": "How do you prevent parallel write collisions?",
                      "thought_process": "Testing write lock.",
                      "key_points": ["Parallel write hazard"]
                    }
                    """, durationMs: 60)
                }
                return ModelCallResponse(rawText: """
                {
                  "stance": "cosigning",
                  "target_persona": "Marcus",
                  "spoken_take": "Sequential Chair-coordinated writes solve that cleanly.",
                  "thought_process": "Verified.",
                  "key_points": ["Co-sign"]
                }
                """, durationMs: 60)
            } else if req.systemPrompt.contains("ASSIGNED TASK:") {
                // Coordinated execution MUST unlock full read-write access!
                XCTAssertEqual(req.toolPhase, .coordinatedReadWrite)
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "target_persona": "Vera",
                  "spoken_take": "Updated README.md and verified all package tests pass.",
                  "thought_process": "Edited README.md cleanly.",
                  "key_points": ["Updated README.md"],
                  "tools_used": "Edited README.md, ran swift test"
                }
                """, durationMs: 85)
            } else {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Build a Native macOS App Over Subscription CLIs",
                  "spoken_verdict": "The council agrees: full CLI research during debate, and Chair-coordinated sequential writes.",
                  "recommendation": "Use SwiftUI + Sparkle + local Chatterbox Turbo.",
                  "action_steps": ["Scaffold XcodeGen", "Coordinate CLI writes"],
                  "key_tradeoffs": ["Mac-only vs zero marginal API cost"],
                  "cosigned_by": ["Marcus", "Sable", "Orion"],
                  "dissents": [],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {
                      "assigned_to": "Marcus",
                      "task_instruction": "Update README.md with CLI tool modes",
                      "target_scope": "README.md"
                    }
                  ],
                  "thought_process": "All three converged."
                }
                """, durationMs: 70)
            }
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let speechBox = LockedBox<[SpeechQueueItem]>([])
        let initial = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: 2
        )

        // Step 1: Pauses for interview
        let afterIntake = try await orchestrator.submitUserMessage(
            text: "I have a half-baked idea for an AI council app.",
            into: initial,
            moderator: moderator,
            debaters: debaters
        ) { event in
            if case .enqueueSpeech(let item) = event {
                speechBox.withLock { $0.append(item) }
            }
        }

        XCTAssertEqual(afterIntake.stage, .awaitingInterviewAnswers)
        XCTAssertEqual(afterIntake.title, "Local AI Council App")
        XCTAssertEqual(speechBox.withLock { $0.count }, 1)

        guard case .interview(let exchange) = afterIntake.entries.last else {
            XCTFail("Expected interview card")
            return
        }
        var answered = exchange.questions
        answered[0].answer = "Personal Mac app"

        // Step 2: Submit interview answers -> runs Round 1 + Round 2 (converges early!) + Verdict
        let completed = try await orchestrator.submitInterviewAnswers(
            exchangeID: exchange.id,
            updatedQuestions: answered,
            skipped: false,
            into: afterIntake,
            moderator: moderator,
            debaters: debaters
        ) { event in
            if case .enqueueSpeech(let item) = event {
                speechBox.withLock { $0.append(item) }
            }
        }

        XCTAssertEqual(completed.stage, .completed)
        let turns = completed.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry { return t }
            return nil
        }
        // Verify Chair floor direction, direct peer reply, and Chair-coordinated execution all occurred!
        XCTAssertTrue(turns.contains(where: { $0.stance == .moderating }))
        XCTAssertTrue(turns.contains(where: { $0.stance == .replying }))
        XCTAssertTrue(turns.contains(where: { $0.stance == .executing }))

        let verdicts = completed.entries.compactMap { entry -> CosignVerdict? in
            if case .verdict(let v) = entry { return v }
            return nil
        }
        XCTAssertEqual(verdicts.first?.wasExecuted, true)
        XCTAssertGreaterThanOrEqual(speechBox.withLock { $0.count }, 10)
    }

    func testResumeInterruptedDebateAndSingleSeatFailureResilience() async throws {
        let personas = DefaultRoster.personas
        let moderator = personas.first { $0.role == .moderator }!
        let debaters = Array(personas.filter { $0.role == .debater }.prefix(3))

        // Simulate one seat failing while the other two succeed
        let runner = FakeModelRunner { req in
            if req.provider == .claude {
                throw ModelRunnerError.processFailed("Simulated provider outage")
            }
            return ModelCallResponse(rawText: """
            {
              "stance": "cosigning",
              "headline": "Resilient Verdict",
              "spoken_verdict": "Here is our verdict.",
              "recommendation": "Ship it.",
              "spoken_take": "Solid plan.",
              "supporting_notes": "Notes here.",
              "key_points": ["Point 1"]
            }
            """, durationMs: 25)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        var erroredSession = DebateSession(
            title: "Interrupted Session",
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: 1,
            stage: .error,
            entries: [
                .userPrompt(UserPromptMessage(text: "Test prompt")),
                .roundBanner(RoundBanner(roundNumber: 1, title: "Round 1", subtitle: "")),
                .systemNote(UUID(), "Previous error")
            ]
        )

        erroredSession = try await orchestrator.resumeInterruptedDebate(
            into: erroredSession,
            moderator: moderator,
            debaters: debaters
        ) { _ in }

        XCTAssertEqual(erroredSession.stage, .completed)
        let hasVerdict = erroredSession.entries.contains {
            if case .verdict = $0 { return true }
            return false
        }
        XCTAssertTrue(hasVerdict)
    }

    func testSessionStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        let personas = store.loadPersonas()
        XCTAssertGreaterThanOrEqual(personas.count, 4)

        var session = DebateSession(
            title: "Test Session",
            moderatorID: DefaultRoster.veraID,
            debaterIDs: [DefaultRoster.marcusID, DefaultRoster.sableID, DefaultRoster.orionID]
        )
        session.entries.append(.userPrompt(UserPromptMessage(text: "Hello panel")))
        store.saveSession(session)

        let reloaded = store.loadSessions()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.title, "Test Session")
    }

    func testHandoffPromptBuilderIncludesContextStepsFollowUpsAndStripsVocalTags() {
        let exchange = InterviewExchange(
            moderatorID: DefaultRoster.veraID,
            moderatorName: "Vera",
            moderatorAccentHex: "#F59E0B",
            spokenIntro: "Quick check.",
            questions: [
                InterviewQuestion(
                    askedByName: "Marcus",
                    question: "Should we trim partner rev-share from the draft?",
                    whyItMatters: "Focuses the pitch.",
                    answer: "Yes, trim rev-share for now"
                )
            ],
            isSubmitted: true,
            wasSkipped: false
        )

        let verdict = CosignVerdict(
            moderatorID: DefaultRoster.veraID,
            moderatorName: "Vera",
            headline: "Sharpen APPLICATION.md Around Playable Core",
            spokenVerdict: "[chuckle] Cut the rev-share layer and ship 10 Steam playtest keys first.",
            recommendation: "Focus APPLICATION.md on the core multiplayer loop and measurable playtest retention.",
            actionSteps: [
                "Rewrite APPLICATION.md executive summary",
                "Invite 10 external Steam playtesters",
                "Archive deferred rev-share notes"
            ],
            keyTradeoffs: ["Narrower pitch scope in exchange for higher fellowship credibility"],
            cosignedNames: ["Marcus", "Orion"],
            dissents: [
                MinorityDissent(
                    personaName: "Sable",
                    accentHex: "#EF4444",
                    coreObjection: "Do not claim retention metrics until external sessions complete."
                )
            ],
            executionAssignments: [
                ExecutionAssignment(
                    assignedPersonaName: "Marcus",
                    taskInstruction: "Remove partner rev-share section and tighten traction milestones.",
                    targetScope: "APPLICATION.md"
                )
            ]
        )

        let followUpTurn = DebateTurn(
            roundNumber: 4,
            roundLabel: "Follow-Up",
            personaID: DefaultRoster.marcusID,
            personaName: "Marcus",
            personaTitle: "The Pragmatist",
            avatarSymbol: "hammer.fill",
            accentHex: "#10B981",
            provider: .codex,
            modelLabel: "GPT-6.2-Sol",
            stance: .replying,
            spokenTake: "[sigh] Keep the budget table under three rows too.",
            thoughtProcess: "Concise table constraint."
        )

        let session = DebateSession(
            title: "Fellowship Pitch",
            moderatorID: DefaultRoster.veraID,
            debaterIDs: [DefaultRoster.marcusID, DefaultRoster.sableID, DefaultRoster.orionID],
            workspacePath: "/Volumes/Cache/repos/LastShard",
            stage: .completed,
            entries: [
                .userPrompt(UserPromptMessage(text: "Review our fellowship application.")),
                .interview(exchange),
                .verdict(verdict),
                .userPrompt(UserPromptMessage(text: "What about the budget table?")),
                .turn(followUpTurn)
            ]
        )

        let prompt = HandoffPromptBuilder.build(
            session: session,
            verdict: verdict,
            selectedStepIndices: [0, 1],
            includeFileAssignments: true,
            includeGuardrails: true,
            extraUserNote: "Preserve existing markdown headings where possible."
        )

        XCTAssertTrue(prompt.contains("`/Volumes/Cache/repos/LastShard`"))
        XCTAssertTrue(prompt.contains("Yes, trim rev-share for now"))
        XCTAssertFalse(prompt.contains("[chuckle]"))
        XCTAssertFalse(prompt.contains("[sigh]"))
        XCTAssertTrue(prompt.contains("1. Rewrite APPLICATION.md executive summary"))
        XCTAssertTrue(prompt.contains("2. Invite 10 external Steam playtesters"))
        XCTAssertFalse(prompt.contains("Archive deferred rev-share notes"))
        XCTAssertTrue(prompt.contains("`APPLICATION.md`"))
        XCTAssertTrue(prompt.contains("Keep the budget table under three rows too."))
        XCTAssertTrue(prompt.contains("**Watchout (Sable):**"))
        XCTAssertTrue(prompt.contains("Preserve existing markdown headings where possible."))
    }

    func testCollaborativeBuildModeAndVerificationFixLoop() async throws {
        let personas = DefaultRoster.personas
        let moderator = personas.first { $0.role == .moderator }!
        let debaters = Array(personas.filter { $0.role == .debater }.prefix(3))
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-build-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        let runner = FakeModelRunner { req in
            XCTAssertEqual(req.workspacePath, tempBuildDir.path)
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {
                  "session_title": "Markdown CLI Converter",
                  "needs_interview": false,
                  "spoken_intro": "",
                  "supporting_notes": "Greenfield empty folder.",
                  "questions": []
                }
                """, durationMs: 20)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                return ModelCallResponse(rawText: """
                {
                  "stance": "building",
                  "spoken_take": "(laugh) Let's keep it dependency-free Python with pytest tests.",
                  "supporting_notes": "src/md2html.py + tests/test_md2html.py",
                  "key_points": ["Zero deps"],
                  "tools_used": "Checked empty build folder"
                }
                """, durationMs: 30)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Build Zero-Dep Markdown CLI + Pytest Suite",
                  "spoken_verdict": "Marcus builds the parser and CLI, Orion writes the tests and README, then Sable runs QA.",
                  "recommendation": "Two parallel workstreams followed by QA gate.",
                  "action_steps": ["Implement parser", "Add tests"],
                  "cosigned_by": ["Marcus", "Orion", "Sable"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {
                      "assigned_to": "Marcus",
                      "wave": 1,
                      "task_instruction": "Create md2html.py",
                      "target_scope": "md2html.py"
                    },
                    {
                      "assigned_to": "Orion",
                      "wave": 1,
                      "task_instruction": "Create test_md2html.py",
                      "target_scope": "test_md2html.py"
                    }
                  ]
                }
                """, durationMs: 35)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                XCTAssertEqual(req.toolPhase, .coordinatedReadWrite)
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "spoken_take": "Implemented assigned module cleanly.",
                  "supporting_notes": "Wrote files.",
                  "key_points": ["Created files"],
                  "tools_used": "Wrote module"
                }
                """, durationMs: 40)
            } else if req.systemPrompt.contains("ADVERSARIAL QA & VERIFICATION GATE") {
                XCTAssertEqual(req.toolPhase, .coordinatedReadWrite)
                // Simulate Sable catching 1 bug so the auto-fix pass runs!
                return ModelCallResponse(rawText: """
                {
                  "stance": "verifying",
                  "verification_passed": false,
                  "spoken_take": "(sigh) Caught one bug—fenced code blocks drop blank lines.",
                  "issues_found": ["Preserve blank lines inside fenced code blocks in md2html.py"],
                  "files_summary": ["md2html.py — CLI parser", "test_md2html.py — unit tests"],
                  "how_to_run": "python3 md2html.py README.md",
                  "supporting_notes": "1 failing test.",
                  "key_points": ["1 edge case caught"]
                }
                """, durationMs: 45)
            } else if req.systemPrompt.contains("ISSUES TO FIX AND RE-VERIFY") {
                XCTAssertEqual(req.toolPhase, .coordinatedReadWrite)
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "verification_passed": true,
                  "spoken_take": "Fixed fenced code block blank lines and all 8 tests now pass.",
                  "files_summary": ["md2html.py — fixed code block handling"],
                  "how_to_run": "python3 md2html.py input.md",
                  "supporting_notes": "All tests green.",
                  "key_points": ["8/8 tests passing"]
                }
                """, durationMs: 40)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 10)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let buildSession = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: false,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Build a Markdown to HTML CLI converter with tests.",
            into: buildSession,
            moderator: moderator,
            debaters: debaters
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempBuildDir.path))

        let turns = finished.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry { return t }
            return nil
        }
        // 3 huddle + 2 workstreams + 1 QA gate + 1 fix pass = 7 turns
        XCTAssertEqual(turns.count, 7)
        XCTAssertTrue(turns.contains(where: { $0.stance == .verifying && $0.personaName == "Sable" }))

        let verdict = finished.entries.compactMap { entry -> CosignVerdict? in
            if case .verdict(let v) = entry { return v }
            return nil
        }.first
        XCTAssertEqual(verdict?.wasExecuted, true)
        XCTAssertEqual(verdict?.buildReport?.verificationPassed, true)
        XCTAssertEqual(verdict?.buildReport?.verifierName, "Sable")
        XCTAssertEqual(verdict?.buildReport?.howToRun, "python3 md2html.py input.md")
    }

    func testUnescapedInteriorQuotesRepairAndSessionHealing() {
        // Reproduces Orion's exact failure: unescaped quotes inside markdown backticks in `supporting_notes`
        let malformedRaw = """
        {
          "stance": "building",
          "spoken_take": "Marcus, Sable, treat this Fellowship build like a stage spotlight. (laugh) Match by label instead of hardcoded indices.",
          "supporting_notes": "Keep `"Run the world (DM)"` selected while calling `ApplyServerChoice()`.",
          "key_points": ["Reversible config", "Protocol 62"],
          "tools_used": "Inspected NetBootstrap.cs"
        }
        """

        let parsed = JSONExtractor.parseObject(malformedRaw)
        XCTAssertEqual(parsed?["stance"] as? String, "building")
        XCTAssertEqual(
            parsed?["spoken_take"] as? String,
            "Marcus, Sable, treat this Fellowship build like a stage spotlight. (laugh) Match by label instead of hardcoded indices."
        )
        XCTAssertTrue((parsed?["supporting_notes"] as? String)?.contains("\"Run the world (DM)\"") == true)
        XCTAssertEqual((parsed?["key_points"] as? [String])?.count, 2)

        // Verify retroactive healing on an already-saved broken turn
        let brokenTurn = DebateTurn(
            roundNumber: 1,
            roundLabel: "Build Huddle",
            personaID: DefaultRoster.orionID,
            personaName: "Orion",
            personaTitle: "The Lateral Thinker",
            avatarSymbol: "sparkles",
            accentHex: "#60A5FA",
            provider: .agy,
            modelLabel: "Gemini 4 Neon",
            stance: .building,
            spokenTake: "{\n  \"stance\": \"building\",\n  \"spoken_take\": \"Marcus, Sable, treat this Fellowship build",
            thoughtProcess: malformedRaw
        )
        var session = DebateSession(
            moderatorID: DefaultRoster.veraID,
            debaterIDs: [DefaultRoster.orionID],
            entries: [.turn(brokenTurn)]
        )
        XCTAssertTrue(DebateOrchestrator.healSessionIfNeeded(&session))
        if case .turn(let healed) = session.entries[0] {
            XCTAssertFalse(healed.spokenTake.contains("\"stance\""))
            XCTAssertFalse(healed.spokenTake.hasPrefix("{"))
            XCTAssertTrue(healed.spokenTake.hasPrefix("Marcus, Sable, treat this Fellowship build"))
            XCTAssertEqual(healed.toolsActivitySummary, "Inspected NetBootstrap.cs")
        } else {
            XCTFail("Expected healed turn")
        }
    }

    func testTaskBuildCrewRosterAndUpgradeMerge() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        // Simulate an older v1.0 install that only saved the original 4 personas and 1 preset
        let legacyPersonas = Array(DefaultRoster.personas.prefix(4))
        let legacyPresets = [DefaultRoster.presets[0]]
        store.savePersonas(legacyPersonas)
        store.savePresets(legacyPresets)

        let mergedPersonas = store.loadPersonas()
        let mergedPresets = store.loadPresets()

        XCTAssertTrue(mergedPersonas.contains(where: { $0.id == DefaultRoster.atlasID && $0.name == "Atlas" }))
        XCTAssertTrue(mergedPersonas.contains(where: { $0.id == DefaultRoster.forgeID && $0.name == "Forge" }))
        XCTAssertTrue(mergedPersonas.contains(where: { $0.id == DefaultRoster.emberID && $0.name == "Ember" }))
        XCTAssertTrue(mergedPersonas.contains(where: { $0.id == DefaultRoster.rookID && $0.name == "Rook" }))
        XCTAssertTrue(mergedPersonas.contains(where: { $0.id == DefaultRoster.wardenID && $0.name == "Warden" }))
        XCTAssertTrue(mergedPresets.contains(where: { $0.id == DefaultRoster.taskBuildCrewPresetID && $0.name == "Task & Build Crew" }))
    }

    func testCompletenessReviewerRemediationLoopAndBlockerEscapeHatch() async throws {
        let allPersonas = DefaultRoster.personas
        let moderator = allPersonas.first { $0.id == DefaultRoster.atlasID }!
        let debaters = [
            allPersonas.first { $0.id == DefaultRoster.emberID }!,
            allPersonas.first { $0.id == DefaultRoster.rookID }!,
        ]
        // Warden uses OpenAI (.codex), auditing an AGY Chair + Gemini/Claude build crew!
        let warden = allPersonas.first { $0.id == DefaultRoster.wardenID }!
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-completeness-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        let auditCalls = LockedBox<Int>(0)

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {"session_title": "Survive Night One", "needs_interview": false, "questions": []}
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                return ModelCallResponse(rawText: """
                {"stance": "building", "spoken_take": "Let's wire character prefabs and onboarding hints.", "supporting_notes": "Plan"}
                """, durationMs: 10)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Ship Night One Visuals & Onboarding",
                  "spoken_verdict": "Ember wires prefabs and onboarding, Rook runs QA.",
                  "recommendation": "Wire 4 Synty prefabs into StreetKit and add judge HUD hint.",
                  "action_steps": ["Wire 4 Synty prefabs into StreetKit", "Upload signed build to Steamworks"],
                  "cosigned_by": ["Ember", "Rook"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {
                      "assigned_to": "Ember",
                      "wave": 1,
                      "task_instruction": "Stage prefabs and wire StreetKit",
                      "target_scope": "StreetKit.cs"
                    }
                  ]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                return ModelCallResponse(rawText: """
                {"stance": "executing", "spoken_take": "Staged prefabs.", "supporting_notes": "Initial pass"}
                """, durationMs: 15)
            } else if req.systemPrompt.contains("ADVERSARIAL QA & VERIFICATION GATE") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "verifying",
                  "verification_passed": true,
                  "spoken_take": "42/42 EditMode tests compile and pass.",
                  "files_summary": ["StreetKit.cs — staged assets"],
                  "how_to_run": "unity -runTests"
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("100% SPEC-TO-DISK COMPLETENESS AUDIT") {
                XCTAssertEqual(req.provider, warden.provider)
                XCTAssertEqual(req.toolPhase, .researchAndInspect)
                let passNum = auditCalls.withLock { n -> Int in
                    n += 1
                    return n
                }
                if passNum == 1 {
                    return ModelCallResponse(rawText: """
                    {
                      "stance": "challenging",
                      "is_complete": false,
                      "completeness_percent": 65,
                      "spoken_take": "Tests pass, but StreetKit still leaves the four character visual slots null, and Steamworks upload hasn't been addressed.",
                      "missing_items": [
                        "Assign the 4 Synty character prefabs into StreetKit slots instead of fallback capsules",
                        "Upload build to Steamworks or document credential blocker"
                      ],
                      "accepted_blockers": [],
                      "supporting_notes": "Audited StreetKit.prefab on disk.",
                      "key_points": ["65% complete", "2 missing items"]
                    }
                    """, durationMs: 25)
                } else {
                    // Ensure Pass 2 receives the team's documented blocker reason in userPrompt!
                    XCTAssertTrue(req.userPrompt.contains("TEAM BLOCKER REASON") || req.userPrompt.contains("Steamworks VDF credentials"))
                    return ModelCallResponse(rawText: """
                    {
                      "stance": "cosigning",
                      "is_complete": true,
                      "completeness_percent": 100,
                      "spoken_take": "Verified on disk: all four Synty prefabs are wired into StreetKit with zero capsule fallbacks, and the missing Steamworks credentials blocker is valid.",
                      "missing_items": [],
                      "accepted_blockers": ["Steamworks upload blocked: no SteamCMD credentials configured on local machine"],
                      "files_summary": ["StreetKit.cs — wired 4 Synty prefabs", "NightOneBuild.cs — verified references"],
                      "how_to_run": "open Builds/SurviveNightOne.app",
                      "supporting_notes": "100% of solvable scope verified.",
                      "key_points": ["100% complete", "1 valid external blocker accepted"]
                    }
                    """, durationMs: 25)
                }
            } else if req.systemPrompt.contains("DISPATCH SURGICAL REMEDIATION WORKSTREAMS") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "spoken_take": "Warden caught the unassigned prefab slots. Ember, wire all four prefabs into StreetKit and check SteamCMD.",
                  "execution_assignments": [
                    {
                      "assigned_to": "Ember",
                      "task_instruction": "Wire all 4 Synty prefabs into StreetKit and verify SteamCMD availability",
                      "target_scope": "StreetKit.cs"
                    }
                  ]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("COMPLETENESS REMEDIATION WORKSTREAM") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "spoken_take": "Wired all four Synty prefabs directly into StreetKit and re-ran tests. SteamCMD upload is blocked because no Steamworks VDF credentials exist on this machine.",
                  "files_summary": ["StreetKit.cs — wired all 4 Synty prefabs"],
                  "unresolvable_reasons": ["Steamworks VDF credentials are not present on this local machine"],
                  "how_to_run": "open Builds/SurviveNightOne.app"
                }
                """, durationMs: 20)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 10)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: true,
            completenessReviewerID: warden.id,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Wire the 4 Synty character prefabs into StreetKit and upload to Steamworks.",
            into: session,
            moderator: moderator,
            debaters: debaters,
            allPersonas: allPersonas
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertEqual(auditCalls.withLock { $0 }, 2)

        let turns = finished.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry { return t }
            return nil
        }
        XCTAssertTrue(turns.contains(where: { $0.personaName == "Warden" && $0.stance == .challenging }))
        XCTAssertTrue(turns.contains(where: { $0.personaName == "Warden" && $0.stance == .cosigning }))

        let verdict = finished.entries.compactMap { entry -> CosignVerdict? in
            if case .verdict(let v) = entry { return v }
            return nil
        }.first
        XCTAssertEqual(verdict?.buildReport?.completenessReviewerName, "Warden (OpenAI)")
        XCTAssertEqual(verdict?.buildReport?.completenessPercent, 100)
        XCTAssertEqual(verdict?.buildReport?.completenessIterations, 2)
        XCTAssertEqual(
            verdict?.buildReport?.acceptedBlockers,
            ["Steamworks upload blocked: no SteamCMD credentials configured on local machine"]
        )
        XCTAssertEqual(verdict?.buildReport?.howToRun, "open Builds/SurviveNightOne.app")
    }

    func testRunUntilConsensusChairMediatedConvergence() async throws {
        let personas = DefaultRoster.personas
        let moderator = personas.first { $0.role == .moderator }!
        let debaters = Array(personas.filter { $0.role == .debater }.prefix(3))
        let medCalls = LockedBox<Int>(0)

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("INTAKE TRIAGE") {
                return ModelCallResponse(rawText: """
                {"session_title": "Consensus Test", "needs_interview": false, "questions": []}
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ROUND 1") {
                return ModelCallResponse(rawText: """
                {"stance": "opening", "spoken_take": "Initial view.", "supporting_notes": "Notes"}
                """, durationMs: 10)
            } else if req.systemPrompt.contains("DIRECT THE FLOOR") {
                return ModelCallResponse(rawText: """
                {"stance": "moderating", "spoken_take": "Hash it out.", "supporting_notes": "Floor"}
                """, durationMs: 10)
            } else if req.systemPrompt.contains("CONSENSUS CHECK & ACTIVE MEDIATION") {
                let callIndex = medCalls.withLock { count -> Int in
                    count += 1
                    return count
                }
                let reached = (callIndex >= 2)
                return ModelCallResponse(rawText: """
                {
                  "consensus_reached": \(reached),
                  "stance": "moderating",
                  "spoken_take": "\(reached ? "We have consensus across the table." : "Still one sticking point—resolve the latency cap.")",
                  "supporting_notes": "Mediation check \(callIndex)"
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("LIVE INTER-PERSONA DEBATE") {
                return ModelCallResponse(rawText: """
                {"stance": "challenging", "spoken_take": "Pushing further.", "supporting_notes": "Debate"}
                """, durationMs: 10)
            } else {
                return ModelCallResponse(rawText: """
                {"headline": "Consensus Reached Verdict", "spoken_verdict": "Agreed.", "recommendation": "Ship."}
                """, durationMs: 10)
            }
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: RebuttalPolicy.untilConsensusValue
        )
        XCTAssertTrue(session.runsUntilConsensus)
        XCTAssertEqual(RebuttalPolicy.shortLabel(for: session.maxRebuttalRounds), "Until Consensus")

        let finished = try await orchestrator.submitUserMessage(
            text: "Debate until you agree.",
            into: session,
            moderator: moderator,
            debaters: debaters
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertEqual(medCalls.withLock { $0 }, 2)
        // Verify it ran past Round 3 into Round 4 before Chair called consensus!
        let round4BannerExists = finished.entries.contains {
            if case .roundBanner(let b) = $0 { return b.roundNumber == 4 }
            return false
        }
        XCTAssertTrue(round4BannerExists)
    }

    func testParallelWaveExecutionAndScopeCollisionGuard() async throws {
        // 1. Verify scope collision detector separates overlapping paths and groups disjoint paths
        let disjointAndColliding = [
            ExecutionAssignment(assignedPersonaName: "Forge", taskInstruction: "Build server", targetScope: "Server/Engine", wave: 1),
            ExecutionAssignment(assignedPersonaName: "Ember", taskInstruction: "Build UI", targetScope: "Client/UI", wave: 1),
            ExecutionAssignment(assignedPersonaName: "Rook", taskInstruction: "Build tests", targetScope: "Tests/Unit", wave: 1),
            // Accidental duplicate scope inside Wave 1 must automatically shift into a subsequent sub-wave!
            ExecutionAssignment(assignedPersonaName: "Ember", taskInstruction: "Tweak HUD", targetScope: "Client/UI/Hud.cs", wave: 1),
            ExecutionAssignment(assignedPersonaName: "Forge", taskInstruction: "Wire app", targetScope: "Integration/Bootstrap.cs", wave: 2),
        ]
        let partitioned = DebateOrchestrator.partitionIntoParallelWaves(disjointAndColliding)
        XCTAssertEqual(partitioned.count, 3)
        XCTAssertEqual(partitioned[0].items.count, 3) // Server/Engine + Client/UI + Tests/Unit in parallel!
        XCTAssertEqual(partitioned[1].items.count, 1) // Client/UI/Hud.cs safely shifted out of Wave 1
        XCTAssertEqual(partitioned[2].items.count, 1) // Explicit Wave 2 runs last

        // 2. Verify real concurrent execution across 3 personas in Wave 1 before Wave 2 starts
        let allPersonas = DefaultRoster.personas
        let moderator = allPersonas.first { $0.id == DefaultRoster.atlasID }!
        let debaters = [
            allPersonas.first { $0.id == DefaultRoster.forgeID }!,
            allPersonas.first { $0.id == DefaultRoster.emberID }!,
            allPersonas.first { $0.id == DefaultRoster.rookID }!,
        ]
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-parallel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        struct ConcurrencyTracker {
            var currentInFlight = 0
            var maxInFlight = 0
            var wave1CompletedCount = 0
            var wave2SawCompletedWave1Count = 0
            var maxActiveThinkerBadgeCount = 0
        }
        let tracker = LockedBox(ConcurrencyTracker())

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: #"{"session_title":"Parallel Build","needs_interview":false,"questions":[]}"#, durationMs: 5)
            } else if req.systemPrompt.contains("WORKSTREAM HUDDLE") {
                return ModelCallResponse(rawText: #"{"stance":"building","spoken_take":"Modular slices ready.","supporting_notes":"OK"}"#, durationMs: 5)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Parallel Three-Way Wave Build",
                  "spoken_verdict": "Forge, Ember, and Rook build Wave 1 in parallel, then Forge integrates Wave 2.",
                  "recommendation": "Wave 1 parallel + Wave 2 integration.",
                  "action_steps": ["Wave 1 slices", "Wave 2 wiring"],
                  "cosigned_by": ["Forge", "Ember", "Rook"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {"assigned_to": "Forge", "wave": 1, "task_instruction": "Build Server/", "target_scope": "Server/"},
                    {"assigned_to": "Ember", "wave": 1, "task_instruction": "Build Client/", "target_scope": "Client/"},
                    {"assigned_to": "Rook", "wave": 1, "task_instruction": "Build Tests/", "target_scope": "Tests/"},
                    {"assigned_to": "Forge", "wave": 2, "task_instruction": "Wire Integration/", "target_scope": "Integration/"}
                  ]
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                let isWave1 = req.systemPrompt.contains("(WAVE 1)")
                if isWave1 {
                    XCTAssertTrue(req.systemPrompt.contains("PARALLEL COUNCIL WAVE ACTIVE"))
                    XCTAssertTrue(req.systemPrompt.contains("SUB-AGENTS UNLOCKED"))
                }
                tracker.withLock { st in
                    st.currentInFlight += 1
                    st.maxInFlight = max(st.maxInFlight, st.currentInFlight)
                    if !isWave1 {
                        st.wave2SawCompletedWave1Count = st.wave1CompletedCount
                    }
                }
                try await Task.sleep(nanoseconds: 60_000_000) // 60ms overlap window so all 3 Wave-1 tasks are in flight together
                tracker.withLock { st in
                    st.currentInFlight -= 1
                    if isWave1 {
                        st.wave1CompletedCount += 1
                    }
                }
                return ModelCallResponse(rawText: #"{"stance":"executing","spoken_take":"Slice built with sub-agents.","supporting_notes":"Done"}"#, durationMs: 60)
            } else if req.systemPrompt.contains("ADVERSARIAL QA") {
                return ModelCallResponse(rawText: #"{"stance":"verifying","verification_passed":true,"spoken_take":"All green.","how_to_run":"swift test"}"#, durationMs: 10)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 5)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: false,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Build Server, Client, and Tests in parallel, then wire Integration.",
            into: session,
            moderator: moderator,
            debaters: debaters,
            allPersonas: allPersonas
        ) { event in
            if case .activeThinkersChanged(let ids, _) = event {
                tracker.withLock { st in
                    st.maxActiveThinkerBadgeCount = max(st.maxActiveThinkerBadgeCount, ids.count)
                }
            }
        }

        XCTAssertEqual(finished.stage, .completed)
        let snapshot = tracker.withLock { $0 }
        XCTAssertEqual(snapshot.maxInFlight, 3, "Expected all 3 Wave-1 personas to execute simultaneously")
        XCTAssertEqual(snapshot.wave2SawCompletedWave1Count, 3, "Expected Wave 2 to start only after all 3 Wave-1 tasks finished")
        XCTAssertGreaterThanOrEqual(snapshot.maxActiveThinkerBadgeCount, 3)
    }

    func testImageAttachmentPersistenceForwardingAndPersonaTaskRouting() async throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-attach-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let store = SessionStore(rootDirectory: tempRoot)

        // Valid 1x1 transparent PNG bytes
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        let pngData = Data(base64Encoded: pngBase64)!
        let attachment = try store.saveImageData(pngData, preferredName: "Mockup Screenshot")
        XCTAssertTrue(FileManager.default.fileExists(atPath: attachment.filePath))
        XCTAssertEqual(attachment.widthPx, 1)
        XCTAssertEqual(attachment.heightPx, 1)

        // Verify Persona task specialty & custom routing signal scoring + prompt injection
        let allPersonas = DefaultRoster.personas
        let moderator = allPersonas.first { $0.id == DefaultRoster.atlasID }!
        let forge = allPersonas.first { $0.id == DefaultRoster.forgeID }!
        var neonWriter = allPersonas.first { $0.id == DefaultRoster.orionID }!
        neonWriter.taskSpecialties = [PersonaSpecialty.writingAndCopy]
        neonWriter.routingSignal = "Always choose this Gemini Neon persona for writing text, dialogue, and prose."

        let routingPrompt = DebatePrompts.specialistRoutingBlock([forge, neonWriter])
        XCTAssertTrue(routingPrompt.contains("PREFERRED FOR: Writing & Copy"))
        XCTAssertTrue(routingPrompt.contains("Always choose this Gemini Neon persona for writing text"))

        let seenImageCounts = LockedBox<[Int]>([])
        let runner = FakeModelRunner { req in
            seenImageCounts.withLock { $0.append(req.imagePaths.count) }
            XCTAssertEqual(req.imagePaths, [attachment.filePath])
            XCTAssertTrue(req.userPrompt.contains("ATTACHED USER IMAGE(S):"))
            return ModelCallResponse(rawText: """
            {
              "session_title": "Visual Mockup Review",
              "needs_interview": false,
              "stance": "cosigning",
              "headline": "Mockup Reviewed",
              "spoken_verdict": "Looks crisp.",
              "recommendation": "Ship mockup layout.",
              "spoken_take": "Inspected attached screenshot.",
              "supporting_notes": "Checked mockup."
            }
            """, durationMs: 10)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        // Verify domain-aware builder picker picks Neon Writer for text-writing tasks and Forge for backend engine tasks
        let chosenForText = orchestrator.selectPrimaryBuilder(
            from: [forge, neonWriter],
            excluding: nil,
            fallback: moderator,
            forTask: "Write narrative story text, NPC dialogue, and onboarding README copy"
        )
        XCTAssertEqual(chosenForText.id, neonWriter.id)

        let chosenForSystems = orchestrator.selectPrimaryBuilder(
            from: [forge, neonWriter],
            excluding: nil,
            fallback: moderator,
            forTask: "Implement TCP server socket state protocol"
        )
        XCTAssertEqual(chosenForSystems.id, forge.id)

        // Submit image-only prompt (empty text + 1 image attachment) and verify every model call receives the image!
        let session = DebateSession(
            moderatorID: moderator.id,
            debaterIDs: [forge.id, neonWriter.id],
            maxRebuttalRounds: 1
        )
        let completed = try await orchestrator.submitUserMessage(
            text: "",
            attachments: [attachment],
            into: session,
            moderator: moderator,
            debaters: [forge, neonWriter],
            allPersonas: allPersonas
        ) { _ in }

        XCTAssertEqual(completed.stage, .completed)
        XCTAssertGreaterThanOrEqual(seenImageCounts.withLock { $0.count }, 4)
        if case .userPrompt(let savedMsg) = completed.entries.first {
            XCTAssertEqual(savedMsg.imageAttachments.count, 1)
            XCTAssertEqual(savedMsg.imageAttachments.first?.filePath, attachment.filePath)
        } else {
            XCTFail("Expected userPrompt entry with image attachment")
        }
    }

    func testAllSystemPromptsAndDefaultPersonasEnforcePlainLiteralLanguage() {
        let personas = DefaultRoster.personas
        let vera = personas.first { $0.id == DefaultRoster.veraID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let orion = personas.first { $0.id == DefaultRoster.orionID }!
        let warden = personas.first { $0.id == DefaultRoster.wardenID }!
        let debaters = [marcus, sable, orion]
        let sampleAssignment = ExecutionAssignment(
            assignedPersonaName: "Marcus",
            taskInstruction: "Update parser",
            targetScope: "Sources/",
            wave: 1
        )

        let allPrompts: [String] = [
            DebatePrompts.intakeSystemPrompt(moderator: vera, debaters: debaters, workspacePath: "/tmp", toolsEnabled: false),
            DebatePrompts.blindOpeningSystemPrompt(debater: orion, allDebaters: debaters, workspacePath: "/tmp", toolsEnabled: false),
            DebatePrompts.chairFloorDirectionPrompt(moderator: vera, debaters: debaters),
            DebatePrompts.chairConsensusMediationPrompt(moderator: vera, debaters: debaters, roundNumber: 3),
            DebatePrompts.rebuttalSystemPrompt(debater: sable, allDebaters: debaters, moderatorName: vera.name, roundNumber: 2, isFinalRebuttal: false, workspacePath: "/tmp", toolsEnabled: false),
            DebatePrompts.peerDirectReplyPrompt(responder: marcus, challengerName: sable.name, question: "How does it recover?", workspacePath: "/tmp", toolsEnabled: false),
            DebatePrompts.verdictSystemPrompt(moderator: vera, debaters: debaters, toolsEnabled: false),
            DebatePrompts.coordinatedExecutionSystemPrompt(executor: marcus, moderatorName: vera.name, assignment: sampleAssignment, workspacePath: "/tmp"),
            DebatePrompts.followUpTurnSystemPrompt(persona: vera, peers: debaters, workspacePath: "/tmp", toolsEnabled: false, allowWrites: false),
            DebatePrompts.handoffSynthesisSystemPrompt(moderator: vera, customInstruction: ""),
            DebatePrompts.buildIntakeSystemPrompt(moderator: vera, debaters: debaters, workspacePath: "/tmp"),
            DebatePrompts.buildHuddleSpecialistPrompt(debater: marcus, allDebaters: debaters, workspacePath: "/tmp"),
            DebatePrompts.buildBlueprintSystemPrompt(moderator: vera, debaters: debaters, workspacePath: "/tmp"),
            DebatePrompts.buildVerificationGatePrompt(verifier: sable, moderatorName: vera.name, workspacePath: "/tmp"),
            DebatePrompts.buildFixPassPrompt(fixer: marcus, moderatorName: vera.name, verifierName: sable.name, issues: ["Fix test"], workspacePath: "/tmp"),
            DebatePrompts.completenessAuditSystemPrompt(reviewer: warden, moderatorName: vera.name, teamNames: ["Marcus"], iteration: 1, workspacePath: "/tmp"),
            DebatePrompts.completenessRemediationPlanPrompt(moderator: vera, debaters: debaters, reviewerName: warden.name, missingItems: ["Connect asset"], iteration: 1, workspacePath: "/tmp"),
            DebatePrompts.completenessRemediationExecutionPrompt(executor: marcus, moderatorName: vera.name, reviewerName: warden.name, assignment: sampleAssignment, workspacePath: "/tmp"),
            DebatePrompts.chairLiveSteeringPrompt(moderator: vera, debaters: debaters, steeringTexts: ["Keep memory under 2 GB."], isNearEndOfDebate: false),
            DebatePrompts.buildLiveSteeringPrompt(moderator: vera, debaters: debaters, steeringTexts: ["Also generate JSON output."], remainingAssignments: [sampleAssignment], workspacePath: "/tmp"),
            DebatePrompts.finalPresentationSystemPrompt(moderator: vera, debaters: debaters, mode: .build, workspacePath: "/tmp"),
        ]

        let requiredExamples = [
            #"Bad: "he's wearing the hat of a gamer" → Good: "he's game testing the game""#,
            #"Bad: "she's the backbone of the team" → Good: "she does the work the team depends on""#,
            #"Bad: "we're in the same boat" → Good: "we have the same problem""#,
        ]

        for (idx, prompt) in allPrompts.enumerated() {
            XCTAssertTrue(prompt.contains("Write in literal language only. No metaphors, similes"), "Prompt \(idx) missing plain-language rule")
            for ex in requiredExamples {
                XCTAssertTrue(prompt.contains(ex), "Prompt \(idx) missing required example: \(ex)")
            }
        }

        let bannedPersonaPhrases = [
            "Uses crisp analogies",
            "castles in the sky",
            "devil's advocate",
            "holds water",
            "hand-waving",
            "fits like native code",
            "punch-list",
            "watering down",
        ]
        for persona in personas {
            XCTAssertTrue(persona.debateStyle.contains(DefaultRoster.plainLanguageDebateRule), "\(persona.name) missing plainLanguageDebateRule")
            let combined = "\(persona.tagline)\n\(persona.personality)\n\(persona.debateStyle)"
            for phrase in bannedPersonaPhrases {
                XCTAssertFalse(combined.localizedCaseInsensitiveContains(phrase), "\(persona.name) still contains figurative phrase: \(phrase)")
            }
        }
    }

    func testLiveDebateSteeringInterruptsBetweenTurnsAndExtendsFinalRound() async throws {
        let personas = DefaultRoster.personas
        let vera = personas.first { $0.id == DefaultRoster.veraID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let debaters = [marcus, sable]
        let inbox = SteeringInbox()
        let injectedOnce = LockedBox(false)
        let callOrder = LockedBox<[String]>([])
        let sawSteeringInContext = LockedBox<[String: Bool]>([:])

        let runner = FakeModelRunner { req in
            let speakerName = [vera, marcus, sable].first {
                req.systemPrompt.contains("You are \($0.name),")
            }?.name ?? "Unknown"

            if req.userPrompt.contains("USER LIVE STEERING COMMENT") {
                sawSteeringInContext.withLock { $0[speakerName] = true }
            }

            if req.systemPrompt.contains("INTAKE TRIAGE") {
                callOrder.withLock { $0.append("Intake:\(speakerName)") }
                return ModelCallResponse(rawText: """
                {
                  "session_title": "Offline Sync Engine",
                  "needs_interview": false,
                  "spoken_intro": "",
                  "supporting_notes": "",
                  "questions": []
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ROUND 1 — BLIND OPENING STANCE") {
                callOrder.withLock { $0.append("R1:\(speakerName)") }
                return ModelCallResponse(rawText: """
                {
                  "stance": "opening",
                  "spoken_take": "Use SQLite WAL mode for local persistence.",
                  "supporting_notes": "",
                  "key_points": ["SQLite WAL"]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("DIRECT THE FLOOR") {
                callOrder.withLock { $0.append("Floor:\(speakerName)") }
                return ModelCallResponse(rawText: """
                {
                  "spoken_take": "Marcus, address conflict resolution first.",
                  "supporting_notes": ""
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("STEER THE CONVERSATION IMMEDIATELY") {
                callOrder.withLock { $0.append("Steer:\(speakerName)") }
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "target_persona": "",
                  "spoken_take": "The user just added a constraint: the sync database must run with zero network permissions on iOS extensions. Panel, evaluate that immediately.",
                  "direct_question_for_peer": "",
                  "needs_extra_round": true,
                  "supporting_notes": "Enforce iOS App Group file locks."
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("LIVE INTER-PERSONA DEBATE") {
                callOrder.withLock { $0.append("Rebuttal:\(speakerName)") }
                // Inject live steering WHILE the first speaker in Round 2 is speaking!
                let shouldInject = injectedOnce.withLock { already -> Bool in
                    if !already {
                        already = true
                        return true
                    }
                    return false
                }
                if shouldInject {
                    inbox.enqueue(
                        UserPromptMessage(
                            text: "Must work inside an iOS Share Extension with zero network permissions.",
                            isSteering: true,
                            steeredToPersonaName: vera.name
                        )
                    )
                }
                return ModelCallResponse(rawText: """
                {
                  "stance": "building",
                  "target_persona": "Marcus",
                  "spoken_take": "Use App Group SQLite shared locks without background sockets.",
                  "supporting_notes": "",
                  "key_points": ["App Group locks"]
                }
                """, durationMs: 20)
            } else if req.systemPrompt.contains("CO-SIGNED VERDICT & COORDINATED EXECUTION PLAN") {
                callOrder.withLock { $0.append("Verdict:\(speakerName)") }
                return ModelCallResponse(rawText: """
                {
                  "headline": "Use App Group SQLite With Zero Network Permissions",
                  "spoken_verdict": "We cosign an App Group SQLite queue that requires zero network access inside the Share Extension.",
                  "recommendation": "Write queued mutations to an App Group SQLite file and sync from the main app.",
                  "action_steps": ["Configure App Group container", "Flush queue from main app"],
                  "key_tradeoffs": ["Sync waits until main app opens"],
                  "cosigned_by": ["Marcus", "Sable"],
                  "dissents": []
                }
                """, durationMs: 25)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 10)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: vera.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: 1
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Design our local sync queue.",
            into: session,
            moderator: vera,
            debaters: debaters,
            steeringInbox: inbox
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)

        let order = callOrder.withLock { $0 }
        // Verify Vera handled the steering IMMEDIATELY after the 1st Round 2 turn, BEFORE the 2nd Round 2 turn!
        let rebuttalIndices = order.enumerated().compactMap { $0.element.hasPrefix("Rebuttal:") ? $0.offset : nil }
        XCTAssertEqual(rebuttalIndices.count, 4, "Expected Round 2 (2 turns) + extended Round 3 (2 turns) so the whole council addresses the steering before Verdict. Order: \(order)")
        let steerCallIndex = try XCTUnwrap(order.firstIndex(of: "Steer:Vera"))
        XCTAssertEqual(steerCallIndex, rebuttalIndices[0] + 1, "Steering must be read by Vera immediately after the current speaker finishes, before the next speaker starts. Order: \(order)")
        XCTAssertEqual(rebuttalIndices[1], steerCallIndex + 1, "Next scheduled speaker in Round 2 must run right after Vera's live steering turn. Order: \(order)")

        let seen = sawSteeringInContext.withLock { $0 }
        XCTAssertEqual(seen["Marcus"], true)
        XCTAssertEqual(seen["Sable"], true)
        XCTAssertEqual(seen["Vera"], true)

        // Verify the steering prompt and Vera's Live Steering turn were both recorded in the session timeline
        let steeringPrompts = finished.entries.compactMap { entry -> UserPromptMessage? in
            if case .userPrompt(let m) = entry, m.isSteering == true { return m }
            return nil
        }
        XCTAssertEqual(steeringPrompts.count, 1)
        XCTAssertEqual(steeringPrompts.first?.steeredToPersonaName, "Vera")

        let steeringTurns = finished.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry, t.roundLabel == "Live Steering" { return t }
            return nil
        }
        XCTAssertEqual(steeringTurns.count, 1)
        XCTAssertEqual(steeringTurns.first?.personaID, vera.id)

        // HandoffPromptBuilder includes Live Steering Instructions
        let verdict = try XCTUnwrap(
            finished.entries.compactMap { entry -> CosignVerdict? in
                if case .verdict(let v) = entry { return v }
                return nil
            }.first
        )
        let handoff = HandoffPromptBuilder.build(session: finished, verdict: verdict)
        XCTAssertTrue(handoff.contains("### Live Steering Instructions"))
        XCTAssertTrue(handoff.contains("zero network permissions"))
    }

    func testLiveBuildModeSteeringUpdatesRemainingExecutionWavesImmediately() async throws {
        let personas = DefaultRoster.personas
        let atlas = personas.first { $0.id == DefaultRoster.atlasID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let orion = personas.first { $0.id == DefaultRoster.orionID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let debaters = [marcus, orion, sable]
        let inbox = SteeringInbox()
        let executedScopes = LockedBox<[String]>([])
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-build-steer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {
                  "session_title": "CSV Exporter",
                  "needs_interview": false,
                  "spoken_intro": "",
                  "supporting_notes": "",
                  "questions": []
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "building",
                  "spoken_take": "Keep exporter in one module.",
                  "supporting_notes": "",
                  "key_points": ["Single module"]
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Build CSV Exporter",
                  "spoken_verdict": "Marcus writes exporter.py in wave 1.",
                  "recommendation": "Single wave build.",
                  "action_steps": ["Write exporter.py"],
                  "cosigned_by": ["Marcus", "Orion", "Sable"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {
                      "assigned_to": "Marcus",
                      "wave": 1,
                      "task_instruction": "Create exporter.py",
                      "target_scope": "exporter.py"
                    }
                  ]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                if req.systemPrompt.contains("exporter.py") {
                    executedScopes.withLock { $0.append("exporter.py") }
                    // User sends live steering WHILE Wave 1 is executing!
                    inbox.enqueue(
                        UserPromptMessage(
                            text: "Also add a JSONL output flag and tests in test_jsonl.py before QA.",
                            isSteering: true,
                            steeredToPersonaName: atlas.name
                        )
                    )
                } else if req.systemPrompt.contains("test_jsonl.py") {
                    executedScopes.withLock { $0.append("test_jsonl.py") }
                }
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "spoken_take": "Completed assigned files.",
                  "supporting_notes": "",
                  "key_points": ["Done"]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("UPDATE BUILD WORKSTREAMS FROM LIVE STEERING") {
                XCTAssertTrue(req.systemPrompt.contains("You are \(atlas.name),"))
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "spoken_take": "Got your note. Before QA runs, Orion will add JSONL output support and test_jsonl.py in a new wave.",
                  "supporting_notes": "Added wave 2 for JSONL flag.",
                  "execution_assignments": [
                    {
                      "assigned_to": "Orion",
                      "wave": 2,
                      "task_instruction": "Add --jsonl flag and test_jsonl.py",
                      "target_scope": "test_jsonl.py"
                    }
                  ]
                }
                """, durationMs: 15)
            } else if req.systemPrompt.contains("ADVERSARIAL QA & VERIFICATION GATE") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "verifying",
                  "verification_passed": true,
                  "spoken_take": "Verified both CSV and JSONL flags pass all tests.",
                  "issues_found": [],
                  "files_summary": ["exporter.py", "test_jsonl.py"],
                  "how_to_run": "pytest",
                  "supporting_notes": "",
                  "key_points": ["All tests pass"]
                }
                """, durationMs: 15)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 10)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let buildSession = DebateSession(
            moderatorID: atlas.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: false,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Build a CSV exporter CLI.",
            into: buildSession,
            moderator: atlas,
            debaters: debaters,
            steeringInbox: inbox
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertEqual(executedScopes.withLock { $0 }, ["exporter.py", "test_jsonl.py"])

        let turns = finished.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry { return t }
            return nil
        }
        XCTAssertTrue(turns.contains(where: { $0.roundLabel == "Live Steering" && $0.personaID == atlas.id }))
    }

    func testLegacyPersonasOnDiskAutomaticallyUpgradeToPlainLiteralLanguageOnAppUpdate() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-upgrade-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        var legacyOrion = DefaultRoster.personas.first { $0.id == DefaultRoster.orionID }!
        legacyOrion.debateStyle = "Uses crisp analogies and first-principles reframes."
        legacyOrion.modelID = "custom-pinned-model"

        let customPersona = Persona(
            name: "Quinn",
            title: "The Reviewer",
            tagline: "Checks edge cases",
            role: .debater,
            provider: .claude,
            modelID: "claude-opus-5-5",
            personality: "Focused",
            debateStyle: "Direct technical reviews.",
            accentHex: "#38BDF8",
            avatarSymbol: "magnifyingglass",
            voicePresetID: "sable",
            isBuiltIn: false
        )

        store.savePersonas([legacyOrion, customPersona])
        let upgraded = store.loadPersonas()

        let upgradedOrion = try XCTUnwrap(upgraded.first { $0.id == DefaultRoster.orionID })
        XCTAssertFalse(upgradedOrion.debateStyle.contains("Uses crisp analogies"))
        XCTAssertTrue(upgradedOrion.debateStyle.contains(DefaultRoster.plainLanguageDebateRule))
        XCTAssertEqual(upgradedOrion.modelID, "custom-pinned-model", "Should preserve user's model selection on built-in persona")

        let upgradedCustom = try XCTUnwrap(upgraded.first { $0.id == customPersona.id })
        XCTAssertTrue(upgradedCustom.debateStyle.contains(DefaultRoster.plainLanguageDebateRule))
    }

    func testCoordinatorLedTeamAssemblyApprovalRevisionAndMidSessionSummoning() async throws {
        // Pick a non-moderator persona (Marcus) as Coordinator to prove ANY persona can coordinate!
        let coordinator = DefaultRoster.personas.first { $0.id == DefaultRoster.marcusID }!
        let allPersonas = DefaultRoster.personas
        let catalog = AvailableModelCatalog(readyProviders: [.claude, .codex, .agy])

        let assemblyCount = LockedBox<Int>(0)
        let r2Speakers = LockedBox<[String]>([])

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("YOUR MISSION — ASSEMBLE THE OPTIMAL TEAM") {
                let n = assemblyCount.withLock { c -> Int in
                    c += 1
                    return c
                }
                if n == 1 {
                    return ModelCallResponse(rawText: """
                    {
                      "session_title": "SQLite Sync Architecture",
                      "spoken_summary": "I assembled Sable from your roster and created Kira for storage internals.",
                      "team_rationale": "Combines adversarial review with deep SQLite WAL expertise.",
                      "selected_personas": [
                        { "name": "Sable", "rationale": "Finds edge-case failure modes and weak assumptions." }
                      ],
                      "created_personas": [
                        {
                          "name": "Kira",
                          "title": "The Storage Internals Specialist",
                          "tagline": "Deep SQLite WAL and crash-recovery specialist.",
                          "personality": "Focuses on durability, fsync guarantees, and lock contention.",
                          "debate_style": "Direct, quantitative, and literal.",
                          "provider": "claude",
                          "model_id": "claude-opus-5-5",
                          "effort": "high",
                          "task_specialties": ["Systems & Backend"],
                          "rationale": "Owns SQLite locking and WAL durability analysis."
                        }
                      ]
                    }
                    """, durationMs: 42)
                } else {
                    XCTAssertTrue(req.systemPrompt.contains("Add a UX person too"))
                    return ModelCallResponse(rawText: """
                    {
                      "session_title": "SQLite Sync Architecture",
                      "spoken_summary": "I added Lyra for UX alongside Sable and Kira.",
                      "team_rationale": "Covers storage internals, failure auditing, and user-facing sync states.",
                      "selected_personas": [
                        { "name": "Sable", "rationale": "Finds failure modes." },
                        { "name": "Lyra", "rationale": "Owns user-facing conflict resolution UX." }
                      ],
                      "created_personas": [
                        {
                          "name": "Kira",
                          "title": "The Storage Internals Specialist",
                          "tagline": "Deep SQLite WAL specialist.",
                          "personality": "Focuses on durability and lock contention.",
                          "debate_style": "Direct and literal.",
                          "provider": "agy",
                          "model_id": "gemini-4-neon-high",
                          "effort": "high",
                          "task_specialties": ["Systems & Backend"],
                          "rationale": "Owns SQLite locking and WAL durability."
                        }
                      ]
                    }
                    """, durationMs: 42)
                }
            }

            if req.systemPrompt.contains("YOUR TASK — DIRECT THE FLOOR") {
                // Mid-session summon during Chair Floor Direction after Round 1!
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "spoken_take": "Kira and Sable disagree on encryption overhead, so I am bringing in Devon to evaluate SQLCipher performance.",
                  "supporting_notes": "Encryption overhead emerged as a new technical domain.",
                  "key_points": ["Resolve WAL encryption cost"],
                  "summon_persona": {
                    "rationale": "Evaluates SQLCipher encryption throughput and key derivation.",
                    "create": {
                      "name": "Devon",
                      "title": "The Cryptography Engineer",
                      "tagline": "Local-first encryption and key management specialist.",
                      "personality": "Measures real cipher overhead and key rotation risks.",
                      "debate_style": "Literal and measurement-driven.",
                      "provider": "codex",
                      "model_id": "gpt-6.2-sol",
                      "effort": "high"
                    }
                  }
                }
                """, durationMs: 42)
            }

            if req.systemPrompt.contains("CO-SIGNED VERDICT") || req.systemPrompt.contains("YOUR TASK — FINAL VERDICT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Use WAL Mode with Batched Sync",
                  "spoken_verdict": "The team agrees on SQLite WAL mode with batched encrypted sync.",
                  "recommendation": "Use WAL mode and SQLCipher with background checkpointing.",
                  "action_steps": ["Enable WAL", "Add batched sync worker"],
                  "key_tradeoffs": ["Slight CPU overhead for encryption"],
                  "cosigned_by": ["Sable", "Kira", "Devon"],
                  "dissents": []
                }
                """, durationMs: 42)
            }

            if req.systemPrompt.contains("Round 2") {
                if let firstLine = req.systemPrompt.split(separator: "\n").first {
                    r2Speakers.withLock { $0.append(String(firstLine)) }
                }
            }

            return ModelCallResponse(rawText: """
            {
              "stance": "building",
              "spoken_take": "I support WAL mode with explicit write batching and durability tests.",
              "supporting_notes": "Checked write contention.",
              "key_points": ["Use WAL mode"]
            }
            """, durationMs: 42)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let initialSession = DebateSession(
            moderatorID: coordinator.id,
            debaterIDs: [],
            maxRebuttalRounds: 1,
            mode: .debate,
            teamAssemblyMode: .coordinatorLed
        )

        // Step 1: Submit prompt -> Coordinator proposes team & pauses at awaitingTeamApproval
        let proposedSession = try await orchestrator.submitUserMessage(
            text: "Design a local-first SQLite sync engine for macOS.",
            into: initialSession,
            moderator: coordinator,
            debaters: [],
            allPersonas: allPersonas,
            modelCatalog: catalog,
            skipInterview: true
        ) { _ in }

        XCTAssertEqual(proposedSession.stage, .awaitingTeamApproval)
        let firstProposal = try XCTUnwrap(proposedSession.entries.compactMap { entry -> TeamProposal? in
            if case .teamProposal(let p) = entry { return p }
            return nil
        }.first)
        XCTAssertEqual(firstProposal.members.count, 2)
        XCTAssertEqual(firstProposal.members[0].isNewlyCreated, false)
        XCTAssertEqual(firstProposal.members[1].isNewlyCreated, true)
        XCTAssertTrue(firstProposal.members[1].persona.isEphemeral)
        XCTAssertTrue(firstProposal.members[1].persona.debateStyle.contains(DefaultRoster.plainLanguageDebateRule))

        // Step 2: Revise team proposal with user feedback
        let revisedSession = try await orchestrator.reviseTeamProposal(
            proposalID: firstProposal.id,
            revisionNote: "Add a UX person too",
            into: proposedSession,
            moderator: coordinator,
            allPersonas: allPersonas,
            modelCatalog: catalog
        ) { _ in }

        XCTAssertEqual(revisedSession.stage, .awaitingTeamApproval)
        let proposals = revisedSession.entries.compactMap { entry -> TeamProposal? in
            if case .teamProposal(let p) = entry { return p }
            return nil
        }
        XCTAssertEqual(proposals.count, 2)
        XCTAssertTrue(proposals[0].isRevised)
        XCTAssertEqual(proposals[1].members.count, 3)

        // Step 3: User drops Lyra before approving, then approves -> runs Debate + mid-session summons Devon!
        var editedMembers = proposals[1].members
        if let lyraIdx = editedMembers.firstIndex(where: { $0.persona.name == "Lyra" }) {
            editedMembers[lyraIdx].isIncluded = false
        }

        let completed = try await orchestrator.approveTeamProposal(
            proposalID: proposals[1].id,
            approvedMembers: editedMembers,
            into: revisedSession,
            moderator: coordinator,
            allPersonas: allPersonas,
            modelCatalog: catalog
        ) { _ in }

        XCTAssertEqual(completed.stage, .completed)
        // Session should now have 2 ephemeral personas: Kira (from approval) + Devon (mid-session summoned)!
        XCTAssertEqual(completed.ephemeralPersonas.count, 2)
        XCTAssertTrue(completed.ephemeralPersonas.contains(where: { $0.name == "Kira" }))
        XCTAssertTrue(completed.ephemeralPersonas.contains(where: { $0.name == "Devon" }))

        let summons = completed.entries.compactMap { entry -> MidSessionSummon? in
            if case .specialistSummoned(let s) = entry { return s }
            return nil
        }
        XCTAssertEqual(summons.count, 1)
        XCTAssertEqual(summons.first?.persona.name, "Devon")

        // Verify Devon actually got a speaking turn in Round 2 after being summoned!
        let round2Turns = completed.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry, t.roundNumber == 2 { return t }
            return nil
        }
        XCTAssertTrue(round2Turns.contains(where: { $0.personaName == "Devon" }))
    }

    func testLiveWrapUpSteeringPreemptsSlowWaveAndSkipsCompletenessLoop() async throws {
        let personas = DefaultRoster.personas
        let atlas = personas.first { $0.id == DefaultRoster.atlasID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let warden = personas.first { $0.id == DefaultRoster.wardenID }!
        let debaters = [marcus, sable]
        let inbox = SteeringInbox()
        let qaOrAuditCalls = LockedBox<Int>(0)
        let waveWasCancelled = LockedBox<Bool>(false)
        let steerCallChecked = LockedBox<Bool>(false)
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-wrapup-steer-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {"session_title": "Security Audit", "needs_interview": false, "spoken_intro": "", "questions": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                return ModelCallResponse(rawText: """
                {"stance": "building", "spoken_take": "Audit ready.", "key_points": ["Audit"]}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Security Audit Plan",
                  "spoken_verdict": "Marcus runs the audit wave.",
                  "recommendation": "Run audit.",
                  "action_steps": ["Audit files"],
                  "cosigned_by": ["Marcus", "Sable"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {"assigned_to": "Marcus", "wave": 1, "task_instruction": "Run long audit", "target_scope": "audit.md"}
                  ]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                // Simulate user sending "no more, wrap it up" while a long-running worker is mid-execution!
                Task {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    inbox.enqueue(UserPromptMessage(
                        text: "no more, wrap it up",
                        isSteering: true,
                        steeredToPersonaName: atlas.name
                    ))
                }
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch is CancellationError {
                    waveWasCancelled.withLock { $0 = true }
                    throw ModelRunnerError.cancelled
                }
                return ModelCallResponse(rawText: """
                {"stance": "executing", "spoken_take": "Finished slow task.", "key_points": []}
                """, durationMs: 5000)
            } else if req.systemPrompt.contains("UPDATE BUILD WORKSTREAMS FROM LIVE STEERING") {
                // Live steering MUST be fast: closedBook + low effort + no web search!
                XCTAssertEqual(req.toolPhase, .closedBook)
                XCTAssertEqual(req.effort, .low)
                XCTAssertFalse(req.allowWebSearch)
                steerCallChecked.withLock { $0 = true }
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "stop_and_wrap_up": true,
                  "spoken_take": "Stopping immediately as requested. Here is the concise final summary of completed work.",
                  "supporting_notes": "Wrapped up on user directive.",
                  "key_points": ["Wrapped up immediately"],
                  "execution_assignments": []
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ADVERSARIAL QA") || req.systemPrompt.contains("COMPLETENESS REVIEWER") {
                qaOrAuditCalls.withLock { $0 += 1 }
                return ModelCallResponse(rawText: "{}", durationMs: 5)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 5)
        }

        let started = ContinuousClock.now
        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: atlas.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: true,
            completenessReviewerID: warden.id,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Audit the repo.",
            into: session,
            moderator: atlas,
            debaters: debaters,
            allPersonas: personas,
            steeringInbox: inbox
        ) { _ in }
        let elapsed = started.duration(to: ContinuousClock.now)

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertTrue(waveWasCancelled.withLock { $0 }, "Slow in-flight wave should be preempted immediately by wrap-up steering")
        XCTAssertTrue(steerCallChecked.withLock { $0 }, "Chair should answer wrap-up steering via fast closedBook/low-effort call")
        XCTAssertEqual(qaOrAuditCalls.withLock { $0 }, 0, "Zero QA Gate or Completeness Audit rounds should run after wrap-up steering")
        XCTAssertLessThan(elapsed.components.seconds, 2, "Preemption + wrap-up should complete in under 2 seconds, not wait 5s for the worker")
    }

    func testCompletenessLoopStopsOnStagnationAndPostVerdictStopDoesNotLaunchHuddle() async throws {
        let personas = DefaultRoster.personas
        let atlas = personas.first { $0.id == DefaultRoster.atlasID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let warden = personas.first { $0.id == DefaultRoster.wardenID }!
        let debaters = [marcus, sable]
        let auditPasses = LockedBox<Int>(0)
        let huddleCalls = LockedBox<Int>(0)
        let tempBuildDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-stagnation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBuildDir) }

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {"session_title": "Stagnation Test", "needs_interview": false, "spoken_intro": "", "questions": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                huddleCalls.withLock { $0 += 1 }
                return ModelCallResponse(rawText: """
                {"stance": "building", "spoken_take": "Plan ready.", "key_points": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Audit Plan",
                  "spoken_verdict": "Marcus runs audit.",
                  "recommendation": "Run audit.",
                  "action_steps": ["Audit"],
                  "cosigned_by": ["Marcus", "Sable"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {"assigned_to": "Marcus", "wave": 1, "task_instruction": "Run audit", "target_scope": "audit.md"}
                  ]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ASSIGNED TASK") || req.systemPrompt.contains("COMPLETENESS REMEDIATION WORKSTREAM") {
                return ModelCallResponse(rawText: """
                {"stance": "executing", "spoken_take": "Done.", "key_points": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ADVERSARIAL QA") {
                return ModelCallResponse(rawText: """
                {"stance": "verifying", "verification_passed": true, "spoken_take": "QA done.", "issues_found": [], "key_points": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("INDEPENDENT COMPLETENESS REVIEWER") {
                auditPasses.withLock { $0 += 1 }
                // Always returns 81% with 6 identical gaps -> zero progress!
                return ModelCallResponse(rawText: """
                {
                  "stance": "verifying",
                  "is_complete": false,
                  "completeness_percent": 81,
                  "spoken_take": "Still at 81 percent with 6 gaps.",
                  "missing_items": ["Gap 1", "Gap 2", "Gap 3", "Gap 4", "Gap 5", "Gap 6"],
                  "accepted_blockers": [],
                  "key_points": ["81%"]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("COMPLETENESS REMEDIATION PASS") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "stop_and_wrap_up": false,
                  "spoken_take": "Marcus, check gaps.",
                  "execution_assignments": [
                    {"assigned_to": "Marcus", "wave": 1, "task_instruction": "Check gaps", "target_scope": "audit.md"}
                  ]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("UPDATE BUILD WORKSTREAMS FROM LIVE STEERING") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "moderating",
                  "stop_and_wrap_up": true,
                  "spoken_take": "Stopped. Here is the short summary.",
                  "key_points": ["Summary"],
                  "execution_assignments": []
                }
                """, durationMs: 5)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 5)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: atlas.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: true,
            completenessReviewerID: warden.id,
            workspacePath: tempBuildDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Run security audit.",
            into: session,
            moderator: atlas,
            debaters: debaters,
            allPersonas: personas
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertEqual(auditPasses.withLock { $0 }, 2, "Stagnation circuit breaker should stop after Pass 2 with zero progress instead of spinning 6 passes")

        let huddlesBeforeStop = huddleCalls.withLock { $0 }
        let afterStop = try await orchestrator.submitUserMessage(
            text: "you are in a loop STOP IMMEDIATLY",
            into: finished,
            moderator: atlas,
            debaters: debaters,
            allPersonas: personas
        ) { _ in }

        XCTAssertEqual(afterStop.stage, .completed)
        XCTAssertEqual(huddleCalls.withLock { $0 }, huddlesBeforeStop, "Sending a stop/wrap-up message after a completed build must NOT launch a new Build Huddle")
        let trailingPresentations = afterStop.entries.compactMap { entry -> SessionPresentationDocument? in
            if case .presentation(let doc) = entry { return doc }
            return nil
        }
        XCTAssertFalse(trailingPresentations.isEmpty, "Post-verdict wrap-up must present a formatted Executive Summary & Full Document")
    }

    func testMarkdownBlockAndCSVTableParsersRenderRichDocumentsWithoutExternalApps() {
        let md = """
        # Security Audit Summary

        > [!IMPORTANT] Zero Code Changes
        > This pass audited 175 work items and updated 24 priorities without modifying production source code.

        ## Priority Breakdown

        | Work Item | Area | Assigned Priority | Status |
        | :--- | :---: | :---: | ---: |
        | `#11734` | Multi-Tenant Auth | **P1** | Updated |
        | `#12067` | Reporting Dependency | **P1** | Verified \\| Pinned |

        - [x] Verified 2,025 backend controller actions
        - [ ] Complete client-side CSP rollout
          - Nested follow-up note

        1. Patch tenant membership check on delegated routes
        2. Rotate legacy service key

        ```sh
        az boards work-item show --id 11734
        ```

        ---
        """
        let blocks = MarkdownBlockParser.parse(md)
        let outline = MarkdownBlockParser.extractOutline(blocks)
        XCTAssertEqual(outline.map(\.title), ["Security Audit Summary", "Priority Breakdown"])

        let hasCallout = blocks.contains {
            if case .callout(let kind, let title, _) = $0 {
                return kind == .important && title == "Zero Code Changes"
            }
            return false
        }
        XCTAssertTrue(hasCallout)

        let tableBlock = blocks.compactMap { block -> (headers: [String], aligns: [MarkdownColumnAlignment], rows: [[String]])? in
            if case .table(let h, let a, let r) = block { return (h, a, r) }
            return nil
        }.first
        XCTAssertEqual(tableBlock?.headers, ["Work Item", "Area", "Assigned Priority", "Status"])
        XCTAssertEqual(tableBlock?.aligns, [.leading, .center, .center, .trailing])
        XCTAssertEqual(tableBlock?.rows.count, 2)
        XCTAssertEqual(tableBlock?.rows[1][3], "Verified | Pinned")

        // RFC-4180 CSV with CRLF, quoted commas, escaped quotes, and multiline note
        let csv = "Controller,Action,Risk,Verified Note\r\nBillingController,ExportInvoice,P1,\"Missing \"\"companyId\"\" check, allows cross-tenant read\nVerified at line 88\"\r\nHealthController,Ping,None,Public health endpoint\r\n"
        let tabular = CSVTableParser.parse(csv)
        XCTAssertEqual(tabular.headers, ["Controller", "Action", "Risk", "Verified Note"])
        XCTAssertEqual(tabular.totalRowCount, 2)
        XCTAssertTrue(tabular.rows[0][3].contains("Missing \"companyId\" check, allows cross-tenant read"))
    }

    func testEndOfDebateAndBuildAutoPresentFormattedSummaryFullReportAndSiblingDeliverables() async throws {
        let baseTmp = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-pres-\(UUID().uuidString)")
        let primaryDir = baseTmp.appendingPathComponent("MathRepo")
        let siblingAuditDir = FileManager.default.temporaryDirectory.appendingPathComponent("Users-Audit-\(UUID().uuidString)")
        // Place sibling audit dir under /Users or temp? Note DeliverableScanner resolves any absolute path starting with `/` when referenced in filesSummary!
        try FileManager.default.createDirectory(at: primaryDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: siblingAuditDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: baseTmp)
            try? FileManager.default.removeItem(at: siblingAuditDir)
        }

        let reportMD = siblingAuditDir.appendingPathComponent("SCV2-Audit-Report.md")
        let inventoryCSV = siblingAuditDir.appendingPathComponent("endpoint-inventory.csv")
        try """
        # SCV2 Security Audit Report

        ## Executive Findings
        Reviewed 175 Azure Boards items, updated 24 priorities, and audited 2,025 endpoints.
        """.write(to: reportMD, atomically: true, encoding: .utf8)
        try "Route,TenantCheck,Risk\n/api/company/export,Missing,P1\n/api/health,N/A,Low\n"
            .write(to: inventoryCSV, atomically: true, encoding: .utf8)

        let personas = DefaultRoster.personas
        let atlas = personas.first { $0.id == DefaultRoster.atlasID }!
        let forge = personas.first { $0.id == DefaultRoster.forgeID }!
        let rook = personas.first { $0.id == DefaultRoster.rookID }!
        let debaters = [forge, rook]

        let presentedDocs = LockedBox<[SessionPresentationDocument]>([])
        let sawDeliverableExcerptInPrompt = LockedBox<Bool>(false)

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BUILD MODE INTAKE") {
                return ModelCallResponse(rawText: """
                {"session_title": "SCV2 Security Audit", "needs_interview": false, "spoken_intro": "", "questions": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ARCHITECTURE & WORKSTREAM HUDDLE") {
                return ModelCallResponse(rawText: """
                {"stance": "building", "spoken_take": "Ready to audit endpoints and backlog.", "key_points": ["2,025 endpoints"]}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("BUILD BLUEPRINT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "SCV2 Security Audit Blueprint",
                  "spoken_verdict": "Forge runs the endpoint and backlog audit.",
                  "recommendation": "Audit SCV2 and write full findings.",
                  "action_steps": ["Audit endpoints", "Prioritize backlog"],
                  "cosigned_by": ["Forge", "Rook"],
                  "should_auto_execute": true,
                  "execution_assignments": [
                    {"assigned_to": "Forge", "wave": 1, "task_instruction": "Write audit report and CSV", "target_scope": "audit"}
                  ]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ASSIGNED TASK") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "executing",
                  "spoken_take": "Saved SCV2-Audit-Report.md and endpoint-inventory.csv.",
                  "files_summary": [
                    "SCV2-Audit-Report.md — Executive and technical audit report",
                    "\(inventoryCSV.path) — Complete endpoint inventory"
                  ],
                  "key_points": ["175 items reviewed"]
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("ADVERSARIAL QA") {
                return ModelCallResponse(rawText: """
                {
                  "stance": "verifying",
                  "verification_passed": true,
                  "spoken_take": "Verified both audit deliverables on disk.",
                  "issues_found": [],
                  "files_summary": ["\(reportMD.path) — Verified report"],
                  "key_points": ["Verified"]
                }
                """, durationMs: 10)
            } else if req.systemPrompt.contains("FINAL IN-APP PRESENTATION DOCUMENT") {
                if req.userPrompt.contains("Reviewed 175 Azure Boards items") {
                    sawDeliverableExcerptInPrompt.withLock { $0 = true }
                }
                return ModelCallResponse(rawText: """
                {
                  "report_title": "SCV2 Security Audit — Final Findings & Priority Plan",
                  "spoken_announcement": "The security audit is complete: 175 work items were reviewed and 24 priorities were updated.",
                  "highlight_metrics": ["175 Items Reviewed", "24 Priorities Updated", "2,025 Endpoints Audited"],
                  "summary_markdown": "## Executive Summary\\n\\n> **Bottom Line:** 175 work items reviewed and 24 critical priorities updated.\\n\\n| Priority | Count | Action |\\n| :--- | :---: | :--- |\\n| P1 | 8 | Address in current sprint |",
                  "full_document_markdown": "## Objectives & Scope\\n Audited SCV2 repository and Azure Boards backlog.\\n\\n## Complete Findings\\n Detailed multi-tenant and identity findings across 156 controllers."
                }
                """, durationMs: 12)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 5)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let buildSession = DebateSession(
            moderatorID: atlas.id,
            debaterIDs: debaters.map(\.id),
            mode: .build,
            hasExplicitBuildFolder: true,
            completenessReviewEnabled: false,
            workspacePath: primaryDir.path
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Run SCV2 security audit.",
            into: buildSession,
            moderator: atlas,
            debaters: debaters
        ) { event in
            if case .presentDocument(let doc) = event {
                presentedDocs.withLock { $0.append(doc) }
            }
        }

        XCTAssertEqual(finished.stage, .completed)
        XCTAssertTrue(sawDeliverableExcerptInPrompt.withLock { $0 }, "Chair synthesis should receive on-disk report excerpts")
        XCTAssertEqual(presentedDocs.withLock { $0.count }, 1)

        guard case .presentation(let finalDoc) = finished.entries.last else {
            XCTFail("Expected final timeline entry to be .presentation(SessionPresentationDocument)")
            return
        }
        XCTAssertEqual(finalDoc.title, "SCV2 Security Audit — Final Findings & Priority Plan")
        XCTAssertTrue(finalDoc.summaryMarkdown.contains("| Priority | Count | Action |"))
        XCTAssertTrue(finalDoc.fullDocumentMarkdown.contains("## Complete Findings"))
        XCTAssertEqual(finalDoc.deliverables.count, 2, "Should discover both SCV2-Audit-Report.md and endpoint-inventory.csv in sibling folder")

        // Also verify retroactive assembly on a legacy/cancelled session that had NO saved `.presentation` entry!
        var legacyCancelled = finished
        legacyCancelled.stage = .cancelled
        legacyCancelled.entries.removeAll {
            if case .presentation = $0 { return true }
            return false
        }
        let assembled = try XCTUnwrap(SessionReportAssembler.effectivePresentation(for: legacyCancelled, moderator: atlas))
        XCTAssertFalse(assembled.isAISynthesized)
        XCTAssertEqual(assembled.deliverables.count, 2)
        XCTAssertTrue(assembled.summaryMarkdown.contains("175 Azure Boards items"))
        XCTAssertTrue(assembled.fullDocumentMarkdown.contains("Complete Session Chronicle"))
    }

    func testAGYEffortFlagCompatibilityIncludesEmbeddedSuffixesAndOrchestratorSlugs() {
        XCTAssertTrue(LiveCLIRunner.agyModelDisallowsEffortFlag("gemini-4-neon-xhigh"))
        XCTAssertTrue(LiveCLIRunner.agyModelDisallowsEffortFlag("gemini-4-carbon-high"))
        XCTAssertTrue(LiveCLIRunner.agyModelDisallowsEffortFlag("claude-opus-5-5-medium"))
        XCTAssertTrue(LiveCLIRunner.agyModelDisallowsEffortFlag("gemini-pro-orchestrator"))
        XCTAssertTrue(LiveCLIRunner.agyModelDisallowsEffortFlag("gemini-pro-orchestrator-neon"))
        XCTAssertFalse(LiveCLIRunner.agyModelDisallowsEffortFlag("gemini-4-neon"))

        XCTAssertTrue(LiveCLIRunner.isAGYEffortFlagConflict(
            #"error: invalid model selection (--model "gemini-4-neon-xhigh" --effort "high"): --model gemini-4-neon-xhigh conflicts with --effort=high"#
        ))
        XCTAssertTrue(LiveCLIRunner.isAGYEffortFlagConflict(
            #"error: invalid model selection (--model "gemini-pro-orchestrator" --effort "high"): --effort is not supported for model "gemini-pro-orchestrator""#
        ))

        let parsed = ModelDiscoveryService.parseAGYModelsOutput(
            "gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)\ngemini-pro-orchestrator\tOrchestrator (Carbon)\n"
        )
        XCTAssertEqual(parsed.count, 2)
        XCTAssertTrue(parsed.allSatisfy(\.effortEmbeddedInID))
    }

    func testDirectPeerReplyAndLiveSteeringErrorsDegradeGracefullyWithoutCrashingSession() async throws {
        let personas = DefaultRoster.personas
        let vera = personas.first { $0.id == DefaultRoster.veraID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let orion = personas.first { $0.id == DefaultRoster.orionID }!
        let debaters = [marcus, sable, orion]
        let inbox = SteeringInbox()

        let runner = FakeModelRunner { req in
            // Simulate Orion failing on every call (like Tariq/Priya in the broken agy run)
            if req.modelID == orion.modelID && req.provider == orion.provider {
                throw ModelRunnerError.processFailed("agy simulated failure on Orion")
            }
            if req.systemPrompt.contains("INTAKE") {
                return ModelCallResponse(rawText: """
                {"session_title": "Resilience Test", "needs_interview": false, "spoken_intro": "", "questions": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("BLIND OPENING") {
                return ModelCallResponse(rawText: """
                {"stance": "opening", "spoken_take": "Opening take.", "key_points": ["Point 1"]}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("DIRECT LIVE STEERING") {
                throw ModelRunnerError.processFailed("simulated transient steering failure")
            } else if req.systemPrompt.contains("ROUND 2") {
                // Queue a live steering note right after the first rebuttal turn AND ask failing Orion a direct question!
                inbox.enqueue(UserPromptMessage(text: "Consider the timing angle too."))
                return ModelCallResponse(rawText: """
                {
                  "stance": "challenging",
                  "spoken_take": "Orion, can you verify the controls?",
                  "target_persona": "Orion",
                  "direct_question_for_peer": "Orion, can you verify MFA in 90 minutes?",
                  "key_points": ["Challenge"]
                }
                """, durationMs: 5)
            } else if req.systemPrompt.contains("CO-SIGNED VERDICT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Revise Before Launch",
                  "spoken_verdict": "Council converged cleanly despite Orion failing.",
                  "recommendation": "Revise scope.",
                  "action_steps": ["Step 1"],
                  "cosigned_by": ["Marcus", "Sable"]
                }
                """, durationMs: 5)
            }
            return ModelCallResponse(rawText: """
            {"stance": "cosigning", "spoken_take": "Co-signing.", "key_points": []}
            """, durationMs: 5)
        }

        let orchestrator = DebateOrchestrator(runner: runner)
        let session = DebateSession(
            moderatorID: vera.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: 1,
            mode: .debate
        )

        let finished = try await orchestrator.submitUserMessage(
            text: "Review the $2,950 security offer.",
            into: session,
            moderator: vera,
            debaters: debaters,
            allPersonas: personas,
            steeringInbox: inbox
        ) { _ in }

        XCTAssertEqual(finished.stage, .completed, "Direct peer reply or steering failure must not abort the session")
        let hasVerdict = finished.entries.contains {
            if case .verdict = $0 { return true }
            return false
        }
        XCTAssertTrue(hasVerdict)
    }

    func testResumeInterruptedDebateContinuesFromInterruptedRoundWithoutRestartingRound1() async throws {
        let personas = DefaultRoster.personas
        let vera = personas.first { $0.id == DefaultRoster.veraID }!
        let marcus = personas.first { $0.id == DefaultRoster.marcusID }!
        let sable = personas.first { $0.id == DefaultRoster.sableID }!
        let debaters = [marcus, sable]

        let round1Calls = LockedBox<Int>(0)
        let round2PersonasCalled = LockedBox<[String]>([])

        let runner = FakeModelRunner { req in
            if req.systemPrompt.contains("BLIND OPENING") {
                round1Calls.withLock { $0 += 1 }
                return ModelCallResponse(rawText: """
                {"stance": "opening", "spoken_take": "Should not re-run Round 1!", "key_points": []}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("ROUND 2") {
                let speaker = req.systemPrompt.contains("You are Marcus") ? "Marcus" : "Sable"
                round2PersonasCalled.withLock { $0.append(speaker) }
                return ModelCallResponse(rawText: """
                {"stance": "cosigning", "spoken_take": "Completed remaining Round 2 turn.", "key_points": ["Aligned"]}
                """, durationMs: 5)
            } else if req.systemPrompt.contains("CO-SIGNED VERDICT") {
                return ModelCallResponse(rawText: """
                {
                  "headline": "Resumed Cleanly",
                  "spoken_verdict": "Picked up right where Round 2 left off.",
                  "recommendation": "Ship it.",
                  "action_steps": ["Done"],
                  "cosigned_by": ["Marcus", "Sable"]
                }
                """, durationMs: 5)
            }
            return ModelCallResponse(rawText: "{}", durationMs: 5)
        }

        // In Round 2 (`rebuttalIdx == 1`), `rotate([marcus, sable], by: 1)` orders `[sable, marcus]`.
        // Simulate Sable having already completed Round 2 before an error interrupted Marcus's turn!
        let interrupted = DebateSession(
            title: "Interrupted Mid-Round 2",
            moderatorID: vera.id,
            debaterIDs: debaters.map(\.id),
            maxRebuttalRounds: 1,
            mode: .debate,
            stage: .error,
            entries: [
                .userPrompt(UserPromptMessage(text: "Review the architecture.")),
                .roundBanner(RoundBanner(roundNumber: 1, title: "Round 1 · Blind Research & Opening Stances", subtitle: "Independent stances")),
                .turn(DebateTurn(roundNumber: 1, roundLabel: "Round 1", personaID: marcus.id, personaName: marcus.name, personaTitle: marcus.title, avatarSymbol: marcus.avatarSymbol, accentHex: marcus.accentHex, provider: marcus.provider, modelLabel: marcus.modelID, stance: .opening, spokenTake: "Marcus R1.", thoughtProcess: "")),
                .turn(DebateTurn(roundNumber: 1, roundLabel: "Round 1", personaID: sable.id, personaName: sable.name, personaTitle: sable.title, avatarSymbol: sable.avatarSymbol, accentHex: sable.accentHex, provider: sable.provider, modelLabel: sable.modelID, stance: .opening, spokenTake: "Sable R1.", thoughtProcess: "")),
                .roundBanner(RoundBanner(roundNumber: 2, title: "Round 2 · Live Council Cross-Examination", subtitle: "Cross-exam")),
                .turn(DebateTurn(roundNumber: 2, roundLabel: "Round 2", personaID: sable.id, personaName: sable.name, personaTitle: sable.title, avatarSymbol: sable.avatarSymbol, accentHex: sable.accentHex, provider: sable.provider, modelLabel: sable.modelID, stance: .challenging, spokenTake: "Sable R2.", thoughtProcess: "")),
                .systemNote(UUID(), "Simulated transient network drop")
            ]
        )

        let orchestrator = DebateOrchestrator(runner: runner)
        let resumed = try await orchestrator.resumeInterruptedDebate(
            into: interrupted,
            moderator: vera,
            debaters: debaters,
            allPersonas: personas
        ) { _ in }

        XCTAssertEqual(resumed.stage, .completed)
        XCTAssertEqual(round1Calls.withLock { $0 }, 0, "Resume must NOT restart Round 1 when Round 1 turns already exist")
        XCTAssertEqual(round2PersonasCalled.withLock { $0 }, ["Marcus"], "Resume must skip Sable (already spoke in Round 2) and run only Marcus")

        let r1Banners = resumed.entries.filter {
            if case .roundBanner(let b) = $0 { return b.roundNumber == 1 }
            return false
        }
        let r2Banners = resumed.entries.filter {
            if case .roundBanner(let b) = $0 { return b.roundNumber == 2 }
            return false
        }
        XCTAssertEqual(r1Banners.count, 1, "Must not duplicate Round 1 banner")
        XCTAssertEqual(r2Banners.count, 1, "Must not duplicate Round 2 banner")
    }
}
