import AppKit
import CosignCore
import CosignVoice
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Selection Types for In-App Report & Deliverable Presentation

enum ReportSectionTab: Hashable {
    case summary
    case fullReport
    case chronicle
    case deliverable(UUID)
}

enum InlinePresentationTab: String, CaseIterable, Identifiable {
    case summary = "Formatted Summary"
    case fullReport = "Full Version (Everything Done)"
    case deliverables = "Deliverables & Tables"
    case chronicle = "Session Chronicle"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .summary: return "sparkles.rectangle.stack.fill"
        case .fullReport: return "doc.richtext.fill"
        case .deliverables: return "tablecells.fill"
        case .chronicle: return "list.bullet.rectangle.portrait.fill"
        }
    }
}

// MARK: - Inline Bottom-of-Timeline Presented Document Card

struct SessionPresentationCardView: View {
    @ObservedObject var model: AppModel
    let session: DebateSession
    let document: SessionPresentationDocument

    @State private var selectedTab: InlinePresentationTab = .summary
    @State private var selectedDeliverableID: UUID?
    @State private var copiedMarkdown: Bool = false

    private var latestVerdict: CosignVerdict? {
        for entry in session.entries.reversed() {
            if case .verdict(let v) = entry { return v }
        }
        return nil
    }

    private var availableTabs: [InlinePresentationTab] {
        if document.deliverables.isEmpty {
            return [.summary, .fullReport, .chronicle]
        }
        return [.summary, .fullReport, .deliverables, .chronicle]
    }

    private var activeDeliverable: WorkspaceDeliverableItem? {
        if let id = selectedDeliverableID,
           let match = document.deliverables.first(where: { $0.id == id }) {
            return match
        }
        return document.deliverables.first
    }

    var body: some View {
        let isSpeakingNow = model.voiceEngine.activeItem?.id == document.id && model.voiceEngine.isPlaying
        let accent = Color(hex: document.authorAccentHex)

        VStack(alignment: .leading, spacing: 18) {
            // Top Emblem Header & Action Bar
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    headerBadge(accent: accent)
                    Spacer(minLength: 10)
                    actionButtonsRow(isSpeakingNow: isSpeakingNow)
                }

                VStack(alignment: .leading, spacing: 10) {
                    headerBadge(accent: accent)
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        actionButtonsRow(isSpeakingNow: isSpeakingNow)
                    }
                }
            }

            // Document Title
            Text(document.title)
                .font(.system(size: 23, weight: .bold, design: .serif))
                .foregroundStyle(StudioTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            // Highlight Metric Chips
            if !document.highlightMetrics.isEmpty {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(document.highlightMetrics, id: \.self) { metric in
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(StudioTheme.emerald)
                            Text(metric)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(StudioTheme.inkPrimary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(StudioTheme.emerald.opacity(0.11))
                                .overlay(Capsule().strokeBorder(StudioTheme.emerald.opacity(0.30), lineWidth: 1))
                        )
                    }
                }
            }

            // Spoken Executive Overview Box
            if !document.spokenAnnouncement.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("EXECUTIVE OVERVIEW · \(document.authorName.uppercased())")
                        .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                        .tracking(0.9)
                        .foregroundStyle(StudioTheme.brassBright)

                    ExpressiveSpokenTextView(
                        rawText: document.spokenAnnouncement,
                        accent: StudioTheme.brassBright,
                        showCues: model.preferences.showVocalTagsInText
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(StudioTheme.brass.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(StudioTheme.brass.opacity(0.28), lineWidth: 1)
                        )
                )
            }

            // Segmented In-Card Document Mode Selector (Always Open & Visible On Screen)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(availableTabs) { tab in
                        let isSelected = selectedTab == tab
                        let badgeSuffix = (tab == .deliverables) ? " (\(document.deliverables.count))" : ""
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tab.symbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(tab.rawValue + badgeSuffix)
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(isSelected ? Color(hex: "#090B10") : StudioTheme.inkSecondary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 7.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        isSelected
                                            ? AnyShapeStyle(LinearGradient(
                                                colors: [StudioTheme.brassBright, StudioTheme.brass],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ))
                                            : AnyShapeStyle(Color.white.opacity(0.05))
                                    )
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isSelected ? Color.clear : Color.white.opacity(0.10), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Active Document Surface (Rendered Directly On Screen — Zero External Viewers!)
            VStack(alignment: .leading, spacing: 14) {
                switch selectedTab {
                case .summary:
                    StudioMarkdownDocumentView(markdown: document.summaryMarkdown)

                    if !document.deliverables.isEmpty {
                        Divider().overlay(Color.white.opacity(0.08))
                        deliverableQuickJumpStrip
                    }

                case .fullReport:
                    StudioMarkdownDocumentView(markdown: document.fullDocumentMarkdown)

                case .deliverables:
                    deliverablesInlineBrowser

                case .chronicle:
                    StudioMarkdownDocumentView(
                        markdown: SessionReportAssembler.buildFullChronicleMarkdown(for: session)
                    )
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(StudioTheme.drawerBg.opacity(0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
                    )
            )
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(
            cornerRadius: 20,
            fill: Color(hex: "#121826"),
            glowColor: StudioTheme.emerald,
            glowIntensity: isSpeakingNow ? 0.36 : 0.22
        )
        .onAppear {
            if selectedDeliverableID == nil {
                selectedDeliverableID = document.deliverables.first?.id
            }
        }
    }

    private func headerBadge(accent: Color) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [StudioTheme.emerald, StudioTheme.sky],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 36, height: 36)
                    .shadow(color: StudioTheme.emerald.opacity(0.35), radius: 8)
                Image(systemName: "doc.text.image.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color(hex: "#090B10"))
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.activeMode == .build
                         ? "FINAL TASK REPORT & DELIVERABLES"
                         : "PRESENTED COUNCIL SUMMARY & FULL REPORT")
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .tracking(1.0)
                        .foregroundStyle(StudioTheme.emerald)

                    if !document.isAISynthesized {
                        Text("AUTO-COMPILED")
                            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                            .tracking(0.5)
                            .foregroundStyle(StudioTheme.sky)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(StudioTheme.sky.opacity(0.15)))
                    }
                }
                Text("Presented in-app by \(document.authorName) (\(document.authorTitle))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(StudioTheme.inkSecondary)
            }
        }
    }

    @ViewBuilder
    private func actionButtonsRow(isSpeakingNow: Bool) -> some View {
        Button {
            model.openReportStudio(initialTab: selectedTab == .fullReport ? .fullReport : .summary)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.expand.vertical")
                    .font(.system(size: 11, weight: .bold))
                Text("Open Full Reader")
            }
        }
        .buttonStyle(BrassPrimaryButtonStyle())
        .help("Open this report and all generated documents/tables in the full-window Studio Reader")

        if !document.isAISynthesized && !session.stage.isBusy {
            Button {
                model.synthesizeReportForCurrentSession()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5))
                    Text("AI Executive Summary")
                }
            }
            .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.sky, active: true))
            .help("Have \(document.authorName) write a fresh AI-synthesized Executive Summary & Full Report for this session")
        }

        if let verdict = latestVerdict, verdict.wasExecuted != true, session.activeMode == .debate {
            Button {
                model.openBuildLaunchSheet(for: verdict)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "hammer.fill")
                        .font(.system(size: 10.5))
                    Text("Build This Plan…")
                }
            }
            .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.brassBright, active: true))
            .disabled(session.stage.isBusy)
        }

        if let verdict = latestVerdict {
            Button {
                model.openHandoffSheet(for: verdict)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 10.5))
                    Text("Handoff")
                }
            }
            .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.emerald, active: true))
        }

        Button {
            model.replayPresentation(document)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isSpeakingNow ? "waveform" : "speaker.wave.2.fill")
                    .font(.system(size: 11))
                Text("Speak")
            }
        }
        .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.brassBright, active: isSpeakingNow))

        Button {
            let exported = SessionReportAssembler.exportCombinedMarkdown(for: document)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(exported, forType: .string)
            copiedMarkdown = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                copiedMarkdown = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copiedMarkdown ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                Text(copiedMarkdown ? "Copied" : "Copy All")
            }
        }
        .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.emerald, active: copiedMarkdown))
    }

    private var deliverableQuickJumpStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("GENERATED DOCUMENTS & TABLES (CLICK TO READ RIGHT HERE IN COSIGN)")
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .tracking(0.85)
                    .foregroundStyle(StudioTheme.sky)
                Spacer()
                Button("Open All in Full Reader →") {
                    if let first = document.deliverables.first {
                        model.openReportStudio(initialTab: .deliverable(first.id))
                    } else {
                        model.openReportStudio(initialTab: .fullReport)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(StudioTheme.brassBright)
            }

            FlowLayout(spacing: 7, lineSpacing: 7) {
                ForEach(document.deliverables.prefix(12)) { item in
                    Button {
                        selectedDeliverableID = item.id
                        withAnimation(.easeOut(duration: 0.18)) {
                            selectedTab = .deliverables
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.kind.symbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(deliverableTint(for: item))
                            Text(item.fileName)
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(StudioTheme.inkPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.white.opacity(0.045))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(deliverableTint(for: item).opacity(0.32), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help(item.description)
                }
            }
        }
    }

    private var deliverablesInlineBrowser: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(document.deliverables) { item in
                        let active = activeDeliverable?.id == item.id
                        Button {
                            selectedDeliverableID = item.id
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.kind.symbolName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(active ? Color(hex: "#090B10") : deliverableTint(for: item))
                                Text(item.fileName)
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(active ? Color(hex: "#090B10") : StudioTheme.inkPrimary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(active ? deliverableTint(for: item) : Color.white.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let item = activeDeliverable {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.fileName)
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundStyle(StudioTheme.inkPrimary)
                        if !item.description.isEmpty {
                            Text(item.description)
                                .font(.system(size: 12))
                                .foregroundStyle(StudioTheme.inkSecondary)
                        }
                    }
                    Spacer()
                    Button {
                        model.openReportStudio(initialTab: .deliverable(item.id))
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10))
                            Text("Expand in Full Reader")
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.sky, active: true))
                }
                .padding(.bottom, 4)

                StudioDeliverableViewer(item: item, searchQuery: "", isInlineCompact: true)
            }
        }
    }
}

