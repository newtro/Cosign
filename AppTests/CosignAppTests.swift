import SwiftUI
import XCTest
@testable import Cosign
import CosignCore

@MainActor
final class CosignAppTests: XCTestCase {
    func testAppModelInitializesDefaultCouncilAndCreatesSession() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-apptest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        let appModel = AppModel(store: store, testing: true)

        XCTAssertEqual(appModel.sessions.count, 1)
        let session = try XCTUnwrap(appModel.currentSession)
        XCTAssertEqual(appModel.activeDebaters(for: session).count, 3)
        XCTAssertEqual(appModel.activeModerator(for: session).role, .moderator)

        // Custom persona creation persists cleanly
        let custom = Persona(
            name: "Dr. Nova",
            title: "The Physicist",
            tagline: "First principles",
            role: .debater,
            provider: .agy,
            modelID: "gemini-4-neon-high",
            personality: "Rigorous",
            debateStyle: "Crisp",
            accentHex: "#60A5FA",
            avatarSymbol: "sparkles",
            voicePresetID: "orion"
        )
        appModel.upsertPersona(custom)
        XCTAssertTrue(appModel.personas.contains(where: { $0.name == "Dr. Nova" }))

        // Populate session 1 with entries, create a 4-debater Build session 2, and verify switching back & forth in NSHostingView never deadlocks!
        var populated = appModel.sessions[0]
        populated.stage = .completed
        populated.entries = [
            .userPrompt(UserPromptMessage(text: "First session prompt")),
            .verdict(CosignVerdict(
                moderatorID: DefaultRoster.veraID,
                moderatorName: "Vera",
                headline: "Ship It",
                spokenVerdict: "Ship it cleanly.",
                recommendation: "Done."
            ))
        ]
        appModel.sessions[0] = populated

        appModel.createNewTaskBuildSession()
        if let buildSession = appModel.currentSession {
            appModel.updateCurrentSessionLineup(
                moderatorID: buildSession.moderatorID,
                debaterIDs: buildSession.debaterIDs + [custom.id]
            )
        }