private func deliverableTint(for item: WorkspaceDeliverableItem) -> Color {
    switch item.kind {
    case .markdown, .richDocument: return StudioTheme.brassBright
    case .csv, .tsv: return StudioTheme.emerald
    case .json: return StudioTheme.sky
    case .pdf: return StudioTheme.crimson
    case .codeOrText: return StudioTheme.inkSecondary
    }
}

// MARK: - Full-Pane In-App Document & Deliverable Reader Workspace

struct SessionFullReportWorkspaceView: View {
    @ObservedObject var model: AppModel
    let session: DebateSession
    let document: SessionPresentationDocument

    @State private var searchQuery: String = ""
    @State private var scrollTargetAnchor: String?
    @State private var copiedNotice: Bool = false
    @State private var showModifiedCodeFiles: Bool = false

    private var selectedSection: ReportSectionTab {
        model.activeReportTab
    }

    private var currentOutline: [MarkdownOutlineEntry] {
        switch selectedSection {
        case .summary:
            return MarkdownBlockParser.extractOutline(MarkdownBlockParser.parse(document.summaryMarkdown))
        case .fullReport:
            return MarkdownBlockParser.extractOutline(MarkdownBlockParser.parse(document.fullDocumentMarkdown))
        case .chronicle:
            let md = SessionReportAssembler.buildFullChronicleMarkdown(for: session)
            return MarkdownBlockParser.extractOutline(MarkdownBlockParser.parse(md))
        case .deliverable(let id):
            guard let item = document.deliverables.first(where: { $0.id == id }),
                  item.kind == .markdown,
                  let text = DeliverableScanner.readPrefixString(atPath: item.filePath, maxBytes: 350_000, maxChars: 250_000) else {
                return []
            }
            return MarkdownBlockParser.extractOutline(MarkdownBlockParser.parse(text))
        }
    }

    private var reportDocs: [WorkspaceDeliverableItem] {
        document.deliverables.filter { $0.category == .reportOrDoc }
    }

    private var dataTables: [WorkspaceDeliverableItem] {
        document.deliverables.filter { $0.category == .dataTable }
    }

    private var codeFiles: [WorkspaceDeliverableItem] {
        document.deliverables.filter { $0.category == .sourceOrConfig }
    }

    var body: some View {
        let isSpeakingNow = model.voiceEngine.activeItem?.id == document.id && model.voiceEngine.isPlaying

        VStack(spacing: 0) {
            // Top Studio Document Toolbar
            HStack(spacing: 12) {
                Button {
                    model.setCanvasViewMode(.conversation)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                        Text("Conversation Timeline")
                    }
                }
                .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.brassBright, active: true))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(activeHeaderTitle)
                        .font(.system(size: 15, weight: .bold, design: .serif))
                        .foregroundStyle(StudioTheme.inkPrimary)
                        .lineLimit(1)
                    Text(activeHeaderSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(StudioTheme.inkMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // Search / Filter Box
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(StudioTheme.inkMuted)
                    TextField("Search or filter document…", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(StudioTheme.inkPrimary)
                        .frame(minWidth: 150, maxWidth: 230)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(StudioTheme.inkMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(StudioTheme.drawerBg)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                )

                if !session.stage.isBusy {
                    Button {
                        model.synthesizeReportForCurrentSession()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5))
                            Text(document.isAISynthesized ? "Refresh Report" : "AI Summary")
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.sky, active: !document.isAISynthesized))
                    .help("Synthesize a fresh Executive Summary & Full Report with \(document.authorName)")
                }

                Button {
                    model.replayPresentation(document)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isSpeakingNow ? "waveform" : "speaker.wave.2.fill")
                            .font(.system(size: 10.5))
                        Text("Speak")
                    }
                }
                .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.brassBright, active: isSpeakingNow))

                Button {
                    copyActiveContent()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copiedNotice ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copiedNotice ? "Copied" : "Copy")
                    }
                }
                .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.emerald, active: copiedNotice))

                Button {
                    exportReportMarkdownWithSavePanel()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10.5))
                        Text("Save .md…")
                    }
                }
                .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.inkSecondary))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
            .background(StudioTheme.cardSurface.opacity(0.95))

            Divider().overlay(Color.white.opacity(0.08))

            // Split Navigation Rail + Main Document Canvas
            HStack(spacing: 0) {
                documentSidebarRail
                    .frame(width: 256)
                    .background(StudioTheme.sidebarBg.opacity(0.72))

                Divider().overlay(Color.white.opacity(0.08))

                mainDocumentSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var activeHeaderTitle: String {
        switch selectedSection {
        case .summary:
            return "\(document.title) — Formatted Summary"
        case .fullReport:
            return "\(document.title) — Full Report (Everything Done)"
        case .chronicle:
            return "\(session.title) — Complete Session Chronicle"
        case .deliverable(let id):
            if let item = document.deliverables.first(where: { $0.id == id }) {
                return item.fileName
            }
            return document.title
        }
    }

    private var activeHeaderSubtitle: String {
        switch selectedSection {
        case .summary:
            return "Executive summary & top findings · Prepared by \(document.authorName)"
        case .fullReport:
            return "Comprehensive end-to-end report of all findings, decisions, waves & verification"
        case .chronicle:
            return "Every round, wave, specialist spoken turn, detailed thought notes & tools used"
        case .deliverable(let id):
            if let item = document.deliverables.first(where: { $0.id == id }) {
                return item.description.isEmpty ? item.filePath : item.description
            }
            return ""
        }
    }

    private var documentSidebarRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Core Synthesized Sections
                VStack(alignment: .leading, spacing: 5) {
                    railSectionHeader("COUNCIL REPORT")

                    railPrimaryButton(
                        title: "Formatted Summary",
                        subtitle: "Executive overview & key takeaways",
                        symbol: "sparkles.rectangle.stack.fill",
                        tint: StudioTheme.brassBright,
                        tab: .summary
                    )

                    if selectedSection == .summary {
                        outlineJumpList(currentOutline)
                    }

                    railPrimaryButton(
                        title: "Full Version (Everything Done)",
                        subtitle: "All findings, details & deliverables",
                        symbol: "doc.richtext.fill",
                        tint: StudioTheme.emerald,
                        tab: .fullReport
                    )

                    if selectedSection == .fullReport {
                        outlineJumpList(currentOutline)
                    }

                    railPrimaryButton(
                        title: "Session Chronicle",
                        subtitle: "Every specialist turn & full notes",
                        symbol: "list.bullet.rectangle.portrait.fill",
                        tint: StudioTheme.sky,
                        tab: .chronicle
                    )

                    if selectedSection == .chronicle {
                        outlineJumpList(currentOutline)
                    }
                }

                // Discovered Reports & Rich Documents
                if !reportDocs.isEmpty {
                    Divider().overlay(Color.white.opacity(0.07))
                    VStack(alignment: .leading, spacing: 5) {
                        railSectionHeader("REPORTS & DOCUMENTS (\(reportDocs.count))")
                        ForEach(reportDocs) { item in
                            railDeliverableButton(item)
                            if selectedSection == .deliverable(item.id) && item.kind == .markdown {
                                outlineJumpList(currentOutline)
                            }
                        }
                    }
                }

                // Discovered Spreadsheets & JSON Data Tables
                if !dataTables.isEmpty {
                    Divider().overlay(Color.white.opacity(0.07))
                    VStack(alignment: .leading, spacing: 5) {
                        railSectionHeader("TABLES & STRUCTURED DATA (\(dataTables.count))")
                        ForEach(dataTables) { item in
                            railDeliverableButton(item)
                        }
                    }
                }

                // Touched Source / Config Files
                if !codeFiles.isEmpty {
                    Divider().overlay(Color.white.opacity(0.07))
                    VStack(alignment: .leading, spacing: 5) {
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                showModifiedCodeFiles.toggle()
                            }
                        } label: {
                            HStack {
                                railSectionHeader("CODE & TESTS (\(codeFiles.count))")
                                Spacer()
                                Image(systemName: showModifiedCodeFiles ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(StudioTheme.inkMuted)
                            }
                        }
                        .buttonStyle(.plain)

                        if showModifiedCodeFiles || codeFiles.contains(where: { selectedSection == .deliverable($0.id) }) {
                            ForEach(codeFiles) { item in
                                railDeliverableButton(item)
                            }
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private func railSectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
            .tracking(0.85)
            .foregroundStyle(StudioTheme.inkMuted)
            .padding(.horizontal, 4)
    }

    private func railPrimaryButton(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color,
        tab: ReportSectionTab
    ) -> some View {
        let active = selectedSection == tab
        return Button {
            model.activeReportTab = tab
        } label: {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(active ? tint : StudioTheme.inkSecondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12.5, weight: active ? .bold : .semibold))
                        .foregroundStyle(active ? StudioTheme.inkPrimary : StudioTheme.inkSecondary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(StudioTheme.inkMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(active ? tint.opacity(0.14) : Color.white.opacity(0.02))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.42) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func railDeliverableButton(_ item: WorkspaceDeliverableItem) -> some View {
        let tab = ReportSectionTab.deliverable(item.id)
        let active = selectedSection == tab
        let tint = deliverableTint(for: item)
        return Button {
            model.activeReportTab = tab
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(active ? tint : StudioTheme.inkMuted)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.fileName)
                        .font(.system(size: 11.5, weight: active ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(active ? StudioTheme.inkPrimary : StudioTheme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 4) {
                        Text(item.kind.label)
                        if let sz = item.fileSizeBytes {
                            Text("· \(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))")
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(StudioTheme.inkMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(active ? tint.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(active ? tint.opacity(0.42) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help(item.filePath)
    }

    @ViewBuilder
    private func outlineJumpList(_ entries: [MarkdownOutlineEntry]) -> some View {
        if entries.count > 1 {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(entries.prefix(24)) { entry in
                    Button {
                        scrollTargetAnchor = entry.id
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(StudioTheme.brassBright.opacity(0.6))
                                .frame(width: 4, height: 4)
                            Text(entry.title)
                                .font(.system(size: 11))
                                .foregroundStyle(StudioTheme.inkSecondary)
                                .lineLimit(1)
                        }
                        .padding(.leading, entry.level >= 3 ? 22 : 12)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var mainDocumentSurface: some View {
        switch selectedSection {
        case .summary:
            scrollableMarkdownCanvas(
                title: document.title,
                kicker: "FORMATTED EXECUTIVE SUMMARY · \(document.authorName.uppercased())",
                metrics: document.highlightMetrics,
                markdown: document.summaryMarkdown
            )

        case .fullReport:
            scrollableMarkdownCanvas(
                title: document.title,
                kicker: "FULL REPORT · EVERYTHING DONE & DISCOVERED",
                metrics: document.highlightMetrics,
                markdown: document.fullDocumentMarkdown
            )

        case .chronicle:
            scrollableMarkdownCanvas(
                title: "Session Chronicle: \(session.title)",
                kicker: "COMPLETE ROUND & WAVE RECORD",
                metrics: [],
                markdown: SessionReportAssembler.buildFullChronicleMarkdown(for: session)
            )

        case .deliverable(let id):
            if let item = document.deliverables.first(where: { $0.id == id }) {
                StudioDeliverableViewer(
                    item: item,
                    searchQuery: searchQuery,
                    isInlineCompact: false,
                    scrollTargetAnchor: $scrollTargetAnchor
                )
            } else {
                Text("Select a section on the left to view.")
                    .foregroundStyle(StudioTheme.inkMuted)
            }
        }
    }

    private func scrollableMarkdownCanvas(
        title: String,
        kicker: String,
        metrics: [String],
        markdown: String
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Editorial Masthead
                    VStack(alignment: .leading, spacing: 10) {
                        Text(kicker)
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .tracking(1.1)
                            .foregroundStyle(StudioTheme.brassBright)

                        Text(title)
                            .font(.system(size: 26, weight: .bold, design: .serif))
                            .foregroundStyle(StudioTheme.inkPrimary)
                            .textSelection(.enabled)

                        if !metrics.isEmpty {
                            FlowLayout(spacing: 8, lineSpacing: 8) {
                                ForEach(metrics, id: \.self) { m in
                                    HStack(spacing: 5) {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(StudioTheme.emerald)
                                        Text(m)
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(StudioTheme.inkPrimary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(Capsule().fill(StudioTheme.emerald.opacity(0.12)))
                                }
                            }
                        }
                    }
                    .padding(.bottom, 4)

                    Divider().overlay(StudioTheme.brass.opacity(0.28))

                    StudioMarkdownDocumentView(markdown: markdown, searchQuery: searchQuery)
                }
                .padding(.horizontal, 34)
                .padding(.vertical, 26)
                .frame(maxWidth: 1060, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: scrollTargetAnchor) { _, anchor in
                guard let anchor else { return }
                withAnimation(.easeInOut(duration: 0.24)) {
                    proxy.scrollTo(anchor, anchor: .top)
                }
                scrollTargetAnchor = nil
            }
        }
    }

    private func copyActiveContent() {
        let content: String
        switch selectedSection {
        case .summary:
            content = "# \(document.title)\n\n\(document.summaryMarkdown)"
        case .fullReport:
            content = SessionReportAssembler.exportCombinedMarkdown(for: document)
        case .chronicle:
            content = SessionReportAssembler.buildFullChronicleMarkdown(for: session)
        case .deliverable(let id):
            if let item = document.deliverables.first(where: { $0.id == id }),
               let raw = try? String(contentsOfFile: item.filePath, encoding: .utf8) {
                content = raw
            } else {
                content = SessionReportAssembler.exportCombinedMarkdown(for: document)
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedNotice = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedNotice = false
        }
    }

    private func exportReportMarkdownWithSavePanel() {
        let panel = NSSavePanel()
        panel.title = "Save Formatted Council Report"
        panel.allowedContentTypes = [.plainText]
        let safeStem = document.title
            .replacingOccurrences(of: #"[^A-Za-z0-9\-_]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        panel.nameFieldStringValue = "\(safeStem.isEmpty ? "Cosign-Report" : safeStem).md"
        if panel.runModal() == .OK, let url = panel.url {
            let full = SessionReportAssembler.exportCombinedMarkdown(for: document)
            try? full.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Studio Block-Level Markdown Document Renderer (Headings, Tables, Checklists, Callouts, Code)

struct StudioMarkdownDocumentView: View {
    let markdown: String
    var searchQuery: String = ""

    private var parsedBlocks: [MarkdownBlock] {
        let all = MarkdownBlockParser.parse(markdown)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { blockMatches($0, query: q) }
    }

    var body: some View {
        let blocks = parsedBlocks
        if blocks.isEmpty {
            Text(searchQuery.isEmpty ? "No content available." : "No sections matched \"\(searchQuery)\".")
                .font(.system(size: 13.5))
                .foregroundStyle(StudioTheme.inkMuted)
                .padding(.vertical, 12)
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text, let anchorID):
            headingView(level: level, text: text)
                .id(anchorID)

        case .paragraph(let text):
            inlineMarkdownText(text, fontSize: 14, baseColor: StudioTheme.inkPrimary.opacity(0.95))
                .lineSpacing(5)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

        case .bulletList(let items):
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 9) {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(checked ? StudioTheme.emerald : StudioTheme.inkMuted)
                                .padding(.top, 2)
                        } else {
                            Image(systemName: item.indentLevel == 0 ? "diamond.fill" : "circle.fill")
                                .font(.system(size: item.indentLevel == 0 ? 6.5 : 5))
                                .foregroundStyle(item.indentLevel == 0 ? StudioTheme.brassBright : StudioTheme.sky)
                                .padding(.top, 6)
                        }

                        inlineMarkdownText(item.text, fontSize: 13.8, baseColor: StudioTheme.inkPrimary.opacity(0.94))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indentLevel) * 18)
                }
            }

        case .numberedList(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 10) {
                        Text("\(item.number).")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(StudioTheme.brassBright)
                            .frame(minWidth: 22, alignment: .trailing)
                            .padding(.top, 1.5)

                        inlineMarkdownText(item.text, fontSize: 13.8, baseColor: StudioTheme.inkPrimary.opacity(0.94))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indentLevel) * 18)
                }
            }

        case .table(let headers, let alignments, let rows):
            StudioMarkdownPipeTableView(headers: headers, alignments: alignments, rows: rows)

        case .callout(let kind, let title, let bodyText):
            StudioMarkdownCalloutView(kind: kind, title: title, bodyText: bodyText)

        case .codeBlock(let language, let code):
            StudioCodeSnippetBlockView(language: language, code: code)

        case .divider:
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.16), Color.white.opacity(0.05), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String) -> some View {
        switch level {
        case 1:
            VStack(alignment: .leading, spacing: 6) {
                inlineMarkdownText(text, fontSize: 21, weight: .bold, design: .serif, baseColor: StudioTheme.inkPrimary)
                    .textSelection(.enabled)
                Rectangle()
                    .fill(StudioTheme.brass.opacity(0.35))
                    .frame(height: 1)
            }
            .padding(.top, 8)
        case 2:
            HStack(alignment: .center, spacing: 9) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(StudioTheme.brassBright)
                    .frame(width: 3.5, height: 18)
                inlineMarkdownText(text, fontSize: 17.5, weight: .bold, design: .serif, baseColor: StudioTheme.inkPrimary)
                    .textSelection(.enabled)
            }
            .padding(.top, 8)
        case 3:
            inlineMarkdownText(text, fontSize: 14.5, weight: .bold, baseColor: StudioTheme.emerald)
                .textSelection(.enabled)
                .padding(.top, 4)
        default:
            Text(MarkdownBlockParser.stripInlineMarkdown(text).uppercased())
                .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                .tracking(0.8)
                .foregroundStyle(StudioTheme.brassBright)
                .textSelection(.enabled)
                .padding(.top, 2)
        }
    }

    private func blockMatches(_ block: MarkdownBlock, query: String) -> Bool {
        switch block {
        case .heading(_, let t, _): return t.lowercased().contains(query)
        case .paragraph(let t): return t.lowercased().contains(query)
        case .bulletList(let items): return items.contains { $0.text.lowercased().contains(query) }
        case .numberedList(let items): return items.contains { $0.text.lowercased().contains(query) }
        case .table(let headers, _, let rows):
            if headers.contains(where: { $0.lowercased().contains(query) }) { return true }
            return rows.contains { r in r.contains { $0.lowercased().contains(query) } }
        case .callout(_, let title, let body):
            return (title?.lowercased().contains(query) == true) || body.lowercased().contains(query)
        case .codeBlock(let lang, let code):
            return lang.lowercased().contains(query) || code.lowercased().contains(query)
        case .divider:
            return false
        }
    }
}

func inlineMarkdownText(
    _ raw: String,
    fontSize: CGFloat = 14,
    weight: Font.Weight = .regular,
    design: Font.Design = .default,
    baseColor: Color = StudioTheme.inkPrimary
) -> Text {
    if var attr = try? AttributedString(
        markdown: raw,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
        for run in attr.runs {
            let range = run.range
            if run.inlinePresentationIntent?.contains(.code) == true {
                attr[range].font = .system(size: max(11.5, fontSize - 1.2), weight: .medium, design: .monospaced)
                attr[range].foregroundColor = StudioTheme.sky
            }
        }
        return Text(attr)
            .font(.system(size: fontSize, weight: weight, design: design))
            .foregroundStyle(baseColor)
    }
    return Text(raw)
        .font(.system(size: fontSize, weight: weight, design: design))
        .foregroundStyle(baseColor)
}

private struct StudioMarkdownPipeTableView: View {
    let headers: [String]
    let alignments: [MarkdownColumnAlignment]
    let rows: [[String]]

    private var columnMaxChars: [Int] {
        headers.indices.map { colIdx in
            let headerLen = MarkdownBlockParser.stripInlineMarkdown(headers[colIdx]).count
            let sampleMax = rows.prefix(60).map { row -> Int in
                guard colIdx < row.count else { return 0 }
                return MarkdownBlockParser.stripInlineMarkdown(row[colIdx]).count
            }.max() ?? 0
            return max(headerLen, sampleMax)
        }
    }

    private var columnWidths: [CGFloat] {
        columnMaxChars.map { maxChars in
            let estimated = CGFloat(maxChars) * 7.2 + 24
            return min(max(estimated, 88), 340)
        }
    }

    var body: some View {
        let maxChars = columnMaxChars
        if headers.count <= 6 {
            // Responsive fluid Grid for 1..6 columns: wraps prose naturally and never clips the right column!
            let hasFlexColumn = maxChars.contains { $0 > 24 }
            let fixedColWidths: [CGFloat] = maxChars.map { chars in
                min(max(CGFloat(chars) * 7.6 + 8, 64), 190)
            }
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(headers.indices, id: \.self) { colIdx in
                        let isFlex = hasFlexColumn ? (maxChars[colIdx] > 24) : (colIdx == headers.count - 1)
                        let colW = fixedColWidths[colIdx]
                        inlineMarkdownText(
                            headers[colIdx],
                            fontSize: 12,
                            weight: .bold,
                            baseColor: StudioTheme.brassBright
                        )
                        .lineLimit(1)
                        .frame(
                            minWidth: isFlex ? 120 : colW,
                            maxWidth: isFlex ? .infinity : colW,
                            maxHeight: .infinity,
                            alignment: frameAlignment(for: colIdx)
                        )
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(StudioTheme.cardElevated)
                    }
                }

                Divider()
                    .overlay(StudioTheme.brass.opacity(0.28))
                    .gridCellUnsizedAxes(.horizontal)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    let rowBg = rowIdx.isMultiple(of: 2) ? Color.white.opacity(0.015) : Color.white.opacity(0.04)
                    GridRow {
                        ForEach(headers.indices, id: \.self) { colIdx in
                            let val = colIdx < row.count ? row[colIdx] : ""
                            let isFlex = hasFlexColumn ? (maxChars[colIdx] > 24) : (colIdx == headers.count - 1)
                            let colW = fixedColWidths[colIdx]
                            inlineMarkdownText(
                                val,
                                fontSize: 12.8,
                                baseColor: StudioTheme.inkPrimary.opacity(0.92)
                            )
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(
                                minWidth: isFlex ? 120 : colW,
                                maxWidth: isFlex ? .infinity : colW,
                                maxHeight: .infinity,
                                alignment: topFrameAlignment(for: colIdx)
                            )
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8.5)
                            .background(rowBg)
                        }
                    }

                    if rowIdx + 1 < rows.count {
                        Divider()
                            .overlay(Color.white.opacity(0.06))
                            .gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
            )
        } else {
            let widths = columnWidths
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 0) {
                        ForEach(headers.indices, id: \.self) { colIdx in
                            inlineMarkdownText(
                                headers[colIdx],
                                fontSize: 12,
                                weight: .bold,
                                baseColor: StudioTheme.brassBright
                            )
                            .frame(width: widths[colIdx], alignment: frameAlignment(for: colIdx))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                        }
                    }
                    .background(StudioTheme.cardElevated)

                    Divider().overlay(StudioTheme.brass.opacity(0.28))

                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(headers.indices, id: \.self) { colIdx in
                                let val = colIdx < row.count ? row[colIdx] : ""
                                inlineMarkdownText(
                                    val,
                                    fontSize: 12.8,
                                    baseColor: StudioTheme.inkPrimary.opacity(0.92)
                                )
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(width: widths[colIdx], alignment: topFrameAlignment(for: colIdx))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8.5)
                            }
                        }
                        .background(rowIdx.isMultiple(of: 2) ? Color.white.opacity(0.015) : Color.white.opacity(0.04))

                        if rowIdx + 1 < rows.count {
                            Divider().overlay(Color.white.opacity(0.06))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                )
            }
        }
    }

    private func frameAlignment(for colIdx: Int) -> Alignment {
        guard colIdx < alignments.count else { return .leading }
        switch alignments[colIdx] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func topFrameAlignment(for colIdx: Int) -> Alignment {
        guard colIdx < alignments.count else { return .topLeading }
        switch alignments[colIdx] {
        case .leading: return .topLeading
        case .center: return .top
        case .trailing: return .topTrailing
        }
    }
}

private struct StudioMarkdownCalloutView: View {
    let kind: MarkdownCalloutKind
    let title: String?
    let bodyText: String

    private var tint: Color {
        switch kind {
        case .quote: return StudioTheme.brassBright
        case .note: return StudioTheme.sky
        case .tip: return StudioTheme.emerald
        case .important: return StudioTheme.brassBright
        case .warning: return StudioTheme.brass
        case .caution: return StudioTheme.crimson
        }
    }

    private var icon: String {
        switch kind {
        case .quote: return "quote.opening"
        case .note: return "info.circle.fill"
        case .tip: return "lightbulb.fill"
        case .important: return "star.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .caution: return "flame.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(tint)
                .frame(width: 3.5)

            VStack(alignment: .leading, spacing: 5) {
                if let title, !title.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: icon)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(tint)
                        Text(title.uppercased())
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(tint)
                    }
                }
                if !bodyText.isEmpty {
                    inlineMarkdownText(bodyText, fontSize: 13.8, baseColor: StudioTheme.inkPrimary.opacity(0.94))
                        .lineSpacing(4.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tint.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(tint.opacity(0.26), lineWidth: 1)
                )
        )
    }
}

private struct StudioCodeSnippetBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "CODE" : language.uppercased())
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(StudioTheme.inkMuted)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(copied ? StudioTheme.emerald : StudioTheme.inkSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.04))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.2, design: .monospaced))
                    .lineSpacing(3.5)
                    .foregroundStyle(StudioTheme.inkPrimary)
                    .textSelection(.enabled)
                    .padding(13)
            }
        }
        .background(Color.black.opacity(0.38))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
        )
    }
}