        let hosting = NSHostingView(rootView: CosignRootView(model: appModel).environment(\.colorScheme, .dark))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 860)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))

        // Switch from 4-debater empty Build session -> populated Debate session -> back
        appModel.selectSession(populated.id)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        XCTAssertEqual(appModel.selectedSessionID, populated.id)

        appModel.selectSession(appModel.sessions[0].id)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        XCTAssertEqual(appModel.selectedSessionID, appModel.sessions[0].id)
    }

    func testSendPromptWhileBusyQueuesLiveSteeringForActiveLeader() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-steer-apptest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        let appModel = AppModel(store: store, testing: true)

        var runningSession = try XCTUnwrap(appModel.currentSession)
        runningSession.stage = .debating
        runningSession.entries = [
            .userPrompt(UserPromptMessage(text: "Evaluate our multiplayer server tick rate."))
        ]
        appModel.sessions[0] = runningSession

        let leader = appModel.activeModerator(for: runningSession)
        XCTAssertEqual(leader.name, "Vera")

        // Sending a prompt while the session is busy routes directly to live steering for the active leader (Vera)
        appModel.sendPrompt("Focus on 30 Hz mobile battery usage before deciding.")

        let queued = appModel.pendingSteeringMessages(for: runningSession.id)
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued.first?.isSteering, true)
        XCTAssertEqual(queued.first?.steeredToPersonaName, "Vera")
        XCTAssertEqual(queued.first?.text, "Focus on 30 Hz mobile battery usage before deciding.")

        // Render the live busy UI with queued steering card + composer Steer button to verify zero layout/hosting issues
        let hosting = NSHostingView(rootView: CosignRootView(model: appModel).environment(\.colorScheme, .dark))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 860)
        hosting.layoutSubtreeIfNeeded()

        // Stopping a run flushes any unconsumed steering note into session.entries so the user's input is never lost
        appModel.stopCurrentRun()
        XCTAssertTrue(appModel.pendingSteeringMessages(for: runningSession.id).isEmpty)
        let committedPrompts = appModel.currentSession?.entries.compactMap { entry -> UserPromptMessage? in
            if case .userPrompt(let msg) = entry, msg.isSteering == true { return msg }
            return nil
        } ?? []
        XCTAssertEqual(committedPrompts.count, 1)
        XCTAssertEqual(committedPrompts.first?.steeredToPersonaName, "Vera")
    }

    func testCoordinatorLedModeAnyCoordinatorAndSaveEphemeralPersonaToRoster() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-coord-apptest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(rootDirectory: tempDir)
        let appModel = AppModel(store: store, testing: true)

        // Switch to Coordinator-Led mode and pick Marcus (a debater) as Coordinator
        appModel.setCurrentSessionTeamAssemblyMode(.coordinatorLed)
        appModel.setCurrentSessionCoordinator(DefaultRoster.marcusID)

        let session = try XCTUnwrap(appModel.currentSession)
        XCTAssertTrue(session.isCoordinatorLed)
        XCTAssertEqual(appModel.activeModerator(for: session).id, DefaultRoster.marcusID)
        XCTAssertTrue(appModel.activeDebaters(for: session).isEmpty)

        // Attach a session-scoped ephemeral specialist and verify AppModel resolves it & can promote it to permanent roster
        let ephemeral = Persona(
            name: "Kira",
            title: "The Storage Specialist",
            tagline: "SQLite WAL specialist",
            role: .debater,
            provider: .claude,
            modelID: "claude-opus-5-5",
            personality: "Rigorous",
            debateStyle: "Literal",
            accentHex: "#38BDF8",
            avatarSymbol: "cpu.fill",
            voicePresetID: "sable",
            isBuiltIn: false,
            isSessionEphemeral: true
        )
        var updated = session
        updated.upsertSessionPersona(ephemeral)
        updated.debaterIDs = [ephemeral.id]
        updated.entries = [
            .teamProposal(TeamProposal(
                coordinatorID: DefaultRoster.marcusID,
                coordinatorName: "Marcus",
                coordinatorAccentHex: "#34D399",
                spokenSummary: "I created Kira for storage.",
                teamRationale: "Deep SQLite coverage.",
                members: [
                    TeamProposalMember(persona: ephemeral, isNewlyCreated: true, rationale: "Owns WAL.", isIncluded: true)
                ]
            ))
        ]
        appModel.sessions[0] = updated

        XCTAssertEqual(appModel.persona(for: ephemeral.id)?.name, "Kira")
        XCTAssertFalse(appModel.isPersonaInPermanentRoster(ephemeral.id))
        XCTAssertEqual(appModel.activeDebaters(for: updated).map(\.name), ["Kira"])

        // Render TeamProposalCardView in NSHostingView to verify zero SwiftUI layout issues
        let hosting = NSHostingView(rootView: CosignRootView(model: appModel).environment(\.colorScheme, .dark))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 860)
        hosting.layoutSubtreeIfNeeded()

        // 1-click Save to Roster promotes Kira permanently
        appModel.saveEphemeralPersonaToRoster(ephemeral)
        XCTAssertTrue(appModel.isPersonaInPermanentRoster(ephemeral.id))
        XCTAssertFalse(try XCTUnwrap(appModel.personas.first(where: { $0.id == ephemeral.id })).isEphemeral)
    }

    func testOptionalVisualUISnapshots() throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["COSIGN_SNAPSHOT_DIR"], !outDirPath.isEmpty else {
            return
        }
        let outDir = URL(fileURLWithPath: outDirPath)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-snap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = SessionStore(rootDirectory: tempDir)
        let appModel = AppModel(store: store, testing: true)

        // 1. Welcome state snapshot
        saveSnapshot(
            CosignRootView(model: appModel)
                .frame(width: 1240, height: 820)
                .environment(\.colorScheme, .dark),
            to: outDir.appendingPathComponent("ui_welcome_chamber.png")
        )

        // 2. Populated debate + verdict snapshot
        var rich = appModel.currentSession!
        rich.title = "Subscription AI Council Architecture"
        rich.stage = .completed
        rich.entries = [
            .userPrompt(UserPromptMessage(text: "I want a native Mac council app over my Claude, OpenAI, and Gemini Ultra subscriptions with spirited local voices.")),
            .roundBanner(RoundBanner(roundNumber: 2, title: "Round 2 · Cross-Examination & Rebuttals", subtitle: "Challenging assumptions and sharpening the design")),
            .turn(DebateTurn(
                roundNumber: 2,
                roundLabel: "Round 2",
                personaID: DefaultRoster.sableID,
                personaName: "Sable",
                personaTitle: "The Skeptic",
                avatarSymbol: "flame.fill",
                accentHex: "#F43F5E",
                provider: .claude,
                modelLabel: "Claude Opus 5.5",
                stance: .challenging,
                targetPersonaName: "Marcus",
                spokenTake: "[chuckle] Hold on Marcus—if you run those CLIs against the user's real home directory, every personal skill and memory file will affect the personas. Isolate HOME or don't bother.",
                thoughtProcess: "Shared CLI contexts cause unintended bias across turns.",
                keyPoints: ["Sandbox HOME per call", "Sync refreshed OAuth tokens back"],
                durationMs: 3820
            )),
            .verdict(CosignVerdict(
                moderatorID: DefaultRoster.veraID,
                moderatorName: "Vera",
                headline: "Ship a Native SwiftUI App Over Isolated Subscription CLIs + MLX Chatterbox",
                spokenVerdict: "We have a clear verdict: pair a compact two-layer SwiftUI studio interface with isolated subscription CLIs and local Chatterbox Turbo voices.",
                recommendation: "Run `claude`, `codex`, and `agy` inside temporary home directories so personas stay isolated while using flat-rate subscription quota, and synthesize spoken turns locally on Metal with Chatterbox Turbo.",
                actionSteps: [
                    "Run parallel blind opening stances before cross-examination to prevent groupthink",
                    "Keep turn cards to 2–4 spoken sentences with 1-click expandable thought drawers"
                ],
                keyTradeoffs: ["macOS Apple Silicon focus vs. zero cloud API or TTS token cost"],
                cosignedPersonaIDs: [DefaultRoster.marcusID, DefaultRoster.orionID],
                cosignedNames: ["Marcus", "Orion"],
                dissents: [
                    MinorityDissent(
                        personaID: DefaultRoster.sableID,
                        personaName: "Sable",
                        accentHex: "#F43F5E",
                        coreObjection: "Watch for CLI flag changes across auto-updates—keep fallback parsers so a CLI output format change never breaks a live session."
                    )
                ],
                moderatorThoughtProcess: "All three debaters converged on isolated CLI sandboxes; preserved Sable's CLI-version resilience warning."
            ))
        ]
        appModel.sessions[0] = rich

        saveSnapshot(
            CosignRootView(model: appModel)
                .environment(\.colorScheme, .dark),
            to: outDir.appendingPathComponent("ui_live_debate_verdict.png"),
            size: NSSize(width: 1240, height: 960)
        )

        saveSnapshot(
            PersonaStudioSheet(model: appModel)
                .environment(\.colorScheme, .dark),
            to: outDir.appendingPathComponent("ui_persona_studio.png"),
            size: NSSize(width: 920, height: 690)
        )
    }

    func testPresentedDocumentReaderAndNativeDeliverableViews() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cosign-docreader-\(UUID().uuidString)")
        let deliverablesDir = tempDir.appendingPathComponent("AuditDeliverables")
        try FileManager.default.createDirectory(at: deliverablesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mdFile = deliverablesDir.appendingPathComponent("SCV2-Security-Audit-Report.md")
        let csvFile = deliverablesDir.appendingPathComponent("prioritized-work-items.csv")
        try """
        # SCV2 Consolidated Security Audit

        ## Executive Overview
        Reviewed 175 backlog items across 156 controllers and verified 2,025 endpoints.

        | Priority | Count | Recommended Disposition |
        | :--- | :---: | :--- |
        | **P1 Critical** | 12 | Remediate in current release cycle |
        | **P2 High** | 29 | Schedule for next sprint |
        | **P3 Medium** | 64 | Bundle with module maintenance |
        """.write(to: mdFile, atomically: true, encoding: .utf8)

        try """
        WorkItemID,Category,AssignedPriority,Controller,VerifiedSummary
        11734,Multi-Tenant Auth,P1,CompanyExportController,"Missing companyId membership check on delegated export route"
        12067,Supply Chain,P1,ReportingService,"Pinned transitive assembly version and verified advisory status"
        11802,Session & Auth,P2,TokenRefreshController,"Enforce rotation on refresh token reuse detection"
        11910,Audit Logging,P3,AdminAuditController,"Include actor tenant context in administrative export logs"
        """.write(to: csvFile, atomically: true, encoding: .utf8)

        let store = SessionStore(rootDirectory: tempDir)
        let appModel = AppModel(store: store, testing: true)

        let mdDeliverable = WorkspaceDeliverableItem(
            title: "SCV2 Security Audit Report",
            filePath: mdFile.path,
            kind: .markdown,
            category: .reportOrDoc,
            description: "Consolidated executive and technical report",
            fileSizeBytes: 512
        )
        let csvDeliverable = WorkspaceDeliverableItem(
            title: "Prioritized Work Items",
            filePath: csvFile.path,
            kind: .csv,
            category: .dataTable,
            description: "175 deduplicated work items with assigned priority",
            fileSizeBytes: 640
        )

        let presentation = SessionPresentationDocument(
            authorPersonaID: DefaultRoster.atlasID,
            authorName: "Atlas",
            authorTitle: "The Tech Lead",
            authorAccentHex: "#34D399",
            sessionMode: .build,
            title: "SCV2 Security Audit & Backlog Prioritization",
            spokenAnnouncement: "The security audit is complete. Out of 175 work items reviewed across 2,025 endpoints, 24 priorities were updated and 4 new P1 findings were logged.",
            summaryMarkdown: """
            ## Executive Summary

            > [!IMPORTANT] Audit Scope Only — Zero Production Code Modified
            > Verified 175 Azure Boards security work items and 2,025 controller endpoints at commit `41bb8fd4b7`.

            ### Priority Distribution & Immediate Actions

            | Tier | Items | Key Focus Area | Target Window |
            | :--- | :---: | :--- | :--- |
            | **P1 Critical** | 12 | Cross-tenant authorization & reporting dependencies | Immediate |
            | **P2 High** | 29 | Delegated portal routes & token rotation | Next Sprint |
            | **P3 / P4** | 134 | Hardening, telemetry & defense-in-depth | Backlog |

            - [x] Audited all 2,025 backend actions across 156 controllers (`0` unreviewed routes remaining)
            - [x] Verified 18 closed security items (`7` Fixed, `11` Partially Fixed)
            - [x] Logged machine-readable Azure Boards changelog (`24` priority updates, `4` new P1 items)
            """,
            fullDocumentMarkdown: """
            ## Objectives & Pinned Baseline

            Evaluated the SCV2 repository and Azure Boards security backlog to establish an evidence-backed remediation order without altering application source code.

            ## Detailed Findings by Domain

            | Finding ID | Work Item | Domain | Severity | Summary |
            | :--- | :---: | :--- | :---: | :--- |
            | `KIRA-BE-34` | `#11734` | Multi-Tenant Backend | **P1** | Delegated family-portal routes require explicit `coid` membership guard |
            | `DEVON-ID-09` | `#12067` | Identity & Dependencies | **P1** | Wildcard reporting package resolved and verified against 2026 advisories |
            | `SABLE-EX-04` | `NEW` | Cross-Domain Chain | **P1** | Token scope reuse combined with export endpoint amplifies tenant exposure |

            ## Specialist Workstreams Completed

            1. **Kira (Backend & Multi-Tenant):** Completed 2,025-row endpoint inventory and verified all 52 delegated access routes.
            2. **Devon (Identity, Secrets & Cloud):** Audited 28 identity and secret-handling findings across production and dev release definitions.
            3. **Sable (Adversarial Severity Review):** Challenged and ruled on 155 severity classifications and cross-domain exploit chains.
            4. **Tariq & Warden (Backlog & Completeness):** Reconciled all 175 live work items and verified zero git modifications in SCV2.
            """,
            deliverables: [mdDeliverable, csvDeliverable],
            highlightMetrics: [
                "175 Work Items Prioritized",
                "2,025 Endpoints Verified",
                "24 Priorities Updated",
                "14 Deliverable Files"
            ],
            isAISynthesized: true
        )

        var session = try XCTUnwrap(appModel.currentSession)
        session.title = "SCV2 Security Audit and Backlog Prioritization"
        session.mode = .build
        session.stage = .completed
        session.workspacePath = deliverablesDir.path
        session.entries = [
            .userPrompt(UserPromptMessage(text: "Evaluate the highest priority security items across our 80+ DevOps items and SCV2 repo.")),
            .presentation(presentation)
        ]
        appModel.sessions[0] = session

        XCTAssertNotNil(appModel.effectivePresentation(for: session))
        XCTAssertEqual(appModel.activeCanvasViewMode, .conversation)

        // 1. Render Timeline with inline SessionPresentationCardView
        let timelineHosting = NSHostingView(rootView: CosignRootView(model: appModel).environment(\.colorScheme, .dark))
        timelineHosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 920)
        timelineHosting.layoutSubtreeIfNeeded()

        if let outDirPath = ProcessInfo.processInfo.environment["COSIGN_SNAPSHOT_DIR"], !outDirPath.isEmpty {
            let outDir = URL(fileURLWithPath: outDirPath)
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            saveSnapshot(
                CosignRootView(model: appModel).environment(\.colorScheme, .dark),
                to: outDir.appendingPathComponent("ui_inline_presentation_card.png"),
                size: NSSize(width: 1320, height: 960)
            )
        }

        // 2. Switch to Full-Pane Report Reader (Formatted Summary)
        appModel.openReportStudio(initialTab: .summary)
        XCTAssertEqual(appModel.activeCanvasViewMode, .report)
        XCTAssertEqual(appModel.activeReportTab, .summary)

        if let outDirPath = ProcessInfo.processInfo.environment["COSIGN_SNAPSHOT_DIR"], !outDirPath.isEmpty {
            let outDir = URL(fileURLWithPath: outDirPath)
            saveSnapshot(
                CosignRootView(model: appModel).environment(\.colorScheme, .dark),
                to: outDir.appendingPathComponent("ui_report_studio_summary.png"),
                size: NSSize(width: 1320, height: 900)
            )
        }

        // 3. Switch to Full Version (Everything Done)
        appModel.openReportStudio(initialTab: .fullReport)
        XCTAssertEqual(appModel.activeReportTab, .fullReport)

        if let outDirPath = ProcessInfo.processInfo.environment["COSIGN_SNAPSHOT_DIR"], !outDirPath.isEmpty {
            let outDir = URL(fileURLWithPath: outDirPath)
            saveSnapshot(
                CosignRootView(model: appModel).environment(\.colorScheme, .dark),
                to: outDir.appendingPathComponent("ui_report_studio_full.png"),
                size: NSSize(width: 1320, height: 900)
            )
        }

        // 4. Switch to Native In-App CSV Spreadsheet Deliverable (Zero Excel needed!)
        appModel.openReportStudio(initialTab: .deliverable(csvDeliverable.id))
        XCTAssertEqual(appModel.activeReportTab, .deliverable(csvDeliverable.id))

        let csvHosting = NSHostingView(rootView: CosignRootView(model: appModel).environment(\.colorScheme, .dark))
        csvHosting.frame = NSRect(x: 0, y: 0, width: 1320, height: 900)
        csvHosting.layoutSubtreeIfNeeded()

        if let outDirPath = ProcessInfo.processInfo.environment["COSIGN_SNAPSHOT_DIR"], !outDirPath.isEmpty {
            let outDir = URL(fileURLWithPath: outDirPath)
            saveSnapshot(
                CosignRootView(model: appModel).environment(\.colorScheme, .dark),
                to: outDir.appendingPathComponent("ui_report_studio_csv_table.png"),
                size: NSSize(width: 1320, height: 900)
            )
        }
    }

    private func saveSnapshot<V: View>(_ view: V, to url: URL, size: NSSize = NSSize(width: 1240, height: 860)) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        hosting.layoutSubtreeIfNeeded()

        guard let contentView = window.contentView,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
            return
        }
        contentView.cacheDisplay(in: contentView.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }
}