// MARK: - Universal Native Deliverable Viewer (Markdown, CSV/TSV Tables, JSON, PDF, DOCX/RTF/HTML, Code)

struct StudioDeliverableViewer: View {
    let item: WorkspaceDeliverableItem
    var searchQuery: String = ""
    var isInlineCompact: Bool = false
    var scrollTargetAnchor: Binding<String?>? = nil

    var body: some View {
        switch item.kind {
        case .markdown:
            StudioMarkdownFileViewer(
                item: item,
                searchQuery: searchQuery,
                isInlineCompact: isInlineCompact,
                scrollTargetAnchor: scrollTargetAnchor
            )
        case .csv:
            StudioSpreadsheetTableView(item: item, delimiter: ",", externalSearch: searchQuery, isInlineCompact: isInlineCompact)
        case .tsv:
            StudioSpreadsheetTableView(item: item, delimiter: "\t", externalSearch: searchQuery, isInlineCompact: isInlineCompact)
        case .json:
            StudioJSONDocumentView(item: item, externalSearch: searchQuery, isInlineCompact: isInlineCompact)
        case .pdf:
            StudioNativePDFView(filePath: item.filePath)
                .frame(minHeight: isInlineCompact ? 540 : 640, maxHeight: .infinity)
        case .richDocument:
            StudioRichAttributedDocView(filePath: item.filePath)
                .frame(minHeight: isInlineCompact ? 480 : 600, maxHeight: .infinity)
        case .codeOrText:
            StudioCodeFileViewer(item: item, externalSearch: searchQuery, isInlineCompact: isInlineCompact)
        }
    }
}

private struct StudioMarkdownFileViewer: View {
    let item: WorkspaceDeliverableItem
    let searchQuery: String
    let isInlineCompact: Bool
    var scrollTargetAnchor: Binding<String?>?

    @State private var loadedMarkdown: String = ""

    var body: some View {
        Group {
            if isInlineCompact {
                StudioMarkdownDocumentView(markdown: loadedMarkdown, searchQuery: searchQuery)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            StudioMarkdownDocumentView(markdown: loadedMarkdown, searchQuery: searchQuery)
                        }
                        .padding(.horizontal, 34)
                        .padding(.vertical, 24)
                        .frame(maxWidth: 1060, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: scrollTargetAnchor?.wrappedValue) { _, target in
                        guard let target else { return }
                        withAnimation(.easeInOut(duration: 0.24)) {
                            proxy.scrollTo(target, anchor: .top)
                        }
                        scrollTargetAnchor?.wrappedValue = nil
                    }
                }
            }
        }
        .onAppear(perform: loadFile)
        .onChange(of: item.filePath) { _, _ in loadFile() }
    }

    private func loadFile() {
        loadedMarkdown = DeliverableScanner.readPrefixString(
            atPath: item.filePath,
            maxBytes: 450_000,
            maxChars: 320_000
        ) ?? "_Unable to read Markdown file at `\(item.filePath)`._"
    }
}

// MARK: - Native In-App Spreadsheet / CSV & TSV Viewer (Zero Excel Required)

struct StudioSpreadsheetTableView: View {
    let item: WorkspaceDeliverableItem
    let delimiter: Character
    var externalSearch: String = ""
    var isInlineCompact: Bool = false

    @State private var parsed: ParsedTabularDocument = ParsedTabularDocument(headers: [], rows: [], totalRowCount: 0)
    @State private var localFilter: String = ""
    @State private var sortColumnIndex: Int?
    @State private var sortAscending: Bool = true
    @State private var currentPage: Int = 0
    @State private var selectedRowIndex: Int?

    private let pageSize: Int = 100

    private var activeQuery: String {
        let ext = externalSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let loc = localFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return loc.isEmpty ? ext : loc
    }

    private var filteredAndSortedRows: [(originalNumber: Int, cells: [String])] {
        let q = activeQuery.lowercased()
        var numbered = parsed.rows.enumerated().map { ($0.offset + 1, $0.element) }
        if !q.isEmpty {
            numbered = numbered.filter { pair in
                pair.1.contains { $0.lowercased().contains(q) }
            }
        }
        if let col = sortColumnIndex, col < parsed.headers.count {
            numbered.sort { a, b in
                let va = col < a.1.count ? a.1[col] : ""
                let vb = col < b.1.count ? b.1[col] : ""
                let cmp = va.localizedStandardCompare(vb)
                return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
        }
        return numbered
    }

    private func resolvedSpreadsheetWidths(for availableWidth: CGFloat) -> [CGFloat] {
        guard !parsed.headers.isEmpty else { return [] }
        let rawWeights: [CGFloat] = parsed.headers.indices.map { colIdx in
            let headerLen = parsed.headers[colIdx].count
            let sampleMax = parsed.rows.prefix(80).map { colIdx < $0.count ? $0[colIdx].count : 0 }.max() ?? 0
            let chars = max(headerLen, min(sampleMax, 56))
            return min(max(CGFloat(chars) * 7.2 + 16, 76), 340)
        }
        let indexColOuterWidth: CGFloat = 60 // 44 + 16 padding
        let perColHorizontalPad: CGFloat = 20
        let totalPad = indexColOuterWidth + CGFloat(parsed.headers.count) * perColHorizontalPad
        let usable = max(240, availableWidth - totalPad - 4)
        let rawSum = rawWeights.reduce(0, +)

        // If 1..7 columns fit comfortably (or slightly wider), scale proportionally to fit viewport with zero clipping!
        if parsed.headers.count <= 7 && rawSum > 0 {
            return rawWeights.map { w in
                max(64, floor((w / rawSum) * usable))
            }
        }
        if rawSum < usable && rawSum > 0 {
            return rawWeights.map { w in
                floor((w / rawSum) * usable)
            }
        }
        return rawWeights
    }

    var body: some View {
        let matching = filteredAndSortedRows
        let pageCount = max(1, (matching.count + pageSize - 1) / pageSize)
        let safePage = min(max(0, currentPage), pageCount - 1)
        let startIdx = safePage * pageSize
        let endIdx = min(matching.count, startIdx + pageSize)
        let pageSlice = startIdx < endIdx ? Array(matching[startIdx..<endIdx]) : []

        VStack(alignment: .leading, spacing: 12) {
            // Spreadsheet Controls Header
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "tablecells.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(StudioTheme.emerald)
                    Text(activeQuery.isEmpty
                         ? "\(parsed.totalRowCount) rows · \(parsed.headers.count) columns"
                         : "\(matching.count) of \(parsed.totalRowCount) rows match · \(parsed.headers.count) columns")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(StudioTheme.inkPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(StudioTheme.emerald.opacity(0.12)))

                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(StudioTheme.inkMuted)
                    TextField("Filter rows across all columns…", text: $localFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(StudioTheme.inkPrimary)
                        .frame(minWidth: 160, maxWidth: 260)
                    if !localFilter.isEmpty {
                        Button {
                            localFilter = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(StudioTheme.inkMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                )

                Spacer()

                if pageCount > 1 {
                    HStack(spacing: 8) {
                        Button {
                            currentPage = max(0, safePage - 1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .buttonStyle(StudioPillButtonStyle())
                        .disabled(safePage == 0)

                        Text("Page \(safePage + 1) / \(pageCount)")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(StudioTheme.inkSecondary)

                        Button {
                            currentPage = min(pageCount - 1, safePage + 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .buttonStyle(StudioPillButtonStyle())
                        .disabled(safePage + 1 >= pageCount)
                    }
                }
            }

            // 2D Scrollable Data Grid (Auto-fits 1..7 column CSVs cleanly; scrolls horizontally for wide 8..30+ column CSVs)
            GeometryReader { tableGeo in
                let widths = resolvedSpreadsheetWidths(for: tableGeo.size.width)
                ScrollView(parsed.headers.count > 7 ? [.horizontal, .vertical] : [.vertical], showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Column Headers (Click to Sort)
                        HStack(spacing: 0) {
                            Text("#")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(StudioTheme.inkMuted)
                                .frame(width: 44, alignment: .trailing)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 9)

                            ForEach(parsed.headers.indices, id: \.self) { colIdx in
                                Button {
                                    if sortColumnIndex == colIdx {
                                        sortAscending.toggle()
                                    } else {
                                        sortColumnIndex = colIdx
                                        sortAscending = true
                                    }
                                    currentPage = 0
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(parsed.headers[colIdx])
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundStyle(StudioTheme.brassBright)
                                            .lineLimit(1)
                                        if sortColumnIndex == colIdx {
                                            Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(StudioTheme.emerald)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .frame(width: widths[colIdx], alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 9)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(StudioTheme.cardElevated)

                        Divider().overlay(StudioTheme.brass.opacity(0.28))

                        ForEach(Array(pageSlice.enumerated()), id: \.element.originalNumber) { idx, rowPair in
                            let isSelected = selectedRowIndex == rowPair.originalNumber
                            Button {
                                selectedRowIndex = isSelected ? nil : rowPair.originalNumber
                            } label: {
                                HStack(alignment: .top, spacing: 0) {
                                    Text("\(rowPair.originalNumber)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(StudioTheme.inkMuted)
                                        .frame(width: 44, alignment: .trailing)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 7.5)

                                    ForEach(parsed.headers.indices, id: \.self) { colIdx in
                                        let val = colIdx < rowPair.cells.count ? rowPair.cells[colIdx] : ""
                                        Text(val)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(StudioTheme.inkPrimary.opacity(0.92))
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                            .frame(width: widths[colIdx], alignment: .topLeading)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7.5)
                                    }
                                }
                                .background(
                                    isSelected
                                        ? StudioTheme.emerald.opacity(0.16)
                                        : (idx.isMultiple(of: 2) ? Color.white.opacity(0.015) : Color.white.opacity(0.038))
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().overlay(Color.white.opacity(0.05))
                        }
                    }
                }
            }
            .frame(minHeight: isInlineCompact ? 340 : 420, maxHeight: isInlineCompact ? 520 : .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )

            // Selected Row Full-Field Inspector Drawer (Great for wide 24-column CSVs with long notes!)
            if let selRow = selectedRowIndex,
               let rowMatch = parsed.rows.indices.contains(selRow - 1) ? parsed.rows[selRow - 1] : nil {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("ROW #\(selRow) FULL FIELD DETAILS")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .tracking(0.85)
                            .foregroundStyle(StudioTheme.emerald)
                        Spacer()
                        Button("Close Row Detail") {
                            selectedRowIndex = nil
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(StudioTheme.inkMuted)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], alignment: .leading, spacing: 8) {
                        ForEach(parsed.headers.indices, id: \.self) { cIdx in
                            let val = cIdx < rowMatch.count ? rowMatch[cIdx] : ""
                            if !val.isEmpty {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(parsed.headers[cIdx])
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(StudioTheme.brassBright)
                                    Text(val)
                                        .font(.system(size: 12))
                                        .foregroundStyle(StudioTheme.inkPrimary)
                                        .textSelection(.enabled)
                                }
                                .padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                            }
                        }
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(StudioTheme.cardSurface)
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(StudioTheme.emerald.opacity(0.32), lineWidth: 1))
                )
            }
        }
        .padding(isInlineCompact ? 0 : 20)
        .onAppear(perform: loadSpreadsheet)
        .onChange(of: item.filePath) { _, _ in loadSpreadsheet() }
        .onChange(of: activeQuery) { _, _ in currentPage = 0 }
    }

    private func loadSpreadsheet() {
        selectedRowIndex = nil
        currentPage = 0
        guard let handle = FileHandle(forReadingAtPath: item.filePath) else { return }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4_000_000) else { return }
        let raw = String(decoding: data, as: UTF8.self)
        parsed = CSVTableParser.parse(raw, delimiter: delimiter, maxRows: 8_000)
    }
}

// MARK: - Native Structured JSON Ledger & Table Viewer

private struct StudioJSONDocumentView: View {
    let item: WorkspaceDeliverableItem
    var externalSearch: String = ""
    var isInlineCompact: Bool = false

    @State private var scalarPairs: [(key: String, value: String)] = []
    @State private var arraySections: [(name: String, headers: [String], rows: [[String]])] = []
    @State private var selectedArrayName: String = ""
    @State private var showRawJSON: Bool = false
    @State private var prettyJSONPreview: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if !arraySections.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(arraySections, id: \.name) { sec in
                            let active = !showRawJSON && selectedArrayName == sec.name
                            Button {
                                showRawJSON = false
                                selectedArrayName = sec.name
                            } label: {
                                Text("\(sec.name) (\(sec.rows.count))")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(active ? Color(hex: "#090B10") : StudioTheme.inkSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5.5)
                                    .background(Capsule().fill(active ? StudioTheme.sky : Color.white.opacity(0.05)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer()

                if !arraySections.isEmpty {
                    Button {
                        showRawJSON.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: showRawJSON ? "tablecells" : "curlybraces")
                                .font(.system(size: 10.5))
                            Text(showRawJSON ? "Structured Table View" : "Raw JSON")
                        }
                    }
                    .buttonStyle(StudioPillButtonStyle(tint: StudioTheme.sky, active: showRawJSON))
                }
            }

            if !scalarPairs.isEmpty && !showRawJSON {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(scalarPairs, id: \.key) { pair in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pair.key)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(StudioTheme.sky)
                            Text(pair.value)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(StudioTheme.inkPrimary)
                                .lineLimit(2)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.04)))
                    }
                }
            }

            if !showRawJSON,
               let activeSec = arraySections.first(where: { $0.name == selectedArrayName }) ?? arraySections.first {
                let q = externalSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let filteredRows = q.isEmpty
                    ? activeSec.rows
                    : activeSec.rows.filter { row in row.contains { $0.lowercased().contains(q) } }

                StudioMarkdownPipeTableView(
                    headers: activeSec.headers,
                    alignments: Array(repeating: .leading, count: activeSec.headers.count),
                    rows: Array(filteredRows.prefix(250))
                )
            } else {
                ScrollView {
                    Text(prettyJSONPreview)
                        .font(.system(size: 12, design: .monospaced))
                        .lineSpacing(3)
                        .foregroundStyle(StudioTheme.inkPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
                .frame(minHeight: isInlineCompact ? 320 : 480)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.black.opacity(0.35)))
            }
        }
        .padding(isInlineCompact ? 0 : 20)
        .onAppear(perform: loadJSON)
        .onChange(of: item.filePath) { _, _ in loadJSON() }
    }

    private func loadJSON() {
        scalarPairs = []
        arraySections = []
        guard let handle = FileHandle(forReadingAtPath: item.filePath) else { return }
        defer { try? handle.close() }
        let fileSize = item.fileSizeBytes ?? 0
        // Avoid parsing huge >4 MB lockfile graphs as full DOM; show clean prefix instead
        if fileSize > 4_000_000 {
            let prefix = (try? handle.read(upToCount: 48_000)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            prettyJSONPreview = "// Large JSON dataset (\(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))) — showing preview:\n\n" + prefix
            showRawJSON = true
            return
        }

        guard let data = try? handle.read(upToCount: 4_000_000) else { return }
        prettyJSONPreview = String(decoding: data.prefix(64_000), as: UTF8.self)
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            showRawJSON = true
            return
        }

        if let arr = obj as? [[String: Any]], let table = extractTable(name: item.title, from: arr) {
            arraySections = [table]
            selectedArrayName = table.name
            showRawJSON = false
        } else if let dict = obj as? [String: Any] {
            for key in dict.keys.sorted() {
                let val = dict[key]!
                if let arr = val as? [[String: Any]], let table = extractTable(name: key, from: arr) {
                    arraySections.append(table)
                } else if let str = scalarDisplay(val) {
                    scalarPairs.append((key, str))
                }
            }
            selectedArrayName = arraySections.first?.name ?? ""
            showRawJSON = arraySections.isEmpty
        } else {
            showRawJSON = true
        }
    }

    private func scalarDisplay(_ val: Any) -> String? {
        if let s = val as? String { return s }
        if let b = val as? Bool { return b ? "true" : "false" }
        if let n = val as? NSNumber { return n.stringValue }
        if let arr = val as? [String], arr.count <= 6 { return arr.joined(separator: ", ") }
        return nil
    }

    private func extractTable(name: String, from objects: [[String: Any]]) -> (name: String, headers: [String], rows: [[String]])? {
        guard !objects.isEmpty else { return nil }
        var orderedKeys: [String] = []
        for obj in objects.prefix(25) {
            for k in obj.keys.sorted() where !orderedKeys.contains(k) {
                orderedKeys.append(k)
            }
        }
        let cols = Array(orderedKeys.prefix(12))
        guard !cols.isEmpty else { return nil }
        let rows: [[String]] = objects.map { dict in
            cols.map { key in
                guard let raw = dict[key] else { return "" }
                if let s = scalarDisplay(raw) { return s }
                if let subArr = raw as? [Any] { return "[\(subArr.count) items]" }
                if let subData = try? JSONSerialization.data(withJSONObject: raw),
                   let subStr = String(data: subData, encoding: .utf8) {
                    return String(subStr.prefix(160))
                }
                return "\(raw)"
            }
        }
        return (name, cols, rows)
    }
}

// MARK: - Native In-App PDF & Rich Document (DOCX / RTF / HTML) & Source Code Viewers

private struct StudioNativePDFView: NSViewRepresentable {
    let filePath: String

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = NSColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0)
        pdfView.document = PDFDocument(url: URL(fileURLWithPath: filePath))
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        let url = URL(fileURLWithPath: filePath)
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}

private struct StudioRichAttributedDocView: NSViewRepresentable {
    let filePath: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(red: 0.06, green: 0.08, blue: 0.12, alpha: 1.0)
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = NSSize(width: 24, height: 20)
            loadInto(textView)
        }
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        if let textView = nsView.documentView as? NSTextView {
            loadInto(textView)
        }
    }

    private func loadInto(_ textView: NSTextView) {
        let url = URL(fileURLWithPath: filePath)
        if let loaded = try? NSMutableAttributedString(url: url, options: [:], documentAttributes: nil) {
            let fullRange = NSRange(location: 0, length: loaded.length)
            loaded.addAttribute(
                .foregroundColor,
                value: NSColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1.0),
                range: fullRange
            )
            textView.textStorage?.setAttributedString(loaded)
        } else if let plain = try? String(contentsOf: url, encoding: .utf8) {
            textView.string = plain
            textView.textColor = NSColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1.0)
        }
    }
}

private struct StudioCodeFileViewer: View {
    let item: WorkspaceDeliverableItem
    var externalSearch: String = ""
    var isInlineCompact: Bool = false

    @State private var text: String = ""

    private var displayedText: String {
        let q = externalSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return text }
        let matching = text.components(separatedBy: "\n").enumerated().filter { $0.element.lowercased().contains(q) }
        if matching.isEmpty { return "// No lines matched \"\(externalSearch)\"." }
        return matching.map { "L\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            Text(displayedText)
                .font(.system(size: 12.2, design: .monospaced))
                .lineSpacing(3.5)
                .foregroundStyle(StudioTheme.inkPrimary)
                .textSelection(.enabled)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: isInlineCompact ? 300 : 480)
        .background(Color.black.opacity(0.32))
        .onAppear(perform: loadText)
        .onChange(of: item.filePath) { _, _ in loadText() }
    }

    private func loadText() {
        text = DeliverableScanner.readPrefixString(atPath: item.filePath, maxBytes: 250_000, maxChars: 180_000) ?? ""
    }
}
