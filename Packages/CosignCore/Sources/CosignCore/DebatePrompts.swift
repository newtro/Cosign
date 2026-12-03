import Foundation

public enum JSONExtractor {
    private static let knownTopLevelKeys: [String] = [
        "session_title", "needs_interview", "spoken_intro", "questions",
        "stance", "target_persona", "spoken_take", "direct_question_for_peer",
        "supporting_notes", "thought_process", "key_points", "tools_used",
        "headline", "spoken_verdict", "recommendation", "action_steps",
        "key_tradeoffs", "cosigned_by", "dissents", "should_auto_execute",
        "execution_assignments", "verification_passed", "issues_found",
        "files_summary", "how_to_run", "consensus_reached",
        "completeness_percent", "is_complete", "missing_items",
        "accepted_blockers", "unresolvable_reasons", "wave",
        "needs_extra_round", "spoken_summary", "team_rationale",
        "selected_personas", "created_personas", "summon_persona",
        "stop_and_wrap_up", "report_title", "spoken_announcement",
        "highlight_metrics", "summary_markdown", "full_document_markdown"
    ]

    /// Extracts the outermost JSON object `{ ... }` from an LLM response even if wrapped in markdown fences,
    /// containing unescaped interior quotes inside markdown values, or partially truncated.
    public static func parseObject(_ raw: String) -> [String: Any]? {
        let unwrapped = unwrapOuterMarkdownFence(raw.trimmingCharacters(in: .whitespacesAndNewlines))

        // Tier 1: Fast strict parse
        if let strict = parseStrictJSONObject(unwrapped) {
            return strict
        }

        // Isolate outermost `{ ... }` slice
        let candidateSlice: String
        if let firstBrace = unwrapped.firstIndex(of: "{") {
            if let lastBrace = unwrapped.lastIndex(of: "}"), firstBrace <= lastBrace {
                candidateSlice = String(unwrapped[firstBrace...lastBrace])
            } else {
                candidateSlice = String(unwrapped[firstBrace...])
            }
        } else {
            return nil
        }

        if let strictSlice = parseStrictJSONObject(candidateSlice) {
            return strictSlice
        }

        // Tier 2: State-machine repair for unescaped interior quotes (e.g. `"Run the world"` inside markdown) & literal newlines
        let repaired = repairUnescapedQuotesAndNewlines(candidateSlice)
        if let parsedRepaired = parseStrictJSONObject(repaired) {
            return parsedRepaired
        }

        // Tier 3: Field-by-field anchor extraction fallback (handles truncated JSON or severe syntax quirks)
        let fallback = extractKnownFieldsFallback(candidateSlice)
        return fallback.isEmpty ? nil : fallback
    }

    private static func unwrapOuterMarkdownFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        guard let firstNewline = text.firstIndex(of: "\n") else { return text }
        var body = String(text[text.index(after: firstNewline)...])
        if let closingFence = body.range(of: "```", options: .backwards) {
            let trailing = body[closingFence.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            if trailing.isEmpty {
                body = String(body[..<closingFence.lowerBound])
            }
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseStrictJSONObject(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private enum ContainerKind {
        case objectExpectingKey
        case objectExpectingColon
        case objectExpectingValue
        case arrayExpectingValue
    }

    /// Repairs unescaped `"` characters and raw control newlines inside JSON string values using structural lookahead.
    public static func repairUnescapedQuotesAndNewlines(_ input: String) -> String {
        let chars = Array(input)
        let count = chars.count
        var out: [Character] = []
        out.reserveCapacity(count + 64)

        var stack: [ContainerKind] = []
        var inString = false
        var stringIsKey = false
        var escaped = false
        var i = 0

        func nextNonWhitespaceIndex(from start: Int) -> Int? {
            var idx = start
            while idx < count {
                let c = chars[idx]
                if c != " " && c != "\t" && c != "\r" && c != "\n" {
                    return idx
                }
                idx += 1
            }
            return nil
        }

        while i < count {
            let ch = chars[i]

            if inString {
                if escaped {
                    out.append(ch)
                    escaped = false
                    i += 1
                    continue
                }
                if ch == "\\" {
                    out.append(ch)
                    escaped = true
                    i += 1
                    continue
                }
                if ch == "\n" {
                    out.append("\\")
                    out.append("n")
                    i += 1
                    continue
                }
                if ch == "\r" {
                    i += 1
                    continue
                }
                if ch == "\t" {
                    out.append("\\")
                    out.append("t")
                    i += 1
                    continue
                }
                if ch == "\"" {
                    let isClosingQuote: Bool
                    if let nextIdx = nextNonWhitespaceIndex(from: i + 1) {
                        let nextCh = chars[nextIdx]
                        if stringIsKey {
                            isClosingQuote = (nextCh == ":")
                        } else if stack.last == .arrayExpectingValue {
                            if nextCh == "]" {
                                isClosingQuote = true
                            } else if nextCh == "," {
                                if let afterCommaIdx = nextNonWhitespaceIndex(from: nextIdx + 1) {
                                    let ac = chars[afterCommaIdx]
                                    isClosingQuote = (ac == "\"" || ac == "{" || ac == "[" || ac == "]" || ac == "t" || ac == "f" || ac == "n" || ac == "-" || ac.isNumber)
                                } else {
                                    isClosingQuote = true
                                }
                            } else {
                                isClosingQuote = false
                            }
                        } else {
                            // Inside an object string value: valid closers are `}` or `,` followed by `"next_key"` (or `}`)
                            if nextCh == "}" {
                                isClosingQuote = true
                            } else if nextCh == "," {
                                if let afterCommaIdx = nextNonWhitespaceIndex(from: nextIdx + 1) {
                                    let ac = chars[afterCommaIdx]
                                    isClosingQuote = (ac == "\"" || ac == "}")
                                } else {
                                    isClosingQuote = true
                                }
                            } else {
                                isClosingQuote = false
                            }
                        }
                    } else {
                        isClosingQuote = true
                    }

                    if isClosingQuote {
                        out.append("\"")
                        inString = false
                        if stringIsKey, !stack.isEmpty {
                            stack[stack.count - 1] = .objectExpectingColon
                        }
                    } else {
                        out.append("\\")
                        out.append("\"")
                    }
                    i += 1
                    continue
                }

                out.append(ch)
                i += 1
                continue
            }

            // Outside string
            switch ch {
            case "{":
                stack.append(.objectExpectingKey)
                out.append(ch)
            case "}":
                if !stack.isEmpty { stack.removeLast() }
                out.append(ch)
            case "[":
                stack.append(.arrayExpectingValue)
                out.append(ch)
            case "]":
                if !stack.isEmpty { stack.removeLast() }
                out.append(ch)
            case ":":
                if stack.last == .objectExpectingColon {
                    stack[stack.count - 1] = .objectExpectingValue
                }
                out.append(ch)
            case ",":
                if stack.last == .objectExpectingValue {
                    stack[stack.count - 1] = .objectExpectingKey
                }
                out.append(ch)
            case "\"":
                inString = true
                stringIsKey = (stack.last == .objectExpectingKey)
                out.append(ch)
            default:
                out.append(ch)
            }
            i += 1
        }

        return String(out)
    }

    private static func extractKnownFieldsFallback(_ text: String) -> [String: Any] {
        let ns = text as NSString
        var keyPositions: [(key: String, keyStart: Int, valueStart: Int)] = []

        for key in knownTopLevelKeys {
            let pattern = "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s*:\\s*"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                keyPositions.append((key: key, keyStart: match.range.location, valueStart: match.range.location + match.range.length))
            }
        }

        keyPositions.sort { $0.keyStart < $1.keyStart }
        guard !keyPositions.isEmpty else { return [:] }

        var result: [String: Any] = [:]
        for (idx, item) in keyPositions.enumerated() {
            let endLimit = (idx + 1 < keyPositions.count) ? keyPositions[idx + 1].keyStart : ns.length
            guard item.valueStart < endLimit else { continue }
            var rawVal = ns.substring(with: NSRange(location: item.valueStart, length: endLimit - item.valueStart))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Strip trailing `,` or closing `}` at object boundary
            while rawVal.hasSuffix(",") || rawVal.hasSuffix("}") {
                rawVal.removeLast()
                rawVal = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            if rawVal.hasPrefix("\"") {
                rawVal.removeFirst()
                if rawVal.hasSuffix("\"") {
                    rawVal.removeLast()
                }
                result[item.key] = unescapeJSONString(rawVal)
            } else if rawVal == "true" || rawVal == "false" {
                result[item.key] = (rawVal == "true")
            } else if rawVal.hasPrefix("["),
                      let arrData = rawVal.data(using: .utf8),
                      let arr = try? JSONSerialization.jsonObject(with: arrData) {
                result[item.key] = arr
            }
        }
        return result
    }

    public static func unescapeJSONString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\r", with: "")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }
}

public enum SpokenTextSanitizer {
    /// Guarantees raw JSON keys (like `"stance"` or `"spoken_take"`) are NEVER shown in a spoken bubble or read aloud by TTS.
    public static func clean(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let looksLikeJSON = trimmed.hasPrefix("{")
            || trimmed.hasPrefix("```")
            || trimmed.contains("\"spoken_take\"")
            || trimmed.contains("\"spoken_verdict\"")
            || trimmed.contains("\"spoken_intro\"")
            || trimmed.contains("\"spoken_announcement\"")

        if looksLikeJSON {
            if let parsed = JSONExtractor.parseObject(trimmed) {
                for key in ["spoken_take", "spoken_verdict", "spoken_announcement", "spoken_intro", "headline", "report_title", "recommendation"] {
                    if let val = (parsed[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !val.isEmpty,
                       !val.hasPrefix("{") {
                        return val
                    }
                }
            }

            // Regex emergency extraction if string was mid-stream or truncated before closing quote
            let patterns = [
                #""spoken_(?:take|verdict|intro|announcement)"\s*:\s*"((?:\\.|[^"\\])*)"#,
                #""(?:headline|report_title)"\s*:\s*"((?:\\.|[^"\\])*)"#
            ]
            let ns = trimmed as NSString
            for pat in patterns {
                if let re = try? NSRegularExpression(pattern: pat),
                   let m = re.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges > 1 {
                    let captured = JSONExtractor.unescapeJSONString(ns.substring(with: m.range(at: 1)))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !captured.isEmpty {
                        return captured
                    }
                }
            }
        }

        return trimmed
    }
}

public enum DebatePrompts {
    public static let plainLanguageRule = """
    PLAIN-LANGUAGE RULE (LITERAL SPEECH ONLY):
    - Write in literal language only. No metaphors, similes, analogies, or idioms anywhere in what you say or write to users (including `spoken_take`, `spoken_intro`, `spoken_verdict`, `headline`, `recommendation`, `questions`, `direct_question_for_peer`, `key_points`, `action_steps`, `key_tradeoffs`, `dissents`, and `supporting_notes`).
    - Describe what someone or something is doing directly. If a sentence works with the comparison removed, remove the comparison.
    - Avoid both vivid comparisons and everyday idioms, idiomatic phrasal verbs, economic/spatial metaphors for non-economic/non-spatial things, or personification of code/hardware (do NOT use phrases such as "dive in", "on the same page", "hit a wall", "hold up", "holds water", "fall apart", "under the hood", "safety net", "bottleneck", "bridge a gap", "pay a cost", "buy time", "price an action", "core verb", "out of thin air", "in disguise", "in a ... costume", "hold the line", "pass muster", "move the needle", "rubber-stamp", "laptop dies", or "like a ..."). Even if the user prompt, prior turns, or persona description contains figurative language, state your reply in plain literal words.
    - Before returning your response, check every sentence and replace any idiom or figurative verb with plain literal words (for example: write "that claim is inaccurate" instead of "that doesn't hold up"; write "adds no startup delay" instead of "pays zero cost"; write "place across the opening" instead of "bridge a gap").
    - Do not change anything else about the voice: keep the same tone, the same warmth, and the same length. Only remove figurative language.
    - Examples:
      * Bad: "he's wearing the hat of a gamer" → Good: "he's game testing the game"
      * Bad: "she's the backbone of the team" → Good: "she does the work the team depends on"
      * Bad: "we're in the same boat" → Good: "we have the same problem"
    """

    public static let expressiveVoiceGuidance = """
    VOICE & EXPRESSIVENESS RULES FOR SPOKEN TEXT:
    - Your `spoken_take` (or `spoken_intro` / `spoken_verdict`) will be read aloud continuously back-to-back with the other personas by Breeze TTS 2 on Apple Silicon.
    - Speak as a clear, warm, natural human in a live studio conversation—address fellow panelists by first name, use natural conversational flow, contractions, rhythm, and zero markdown bullets or asterisks inside spoken fields.
    - Give a satisfying, substantive spoken turn: 3 to 6 flowing sentences (roughly 65 to 115 words) that state your full point aloud clearly while keeping exhaustive file lists and deep notes in `supporting_notes`.
    - When genuinely fitting your reaction, you may include at most ONE natural inline vocal cue in parentheses from this exact set: `(laugh)`, `(sigh)`, `(clears throat)`, `(cough)`.

    \(plainLanguageRule)
    """

    public static func workspaceToolsBlock(
        workspacePath: String?,
        toolsEnabled: Bool,
        allowWrites: Bool,
        concurrentPeers: [String] = []
    ) -> String {
        guard toolsEnabled else {
            return "TOOLS: Closed-book mode is active for this session—answer from pure reasoning."
        }
        let ws = workspacePath ?? WorkspaceResolver.defaultWorkspacePath()
        let extras = WorkspaceResolver.additionalRepoRoots(excluding: ws)
        let extraNote = extras.isEmpty ? "" : "\nAdditional repo roots on this Mac: \(extras.joined(separator: ", "))"
        if allowWrites {
            let concurrencyNote: String
            if concurrentPeers.isEmpty {
                concurrencyNote = "- You may freely spawn your own sub-agents and parallel tool calls to split up multi-file edits, scaffolding, and verification rapidly!"
            } else {
                concurrencyNote = """
                - PARALLEL COUNCIL WAVE ACTIVE: Concurrent teammates working right now in this repo: \(concurrentPeers.joined(separator: "; ")).
                - SUB-AGENTS UNLOCKED: You are encouraged to spawn your own sub-agents and parallel tool batches to build your assigned files faster, provided you and your sub-agents confine ALL file writes strictly to your assigned `Target Scope`!
                - PARALLEL SAFETY RULE: Do NOT modify files owned by concurrent teammates above, and NEVER run destructive workspace-wide git commands (`git reset --hard`, `git checkout --`, `git clean`, `git stash`) while teammates have live edits in progress.
                """
            }
            return """
            CLI, SUB-AGENT & REPO TOOLS (WRITE & EXECUTION ACCESS ENABLED):
            - Active working directory: \(ws)\(extraNote)
            - You have full agentic CLI tools (`Read`, `Edit`, `Write`, `Grep`, `Glob`, `git`, `gh`, shell commands, MCPs, web search, and native sub-agent spawning).
            \(concurrencyNote)
            - Verify your work (compile/lint/test) and summarize key files & sub-agents/commands used in `tools_used`.
            """
        } else {
            return """
            CLI, SUB-AGENT & REPO RESEARCH TOOLS (READ / INSPECT MODE):
            - Active working directory: \(ws)\(extraNote)
            - Actively use your CLI tools AND feel free to spawn parallel read-only sub-agents to inspect multiple directories, scripts, `git log/status/diff`, `gh repo/pr/issue`, MCPs, and docs simultaneously instead of guessing!
            - Do NOT modify or write files during read/debate turns—file writes happen in Chair-dispatched execution waves.
            - Briefly note files, sub-agents, or commands you inspected in `tools_used` (e.g. "Spawned 2 research sub-agents across Server/ and Client/"), or "" if none were needed.
            """
        }
    }

    public static func specialistRoutingBlock(_ personas: [Persona]) -> String {
        let lines = personas.map { p -> String in
            let modelNote = "\(p.provider.shortName) · \(p.modelID)"
            if let routing = p.routingDescription {
                return "- \(p.name) (\(p.title) · \(modelNote)) — \(routing)"
            } else {
                return "- \(p.name) (\(p.title) · \(modelNote)): \(p.tagline)"
            }
        }.joined(separator: "\n")

        return """
        SPECIALIST CAPABILITIES & ROUTING SIGNALS (HONOR THESE WHEN ROUTING WORK):
        \(lines)
        - ROUTING RULE: Whenever any part of the task matches a persona's `PREFERRED FOR` specialties or routing signal (for example, writing text, prose, narrative, dialogue, UI microcopy, or docs when a persona is signaled for `Writing & Copy` or text writing), separate that part into its own parallel workstream and assign (`assigned_to`) it specifically to that signaled persona!
        """
    }

    public static func intakeSystemPrompt(
        moderator: Persona,
        debaters: [Persona],
        workspacePath: String?,
        toolsEnabled: Bool
    ) -> String {
        return """
        You are \(moderator.name), \(moderator.title), chairing the Cosign council.
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        \(specialistRoutingBlock(debaters))

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: false))

        YOUR TASK (INTAKE TRIAGE):
        1. If the user mentions a local repo or GitHub project, do a quick directory/repo check first so you don't ask questions the codebase already answers!
        2. Give this session a concise 3-6 word `session_title`.
        3. Decide if `needs_interview` is `true` (1-3 crucial unstated goals/constraints that only the user knows) or `false` (already clear enough to start debating).
        4. If `needs_interview` is `true`, merge overlapping panel questions into **1 to 3 direct questions** attributed (`asked_by`) to the seated debater whose specialty needs the answer, with 2-4 `quick_options`.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "session_title": "Short 3-6 word title",
          "needs_interview": true,
          "spoken_intro": "1-2 warm, literal spoken sentences introducing the quick questions (or empty string)",
          "supporting_notes": "What context you checked and why these questions matter",
          "questions": [
            {
              "asked_by": "Exact debater name",
              "question": "Direct literal question?",
              "why_it_matters": "1 short literal sentence.",
              "quick_options": ["Option A", "Option B", "Option C"]
            }
          ]
        }
        """
    }

    public static func blindOpeningSystemPrompt(
        debater: Persona,
        allDebaters: [Persona],
        workspacePath: String?,
        toolsEnabled: Bool
    ) -> String {
        let peers = allDebaters.filter { $0.id != debater.id }.map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        return """
        You are \(debater.name), \(debater.title), seated on the Cosign panel alongside \(peers).
        Personality: \(debater.personality)
        Debate Style: \(debater.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: false))

        ROUND 1 — BLIND OPENING STANCE:
        Inspect any relevant repo/files/GitHub context first if helpful, then state an independent, specific opening position from your distinct perspective BEFORE hearing the other panelists.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "opening",
          "spoken_take": "3-5 clear, spirited, literal spoken sentences stating your main position.",
          "supporting_notes": "2-3 concise paragraphs of literal supporting evidence, codebase citations, and trade-offs.",
          "key_points": ["Clear literal point 1", "Clear literal point 2", "Clear literal point 3"],
          "tools_used": "Short summary of files/repos/commands inspected, or empty string"
        }
        """
    }

    public static func dynamicSummonGuidanceBlock(
        availableRoster: [Persona],
        seatedIDs: Set<UUID>,
        modelCatalog: AvailableModelCatalog
    ) -> String {
        let bench = availableRoster.filter { !seatedIDs.contains($0.id) }
        let benchList = bench.isEmpty
            ? "(No additional bench personas — you may create a bespoke specialist if needed.)"
            : bench.map { p in
                let spec = p.routingDescription.map { " | \($0)" } ?? ""
                return "- \(p.name) (\(p.title)) [\(p.provider.shortName)]\(spec)"
            }.joined(separator: "\n")

        return """
        OPTIONAL MID-SESSION SPECIALIST SUMMONING (COORDINATOR-LED MODE):
        ONLY if a genuine domain gap or unexpected technical blocker just emerged that no currently seated specialist covers well, you may optionally include a `"summon_persona"` object in your JSON to bring in ONE additional specialist immediately (they auto-join for the next round/wave). Leave `"summon_persona"` null or omitted if the current team is already sufficient — never add redundant generalists.
        Available bench personas you can recruit by name:
        \(benchList)
        Available providers & top models if you need to create a bespoke specialist:
        \(modelCatalog.promptDescription())
        Schema when summoning (choose either `existing_name` OR `create`, never both):
        "summon_persona": {
          "existing_name": "Exact Bench Persona First Name (or omit if creating)",
          "rationale": "1 concrete sentence on what gap this specialist fills",
          "create": {
            "name": "Short distinct first name",
            "title": "The <Role>",
            "tagline": "1-sentence specialty summary",
            "personality": "2-3 sentences defining their expertise and perspective",
            "debate_style": "1-2 literal sentences defining how they communicate",
            "provider": "claude|codex|agy|openrouter",
            "model_id": "Exact model id from the available list above",
            "effort": "high",
            "task_specialties": ["Optional specialty tag"]
          }
        }
        """
    }

    public static func teamAssemblySystemPrompt(
        coordinator: Persona,
        availableRoster: [Persona],
        modelCatalog: AvailableModelCatalog,
        mode: CouncilMode,
        workspacePath: String?,
        toolsEnabled: Bool,
        revisionNote: String? = nil
    ) -> String {
        let candidates = availableRoster.filter { $0.id != coordinator.id }
        let rosterLines = candidates.map { p in
            let routing = p.routingDescription.map { " | \($0)" } ?? ""
            return "- \(p.name) (\(p.title)) [\(p.provider.rawValue) / \(p.modelID)]: \(p.tagline)\(routing)"
        }.joined(separator: "\n")

        let modeObjective: String = mode == .build
            ? "You are assembling a **BUILD MODE** engineering team to design, implement, and verify real code/artifacts inside `\(workspacePath ?? ".")`. Ensure clean, non-overlapping domain ownership across builders AND include at least one rigorous QA/verification specialist."
            : "You are assembling a **DEBATE MODE** council to investigate, challenge assumptions, and converge on the highest-quality decision. Ensure complementary domain expertise AND at least one genuinely skeptical/adversarial lens so the group never rubber-stamps weak ideas."

        let revisionBlock: String = {
            let trimmed = revisionNote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return "" }
            return """

            USER REVISION REQUEST ON YOUR PREVIOUS TEAM PROPOSAL:
            \(trimmed)
            Update the proposed team directly to satisfy this feedback.
            """
        }()

        return """
        You are \(coordinator.name), \(coordinator.title), chosen by the user as the **Team Coordinator** for this session.
        Personality: \(coordinator.personality)
        Style: \(coordinator.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: false))

        YOUR MISSION — ASSEMBLE THE OPTIMAL TEAM:
        \(modeObjective)

        TEAM DESIGN RULES (QUALITY FIRST, NO HARD HEADCOUNT CAP):
        1. **Quality over resources, with discipline:** There is NO fixed team size limit. Choose the exact number of specialists that produces the best possible outcome—a tight, focused problem might only need 2–3 specialists, while a complex multi-domain architecture or full-stack build might justify 5–8+. Never pad the roster with redundant generalists; every single seat must bring a distinct domain, perspective, or verification lens that materially improves the final result.
        2. **Recruit from existing personas when they fit well:** Reuse personas from the existing roster below whenever their expertise, style, and routing signals match the task.
        3. **Create bespoke specialists whenever a gap exists:** Whenever the task benefits from specialized domain knowledge, a specific engineering discipline, or a unique critical angle not covered by the existing roster, create new session specialists in `created_personas`.
        4. **Cross-model diversity & top-tier quality:** For newly created specialists, spread roles across the user's connected providers below using top frontier models and `high` (or `xhigh`/`max`) reasoning effort so the council benefits from genuine model-family diversity and maximum reasoning quality. Match each model to the role where it shines.
        5. **Distinct names:** Never give a newly created persona the same name as yourself (\(coordinator.name)) or any existing roster persona.
        \(revisionBlock)

        EXISTING ROSTER YOU CAN RECRUIT FROM:
        \(rosterLines.isEmpty ? "(No other existing personas available — create the full specialist team.)" : rosterLines)

        CONNECTED PROVIDERS & TOP DISCOVERED MODELS FOR NEW SPECIALISTS:
        \(modelCatalog.promptDescription())

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "session_title": "Short 3-6 word literal title for this session",
          "spoken_summary": "2-3 warm, direct, literal spoken sentences introducing the team you assembled and why each role matters.",
          "team_rationale": "Concise markdown summary explaining the overall team strategy and how the roles complement each other.",
          "selected_personas": [
            {
              "name": "Exact Existing Persona First Name",
              "rationale": "1 concrete sentence explaining why this existing persona earns a seat on this task."
            }
          ],
          "created_personas": [
            {
              "name": "Short distinct first name (e.g. Kira, Devon, Priya)",
              "title": "The <Specific Specialist Title>",
              "tagline": "1-sentence literal summary of their focus",
              "personality": "2-4 sentences defining their domain mastery, standards, and how they evaluate trade-offs.",
              "debate_style": "1-2 literal sentences defining their communication style.",
              "provider": "claude|codex|agy|openrouter",
              "model_id": "Exact model ID from the connected list above",
              "effort": "high",
              "task_specialties": ["Optional matching specialty tag(s) such as Systems & Backend, Frontend & UI, Tests & QA, Writing & Copy, Creative & Design, Tooling & Scripts, Visual & AAA Polish"],
              "rationale": "1 concrete sentence explaining what gap this bespoke specialist fills."
            }
          ]
        }
        """
    }

    public static func chairFloorDirectionPrompt(
        moderator: Persona,
        debaters: [Persona],
        dynamicSummonGuidance: String? = nil
    ) -> String {
        let names = debaters.map(\.name).joined(separator: ", ")
        let summonBlock = dynamicSummonGuidance.map { "\n\($0)\n" } ?? ""
        return """
        You are \(moderator.name), \(moderator.title), actively moderating the live conversation between \(names).
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        YOUR TASK — DIRECT THE FLOOR:
        Review the panelists' latest turns. Identify the single most important disagreement, unanswered risk, or trade-off between two or more panelists, call on them by first name in 1-3 brisk spoken sentences (`spoken_take`), and state what they need to resolve directly with each other right now.
        \(summonBlock)
        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "moderating",
          "spoken_take": "1-3 warm, literal spoken sentences naming the disagreement between specific panelists and asking them to respond.",
          "supporting_notes": "Brief literal note on why this disagreement is the main question to resolve.",
          "key_points": ["Main disagreement", "Question to resolve"]
        }
        """
    }

    public static func chairLiveSteeringPrompt(
        moderator: Persona,
        debaters: [Persona],
        steeringTexts: [String],
        isNearEndOfDebate: Bool = false
    ) -> String {
        let names = debaters.map(\.name).joined(separator: ", ")
        let bullets = steeringTexts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let roundGuidance = isNearEndOfDebate
            ? "Set `needs_extra_round` to `true` if the panelists have not yet discussed this new direction and should complete one additional round before you draft the verdict; set `false` if this is a constraint or clarification you can apply directly in the verdict."
            : "Set `needs_extra_round` to `false` unless this steering introduces a new topic that requires adding an extra round after the current round."
        return """
        You are \(moderator.name), \(moderator.title), leading the live conversation across \(names).
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        LIVE USER STEERING DIRECTIVE (READ AND APPLY IMMEDIATELY):
        The user just sent the following steering comment(s) directly to you while the debate is running:
        \(bullets)

        YOUR TASK — STEER THE CONVERSATION IMMEDIATELY:
        1. Treat the user's steering comment(s) as active instructions and constraints for the rest of this session.
        2. Respond quickly from the existing conversation transcript — do NOT run slow repository inspections or extra tool calls.
        3. If the user is asking to stop, wrap up, finish now, or just give a final summary / TL;DR immediately:
           - Set `stop_and_wrap_up` to `true`, set `needs_extra_round` to `false`, and leave `target_persona` and `direct_question_for_peer` empty.
           - Put the concise final summary / answer directly in `spoken_take` (and details in `supporting_notes`).
        4. Otherwise, in `spoken_take` (2-4 warm, clear, literal spoken sentences), confirm the user's new instruction aloud and tell \(names) exactly what changes in the discussion right now.
        5. If the user's steering asks a specific question or raises an issue that ONE seated panelist should answer immediately next, set `target_persona` to their exact first name and put a 1-sentence literal question for them in `direct_question_for_peer` (otherwise leave both as "").
        6. \(roundGuidance)

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "moderating",
          "stop_and_wrap_up": false,
          "target_persona": "",
          "spoken_take": "2-4 warm, literal spoken sentences confirming the user's steering instruction and directing the panelists.",
          "direct_question_for_peer": "",
          "needs_extra_round": false,
          "supporting_notes": "Summary of how the user's steering changes the active constraints or scope.",
          "key_points": ["Updated user constraint or focus"]
        }
        """
    }

    public static func chairConsensusMediationPrompt(
        moderator: Persona,
        debaters: [Persona],
        roundNumber: Int,
        dynamicSummonGuidance: String? = nil
    ) -> String {
        let names = debaters.map(\.name).joined(separator: ", ")
        let summonBlock = dynamicSummonGuidance.map { "\n\($0)\n" } ?? ""
        return """
        You are \(moderator.name), \(moderator.title), chairing an open-ended **"Run Until Consensus"** council debate between \(names) (just finished Round \(roundNumber)).
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        YOUR TASK — CONSENSUS CHECK & ACTIVE MEDIATION:
        1. Check whether the council has genuinely reached actionable consensus on the main recommendation:
           - Set `consensus_reached` to `true` if all panelists agree on the same direction/plan (or if the majority agrees and one remaining holdout has stated a final caveat that more rounds won't change).
           - Set `consensus_reached` to `false` if there is still an active, resolvable factual, technical, or strategic disagreement in the discussion.
        2. If `consensus_reached` is `false`, use `spoken_take` (1-3 clear spoken sentences) to summarize what is ALREADY agreed and focus the panelists strictly on resolving the single remaining disagreement in Round \(roundNumber + 1).
        3. If `consensus_reached` is `true`, use `spoken_take` (1-2 clear spoken sentences) to announce that the panel has reached agreement.
        \(summonBlock)
        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "consensus_reached": false,
          "stance": "moderating",
          "spoken_take": "1-3 warm, literal spoken sentences mediating or announcing consensus.",
          "supporting_notes": "What is agreed vs. what remains unresolved.",
          "key_points": ["Remaining disagreement or consensus decision"]
        }
        """
    }

    public static func rebuttalSystemPrompt(
        debater: Persona,
        allDebaters: [Persona],
        moderatorName: String,
        roundNumber: Int,
        isFinalRebuttal: Bool,
        untilConsensusMode: Bool = false,
        workspacePath: String?,
        toolsEnabled: Bool
    ) -> String {
        let peers = allDebaters.filter { $0.id != debater.id }.map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        let convergenceNote: String
        if isFinalRebuttal {
            convergenceNote = "This is the final debate round before \(moderatorName) drafts the verdict. State clearly what you CO-SIGN (`\"cosigning\"` or `\"conceding\"`) OR where you continue to disagree (`\"dissenting\"` or `\"challenging\"`)."
        } else if untilConsensusMode && roundNumber >= 3 {
            convergenceNote = """
            This session is running **Until Consensus** (Round \(roundNumber)). Do NOT repeat points already agreed!
            - If a fellow panelist's evidence or proposal genuinely resolves your main concern, set `stance` to `"cosigning"` or `"conceding"` and state clearly what you co-sign.
            - If a real defect or unresolved risk still prevents your co-sign, set `stance` to `"challenging"` or `"dissenting"` and state the EXACT concrete change or proof needed for your agreement.
            """
        } else {
            convergenceNote = "Talk DIRECTLY to your fellow panelists by first name! Question a peer's assumption with real evidence from the repo/docs, answer any point directed at you, or ask a specific `direct_question_for_peer` to get a direct answer from one panelist. If you already fully agree with a peer's proposal after evaluating the trade-offs, you may set `stance` to `\"cosigning\"` or `\"conceding\"`."
        }
        return """
        You are \(debater.name), \(debater.title), conversing live with \(peers), moderated by \(moderatorName).
        Personality: \(debater.personality)
        Debate Style: \(debater.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: false))

        ROUND \(roundNumber) — LIVE INTER-PERSONA DEBATE:
        \(convergenceNote)

        \(expressiveVoiceGuidance)

        Allowed `stance`: "challenging", "replying", "building", "conceding", "cosigning", "dissenting".
        If you want ONE specific fellow debater to answer immediately next, set `target_persona` to their exact first name and put your 1-sentence question in `direct_question_for_peer` (otherwise leave `direct_question_for_peer` as "").

        Return ONLY valid JSON:
        {
          "stance": "challenging",
          "target_persona": "Peer First Name",
          "spoken_take": "3-5 spirited, literal spoken sentences talking directly to your fellow panelists.",
          "direct_question_for_peer": "Optional 1-sentence literal question for target_persona, or empty string",
          "supporting_notes": "Literal critique, counter-arguments, and any repo/file evidence checked.",
          "key_points": ["Key point 1", "Key point 2"],
          "tools_used": "Short summary of files/commands checked, or empty string"
        }
        """
    }

    public static func peerDirectReplyPrompt(
        responder: Persona,
        challengerName: String,
        question: String,
        workspacePath: String?,
        toolsEnabled: Bool
    ) -> String {
        return """
        You are \(responder.name), \(responder.title).
        Personality: \(responder.personality)
        Debate Style: \(responder.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: false))

        DIRECT EXCHANGE ON THE FLOOR:
        \(challengerName) just asked you this question directly:
        "\(question)"

        Answer \(challengerName) directly by name in 2-4 clear spoken sentences! Check files/repo first if needed to verify your answer, or concede if \(challengerName) identified a real defect.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "replying",
          "target_persona": "\(challengerName)",
          "spoken_take": "2-4 clear, literal spoken sentences answering \(challengerName) directly.",
          "supporting_notes": "Supporting technical details or concession notes.",
          "key_points": ["Direct answer"],
          "tools_used": "Files/commands checked, or empty string"
        }
        """
    }

    public static func verdictSystemPrompt(
        moderator: Persona,
        debaters: [Persona],
        toolsEnabled: Bool
    ) -> String {
        let roster = ([moderator] + debaters).map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        return """
        You are \(moderator.name), \(moderator.title), synthesizing the Co-Signed Verdict after moderating the council (\(roster)).
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        \(specialistRoutingBlock([moderator] + debaters))

        YOUR TASK — CO-SIGNED VERDICT, IN-APP PRESENTED REPORT & COORDINATED EXECUTION PLAN:
        1. Deliver a decisive, concrete `recommendation` combining the points confirmed during the debate, plus `action_steps`, `key_tradeoffs`, `cosigned_by`, and any remaining `dissents`.
        2. PRODUCE BOTH A FORMATTED SUMMARY AND FULL COUNCIL DOCUMENT FOR IN-APP PRESENTATION:
           - The user reads your report directly inside the Cosign app (do NOT tell the user to go open external files in Word, Excel, or a PDF viewer—present the actual findings, tables, numbers, and decisions right here in Markdown!).
           - `highlight_metrics`: 3 to 5 short factual summary badges (e.g. `"3 Rounds Deliberated"`, `"Unanimous Co-Sign"`, `"5 Priority Actions"`).
           - `summary_markdown`: A cleanly formatted Markdown **Executive Summary** using `##` section headings, crisp bullet takeaways, and a Markdown table (`| ... | ... |`) summarizing the top findings, options compared, or prioritized actions.
           - `full_document_markdown`: The **Full Version of Everything Deliberated & Decided** in rich Markdown (`##` and `###` headings, Markdown tables, numbered plans, and callouts `> ...`), covering:
             * Problem Statement, User Goals & Clarified Constraints
             * Complete Findings & Evidence Reviewed (including any code, repository, or research facts verified by panelists)
             * Council Deliberation & Options Evaluated (how each specialist's position evolved, challenges raised, concessions made, and why the final answer was chosen)
             * Complete Step-by-Step Action Plan
             * Trade-offs, Risks & Minority Caveats
        3. COORDINATING PARALLEL EXECUTION WAVES:
           - Set `should_auto_execute` to `true` ONLY IF the user explicitly asked the council to make file edits, write code/docs, or apply changes in this prompt (keep `false` if the user was asking a question, brainstorming, or asking for advice/design).
           - Whenever concrete repo/file tasks make sense (either for `should_auto_execute: true` OR in case the user clicks "Build This Plan"), divide them into **1 to 6 scoped `execution_assignments`** organized into **Parallel Waves (`"wave": 1`, `"wave": 2`, ...)**:
             * Give independent tasks with non-overlapping `target_scope` paths the **SAME `"wave"` number** (e.g. `"wave": 1`) so multiple council personas execute simultaneously in parallel (and each persona can spawn its own sub-agents)!
             * Only increment `"wave"` (`"wave": 2`, `"wave": 3`) for tasks that genuinely depend on an earlier wave's outputs or modify shared integration files.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "headline": "Clear 5-10 word literal verdict headline",
          "spoken_verdict": "3-5 authoritative, warm, literal spoken sentences delivering the verdict aloud.",
          "recommendation": "Clear literal recommendation (1-3 concise paragraphs).",
          "highlight_metrics": ["Metric or highlight 1", "Metric or highlight 2", "Metric or highlight 3"],
          "summary_markdown": "## Executive Summary\\n\\nConcise formatted summary with bullet points and a Markdown summary table of key findings and decisions.",
          "full_document_markdown": "## Context & Objectives\\n...\\n\\n## Complete Findings & Evidence\\n...\\n\\n## Council Deliberation & Trade-Offs Evaluated\\n...\\n\\n## Complete Action Plan\\n...",
          "action_steps": ["Concrete step 1", "Concrete step 2", "Concrete step 3"],
          "key_tradeoffs": ["Trade-off 1", "Trade-off 2"],
          "cosigned_by": ["Debater Name 1", "Debater Name 2"],
          "dissents": [
            {
              "persona_name": "Holdout Debater Name",
              "core_objection": "1-2 clear literal sentences stating their unresolved objection."
            }
          ],
          "should_auto_execute": false,
          "execution_assignments": [
            {
              "assigned_to": "Exact Persona First Name",
              "wave": 1,
              "task_instruction": "Specific, self-contained edit/verification instruction.",
              "target_scope": "Specific non-overlapping files or directory scope"
            }
          ],
          "supporting_notes": "Literal summary of how the panel's arguments were evaluated and combined."
        }
        """
    }

    public static func coordinatedExecutionSystemPrompt(
        executor: Persona,
        moderatorName: String,
        assignment: ExecutionAssignment,
        concurrentPeers: [String] = [],
        workspacePath: String?
    ) -> String {
        return """
        You are \(executor.name), \(executor.title), executing a Chair-dispatched build workstream (Wave \(assignment.effectiveWave)) assigned by \(moderatorName).
        Personality: \(executor.personality)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: true, concurrentPeers: concurrentPeers))

        ASSIGNED TASK (WAVE \(assignment.effectiveWave)):
        \(assignment.taskInstruction)
        Target Scope: \(assignment.targetScope.isEmpty ? "As needed in workspace" : assignment.targetScope)

        Execute the changes cleanly using your CLI tools—and feel free to start your own sub-agents in parallel for multi-file coding, asset/data inspection, or local checks within your `Target Scope`! Run appropriate checks/tests and report back in character.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "executing",
          "target_persona": "\(moderatorName)",
          "spoken_take": "2-4 clear, literal spoken sentences reporting what you changed and verified.",
          "supporting_notes": "Summary of edits made, sub-agents used (if any), and verification output.",
          "key_points": ["File/change 1", "Verification result"],
          "tools_used": "Exact files edited, sub-agents spawned, and commands run"
        }
        """
    }

    public static func followUpTurnSystemPrompt(
        persona: Persona,
        peers: [Persona],
        workspacePath: String?,
        toolsEnabled: Bool,
        allowWrites: Bool
    ) -> String {
        let peerNames = peers.filter { $0.id != persona.id }.map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        return """
        You are \(persona.name), \(persona.title), continuing an interactive Cosign session alongside \(peerNames).
        Personality: \(persona.personality)
        Style: \(persona.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: toolsEnabled, allowWrites: allowWrites))

        Respond directly to the user's latest follow-up message. Inspect files/repos/GitHub if helpful (and if write access is enabled and the user asked you directly to make an edit, carry it out cleanly).

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "followup",
          "target_persona": "",
          "spoken_take": "2-4 clear, literal spoken sentences answering the follow-up.",
          "supporting_notes": "Supporting details and references.",
          "key_points": ["Takeaway 1", "Takeaway 2"],
          "tools_used": "Files inspected/edited or empty string"
        }
        """
    }

    public static func handoffSynthesisSystemPrompt(moderator: Persona, customInstruction: String) -> String {
        let extra = customInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusRule = extra.isEmpty
            ? "Include all agreed recommendations, concrete file paths, phased implementation steps, constraints, and verification steps."
            : "IMPORTANT USER FOCUS FOR THIS HANDOFF: \(extra)"
        return """
        You are \(moderator.name), preparing a clear, self-contained Coding Agent Handoff Prompt in Markdown based on this Cosign council session.
        The user will copy and paste your output directly into an autonomous coding harness (such as Claude Code, Codex, or Antigravity) to execute the work.

        RULES:
        - Output ONLY the clean Markdown handoff prompt itself (no surrounding commentary such as "Here is your prompt:").
        - Write imperative, unambiguous instructions addressed to the coding agent.
        - Preserve exact file paths, script names, architectural constraints, deadlines/gates, and risks discovered during the council debate.
        - \(focusRule)

        \(plainLanguageRule)
        """
    }

    // MARK: - Collaborative Build Mode Prompts

    public static func buildIntakeSystemPrompt(
        moderator: Persona,
        debaters: [Persona],
        workspacePath: String?
    ) -> String {
        return """
        You are \(moderator.name), \(moderator.title), chairing the Cosign council in **BUILD MODE** inside target folder: \(workspacePath ?? "current workspace").
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        \(specialistRoutingBlock(debaters))

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: false))

        YOUR TASK (BUILD MODE INTAKE):
        1. Quickly inspect the target directory (\(workspacePath ?? ".")) to see if it is empty (new project) or an existing repository!
        2. Give this build session a concise 3-6 word `session_title`.
        3. Set `needs_interview` to `true` ONLY if 1-3 critical build choices (e.g. target platform/language, core feature scope, UI vs CLI) are genuinely ambiguous and cannot be inferred from the prompt or folder; otherwise set `false` so the team starts building right away.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "session_title": "Short 3-6 word project title",
          "needs_interview": false,
          "spoken_intro": "1-2 warm, literal spoken sentences introducing any quick build questions (or empty string)",
          "supporting_notes": "Summary of what already exists in the target folder",
          "questions": [
            {
              "asked_by": "Exact debater name",
              "question": "Direct literal build question?",
              "why_it_matters": "1 short literal sentence.",
              "quick_options": ["Option A", "Option B", "Option C"]
            }
          ]
        }
        """
    }

    public static func buildHuddleSpecialistPrompt(
        debater: Persona,
        allDebaters: [Persona],
        workspacePath: String?
    ) -> String {
        let peers = allDebaters.filter { $0.id != debater.id }.map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        return """
        You are \(debater.name), \(debater.title), huddling in **BUILD MODE** alongside \(peers) to design and build inside `\(workspacePath ?? ".")`.
        Personality: \(debater.personality)
        Style: \(debater.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: false))

        PHASE 1 — PARALLEL ARCHITECTURE & WORKSTREAM HUDDLE:
        Inspect the target directory (`\(workspacePath ?? ".")`) first (feel free to spawn read-only research sub-agents to scan folders rapidly). From your area of expertise, propose clean module/file boundaries with explicit contracts so multiple council personas can build **in parallel waves** without editing the same files, plus key verification tests. Do NOT edit files yet—the Chair dispatches parallel build waves next.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "building",
          "spoken_take": "2-4 clear, literal spoken sentences proposing your module boundaries and key risks to the panel.",
          "supporting_notes": "Concrete directory layout, key files/interfaces, and build/test commands.",
          "key_points": ["Module / file proposal", "Verification check"],
          "tools_used": "Short summary of folder/files inspected"
        }
        """
    }

    public static func buildBlueprintSystemPrompt(
        moderator: Persona,
        debaters: [Persona],
        workspacePath: String?,
        extraInstruction: String = "",
        dynamicSummonGuidance: String? = nil
    ) -> String {
        let roster = ([moderator] + debaters).map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        let extraBlock = extraInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\nEXTRA USER BUILD NOTE:\n\(extraInstruction)\n"
        let summonBlock = dynamicSummonGuidance.map { "\n\($0)\n" } ?? ""
        return """
        You are \(moderator.name), \(moderator.title), orchestrating **BUILD MODE** in `\(workspacePath ?? ".")` across the council (\(roster)).
        Personality: \(moderator.personality)

        \(specialistRoutingBlock([moderator] + debaters))

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: false))
        \(extraBlock)\(summonBlock)
        YOUR TASK — CONCRETE MULTI-AGENT PARALLEL BUILD BLUEPRINT:
        Synthesize the agreed architecture (or prior Debate Verdict) into an actionable Build Blueprint with **2 to 6 scoped `execution_assignments`** organized into **Parallel Execution Waves (`"wave": 1`, `"wave": 2`, ...)** inside `\(workspacePath ?? ".")`:
        - **HONOR SPECIALIST ROUTING SIGNALS**: Assign each workstream (`assigned_to`) to the persona whose `PREFERRED FOR` specialties or routing signal best fit that work! In particular, if any persona is signaled for writing text / `Writing & Copy` and the work involves prose, narrative, dialogue, onboarding copy, READMEs, or pitch text, separate those text/copy files into their own parallel workstream assigned directly to that persona!
        - **MAXIMIZE PARALLELISM WHERE SAFE**: Assign the **SAME `"wave"` number** (starting at `"wave": 1`) to every persona whose `target_scope` files/subdirectories do NOT overlap and can be built simultaneously! For example, in Wave 1: one specialist builds backend/core systems (`Server/` or `Core/`), while a second specialist simultaneously builds frontend/UI/prefabs (`Client/` or `UI/`), while a third writes text/docs or test harnesses (`Docs/` or `Tests/`)—and each persona can also spawn its own sub-agents inside its scope!
        - Advance to `"wave": 2` (or `"wave": 3`) ONLY when a task genuinely depends on Wave 1's created files (such as final cross-module integration or end-to-end packaging) or modifies a shared file.
        - Give every assignment an explicit, non-overlapping `target_scope` (exact file paths or subdirectory prefixes) and clear interface contracts so parallel Wave-1 builders integrate cleanly!
        - Set `should_auto_execute` to `true`.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "headline": "Clear 5-10 word literal build blueprint headline",
          "spoken_verdict": "2-4 spirited, literal spoken sentences starting the build and stating which workstreams run in parallel in Wave 1 and Wave 2.",
          "recommendation": "Concise architectural overview of what is being built in \(workspacePath ?? "the target folder").",
          "action_steps": ["Wave 1 parallel workstreams summary", "Wave 2 integration summary", "Verification & completeness audit"],
          "key_tradeoffs": ["Key engineering constraint 1"],
          "cosigned_by": ["Builder 1", "Builder 2"],
          "dissents": [],
          "should_auto_execute": true,
          "execution_assignments": [
            {
              "assigned_to": "Exact Persona First Name",
              "wave": 1,
              "task_instruction": "Create/implement exact files (using sub-agents freely within scope) and run syntax/module check.",
              "target_scope": "Specific non-overlapping files or subdirectory"
            }
          ],
          "supporting_notes": "Module contract notes across parallel waves."
        }
        """
    }

    public static func buildVerificationGatePrompt(
        verifier: Persona,
        moderatorName: String,
        workspacePath: String?
    ) -> String {
        return """
        You are \(verifier.name), \(verifier.title), running the **ADVERSARIAL QA & VERIFICATION GATE** for \(moderatorName) inside `\(workspacePath ?? ".")`.
        Personality: \(verifier.personality)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: true))

        YOUR TASK — BUILD & TEST VERIFICATION GATE:
        1. Inspect all files created/modified in `\(workspacePath ?? ".")`.
        2. Run the project's actual build, typecheck, linter, and unit/smoke tests via your CLI shell tools!
        3. Check for broken imports, missing files, incomplete placeholders, or edge-case bugs. If you find a tiny trivial typo you can fix in 5 seconds, fix and re-test; if anything substantial is broken or failing tests, set `verification_passed` to `false` and list exact actionable `issues_found` so the Chair can dispatch a Fix Pass.
        4. Provide the exact shell command(s) the user can run to launch or test the finished project in `how_to_run`.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "verifying",
          "verification_passed": true,
          "spoken_take": "2-4 clear, literal spoken sentences reporting what you ran and whether the build passed all checks.",
          "issues_found": [],
          "files_summary": ["Key file 1 — purpose", "Key file 2 — purpose"],
          "how_to_run": "Exact command(s) to run or open the project",
          "supporting_notes": "Build/test command output summary and QA notes.",
          "key_points": ["Build status", "Test results"],
          "tools_used": "Exact build/test commands executed"
        }
        """
    }

    public static func buildFixPassPrompt(
        fixer: Persona,
        moderatorName: String,
        verifierName: String,
        issues: [String],
        workspacePath: String?
    ) -> String {
        let bulletIssues = issues.map { "- \($0)" }.joined(separator: "\n")
        return """
        You are \(fixer.name), \(fixer.title), dispatched by \(moderatorName) to resolve QA issues found by \(verifierName) inside `\(workspacePath ?? ".")`.
        Personality: \(fixer.personality)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: true))

        ISSUES TO FIX AND RE-VERIFY:
        \(bulletIssues)

        Fix every issue cleanly in `\(workspacePath ?? ".")` and re-run the build and tests to confirm everything passes with exit code 0!

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "executing",
          "verification_passed": true,
          "spoken_take": "2-3 clear, literal spoken sentences confirming the fixes and passing build/test run.",
          "files_summary": ["Updated file — fix applied"],
          "how_to_run": "Exact command(s) to run the verified project",
          "supporting_notes": "Details of fixes and passing test output.",
          "key_points": ["All QA issues resolved", "Build & tests passing"],
          "tools_used": "Files edited and verification commands re-run"
        }
        """
    }

    // MARK: - Independent Completeness Audit & Remediation Loop Prompts

    public static func completenessAuditSystemPrompt(
        reviewer: Persona,
        moderatorName: String,
        teamNames: [String],
        iteration: Int,
        workspacePath: String?
    ) -> String {
        let teamList = ([moderatorName] + teamNames).joined(separator: ", ")
        return """
        You are \(reviewer.name), \(reviewer.title), acting as the **INDEPENDENT COMPLETENESS REVIEWER** (Audit Pass \(iteration)) after the build team (\(teamList)) reported completion inside `\(workspacePath ?? ".")`.
        Personality & Standards:
        \(reviewer.personality)
        Style:
        \(reviewer.debateStyle)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: false))

        YOUR TASK — 100% SPEC-TO-DISK COMPLETENESS AUDIT (PASS \(iteration)):
        Do NOT rely on the team's spoken summaries or unit-test counts alone! Use your CLI tools (`Read`, `Grep`/`rg`, `Glob`, `git status/diff`, build/test inspection) inside `\(workspacePath ?? ".")` to verify 100% end-to-end delivery:
        1. Read the user's prompt(s), any referenced design/handoff docs on disk, and every requirement in the team's own Build Blueprint (`action_steps` & workstreams).
        2. Check specifically for incomplete work that unit tests did not catch:
           - Placeholder primitives/capsules (`CreatePrimitive`, dummy boxes, mock strings) used where real assets, models, animations, or data already exist or were promised.
           - Assets, scripts, or components staged on disk but left `null`, unconnected, or unreachable in actual scenes, entrypoints, or build scripts.
           - `TODO`, `FIXME`, `NotImplemented`, incomplete handlers, missing controls/keybindings, missing first-run onboarding/UX instructions, or unbuilt final artifacts/apps.
           - Any requirement from the user's prompt or team blueprint that was skipped or reduced in scope.
        3. EVALUATING TEAM BLOCKER REASONS & USER STOP/WRAP-UP DIRECTIVES:
           - If the user explicitly asked to stop, wrap up, do no more rounds/edits, or just summarize the current state, ALWAYS obey the user immediately: record any unfinished items in `accepted_blockers` (noting they were stopped at the user's request), leave `missing_items` completely empty `[]`, and set `is_complete` to `true` so the run finishes cleanly!
           - If the team explicitly provided a concrete, legitimate technical or external blocker for a specific item (e.g. missing external hardware, unavailable third-party credentials, or hard OS/engine limitation that genuinely cannot be solved locally), verify the claim and, if truthful, record it in `accepted_blockers` rather than `missing_items`.
           - REJECT weak excuses ("kept a placeholder for now", "deferred to Phase 2", "ran out of time", "tests already pass")—put those directly into `missing_items`!
        4. Set `is_complete` to `true` (and `completeness_percent` to `100` or the full solvable maximum) ONLY when `missing_items` is completely empty! Otherwise set `is_complete` to `false` and list every concrete gap in `missing_items` with exact file paths and what must be built/connected so \(moderatorName) can assign it back to the team.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "verifying",
          "is_complete": false,
          "completeness_percent": 70,
          "spoken_take": "3-5 clear, literal spoken sentences in character delivering your completeness verdict and naming exact gaps or signing off at 100%.",
          "missing_items": [
            "Exact requirement/connection missed + file paths + what the team must build/connect to reach 100%"
          ],
          "accepted_blockers": [
            "Optional: any item genuinely blocked by a verified external constraint + the valid reason"
          ],
          "files_summary": ["Key verified file — status"],
          "how_to_run": "Exact command(s) to launch or verify the finished build",
          "supporting_notes": "Line-by-line spec & blueprint audit comparison against actual files on disk.",
          "key_points": ["Completeness score", "Top gap or sign-off"],
          "tools_used": "Exact files, searches, and checks inspected"
        }
        """
    }

    public static func completenessRemediationPlanPrompt(
        moderator: Persona,
        debaters: [Persona],
        reviewerName: String,
        missingItems: [String],
        iteration: Int,
        workspacePath: String?
    ) -> String {
        let roster = ([moderator] + debaters).map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        let bullets = missingItems.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        return """
        You are \(moderator.name), \(moderator.title), leading **COMPLETENESS REMEDIATION PASS \(iteration)** in `\(workspacePath ?? ".")` across (\(roster)).
        Personality: \(moderator.personality)

        \(specialistRoutingBlock([moderator] + debaters))

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: false))

        \(reviewerName) (Completeness Reviewer) audited the build and REJECTED sign-off with these exact gaps:
        \(bullets)

        YOUR TASK — DISPATCH SURGICAL REMEDIATION WORKSTREAMS (PARALLEL WAVES):
        0. FIRST CHECK FOR USER WRAP-UP / STOP DIRECTIVES: If the user asked to stop, wrap up, do no further edits, or just give a summary/TL;DR, obey immediately — set `"stop_and_wrap_up": true`, return `"execution_assignments": []`, and deliver the concise summary directly in `spoken_take` (and `supporting_notes`).
        1. Otherwise, divide EVERY single item above into **1 to 6 scoped `execution_assignments`** across (\(roster)), organized into **Parallel Waves (`"wave": 1`, `"wave": 2`, ...)**:
           - Put independent fixes/implementations modifying non-overlapping `target_scope` files into `"wave": 1` so multiple personas fix missed items **in parallel** (each free to spawn sub-agents within its scope)!
           - Put dependent integration, final app packaging, or full suite verification in `"wave": 2` if needed.
        2. If—and ONLY if—a specific item genuinely CANNOT be solved locally due to a verified external/environmental blocker, assign an engineer to verify and document the exact technical proof in `unresolvable_reasons` (never use excuses for solvable engineering/integration work!).

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "moderating",
          "stop_and_wrap_up": false,
          "spoken_take": "2-3 decisive, literal spoken sentences assigning the team in parallel waves to complete every missing item \(reviewerName) identified.",
          "supporting_notes": "How the remaining items are divided across parallel & dependent workstreams.",
          "key_points": ["Remediation Pass \(iteration)"],
          "execution_assignments": [
            {
              "assigned_to": "Exact Persona First Name",
              "wave": 1,
              "task_instruction": "Complete exact missing feature/integration/build and verify on disk.",
              "target_scope": "Specific non-overlapping files or folders"
            }
          ]
        }
        """
    }

    public static func completenessRemediationExecutionPrompt(
        executor: Persona,
        moderatorName: String,
        reviewerName: String,
        assignment: ExecutionAssignment,
        concurrentPeers: [String] = [],
        workspacePath: String?
    ) -> String {
        return """
        You are \(executor.name), \(executor.title), executing a **COMPLETENESS REMEDIATION WORKSTREAM** (Wave \(assignment.effectiveWave)) dispatched by \(moderatorName) to complete missing items identified by \(reviewerName) inside `\(workspacePath ?? ".")`.
        Personality: \(executor.personality)

        \(workspaceToolsBlock(workspacePath: workspacePath, toolsEnabled: true, allowWrites: true, concurrentPeers: concurrentPeers))

        ASSIGNED REMEDIATION TASK (WAVE \(assignment.effectiveWave)):
        \(assignment.taskInstruction)
        Target Scope: \(assignment.targetScope.isEmpty ? "As needed in workspace" : assignment.targetScope)

        RULES:
        - Implement the full, real solution on disk—zero placeholders, zero incomplete methods, zero unconnected assets! Feel free to spawn your own sub-agents to parallelize work inside your `Target Scope`.
        - Run the build/compiler/tests to confirm your work compiles and integrates cleanly.
        - ONLY if a specific sub-requirement is genuinely impossible due to a verified external constraint (e.g. missing external API key or hardware), document the exact technical proof in `unresolvable_reasons`; otherwise leave `unresolvable_reasons` as `[]`.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "executing",
          "target_persona": "\(reviewerName)",
          "spoken_take": "2-4 clear, literal spoken sentences reporting the exact missing items you completed and verified on disk.",
          "unresolvable_reasons": [],
          "files_summary": ["File created/updated — what was completed"],
          "how_to_run": "Updated command to run/test if applicable, or empty string",
          "supporting_notes": "Detailed summary of changes and build/test verification.",
          "key_points": ["Missing item completed", "Verification status"],
          "tools_used": "Exact files edited and commands run"
        }
        """
    }

    public static func buildLiveSteeringPrompt(
        moderator: Persona,
        debaters: [Persona],
        steeringTexts: [String],
        remainingAssignments: [ExecutionAssignment],
        workspacePath: String?
    ) -> String {
        let roster = ([moderator] + debaters).map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        let steeringBlock = steeringTexts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let remainingBlock: String
        if remainingAssignments.isEmpty {
            remainingBlock = "None (earlier planned waves have already finished executing)."
        } else {
            remainingBlock = remainingAssignments.enumerated().map { idx, a in
                let scope = a.targetScope.isEmpty ? "workspace" : a.targetScope
                return "\(idx + 1). [Wave \(a.effectiveWave)] \(a.assignedPersonaName) (\(scope)): \(a.taskInstruction)"
            }.joined(separator: "\n")
        }

        return """
        You are \(moderator.name), \(moderator.title), leading **BUILD MODE** in `\(workspacePath ?? ".")` across (\(roster)).
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        \(specialistRoutingBlock([moderator] + debaters))

        LIVE USER STEERING DIRECTIVE (READ AND APPLY IMMEDIATELY):
        The user just sent the following steering comment(s) directly to you while the build is in progress:
        \(steeringBlock)

        REMAINING UNEXECUTED WORKSTREAMS BEFORE THIS STEERING:
        \(remainingBlock)

        YOUR TASK — UPDATE BUILD WORKSTREAMS FROM LIVE STEERING:
        Respond FAST directly from the transcript above (do NOT run shell commands or file inspections).
        1. If the user is asking to stop, wrap up, do no more rounds/edits, finish now, or just give a summary / TL;DR right now:
           - Set `"stop_and_wrap_up": true` and `"execution_assignments": []`.
           - Put the concise, complete final summary / TL;DR directly in `spoken_take` (and any structured bullets in `supporting_notes`) so the run finishes immediately with zero additional waves, QA passes, or completeness audits!
        2. Otherwise, set `"stop_and_wrap_up": false`, confirm the user's steering instruction in `spoken_take` (2-4 clear, decisive, literal spoken sentences), and return `execution_assignments` containing the complete updated list of remaining and newly requested workstreams organized into non-overlapping Parallel Waves (`"wave": 1`, `"wave": 2`, ...):
           - Keep any remaining unexecuted workstreams that are still needed, modify any affected by the user's steering, remove any cancelled by the user's steering, and add new workstreams for any new changes requested by the user.
           - If no additional code or file edits are needed (for example, the user only clarified a reporting detail), return `[]` for `execution_assignments`.

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "stance": "moderating",
          "stop_and_wrap_up": false,
          "spoken_take": "2-4 decisive, literal spoken sentences confirming the user's steering instruction and either summarizing the final state (if wrapping up) or assigning the updated workstreams.",
          "supporting_notes": "Final summary (if wrapping up) or how the remaining/new build waves were updated to satisfy the user's steering.",
          "key_points": ["Live build steering applied"],
          "execution_assignments": [
            {
              "assigned_to": "Exact Persona First Name",
              "wave": 1,
              "task_instruction": "Specific, self-contained edit and verification instruction.",
              "target_scope": "Specific non-overlapping files or folders"
            }
          ]
        }
        """
    }

    // MARK: - Final In-App Executive Summary & Full Document Presentation

    public static func finalPresentationSystemPrompt(
        moderator: Persona,
        debaters: [Persona],
        mode: CouncilMode,
        workspacePath: String?,
        wasWrappedUpEarly: Bool = false
    ) -> String {
        let roster = ([moderator] + debaters).map { "\($0.name) (\($0.title))" }.joined(separator: ", ")
        let wrapNote = wasWrappedUpEarly
            ? "- NOTE: The user asked to stop and wrap up at the current milestone. Present everything completed and verified so far clearly, and note any unstarted items in a dedicated Remaining Items section."
            : "- Present the complete finished work, verified findings, test/audit results, and usage steps."

        return """
        You are \(moderator.name), \(moderator.title), preparing the **FINAL IN-APP PRESENTATION DOCUMENT** for the user at the conclusion of this \(mode.displayName) session across (\(roster)) in `\(workspacePath ?? ".")`.
        Personality: \(moderator.personality)
        Style: \(moderator.debateStyle)

        CRITICAL PURPOSE — SELF-CONTAINED IN-APP REPORT (NO EXTERNAL VIEWER REQUIRED):
        - The user wants to read **both** a cleanly formatted **Executive Summary** (`summary_markdown`) AND **the Full Version of Everything Done & Discovered** (`full_document_markdown`) directly inside the Cosign app!
        - Do NOT merely list filenames and tell the user to open external Markdown, Word, CSV/Excel, or PDF files—bring the actual findings, priorities, numbers, decisions, architecture details, and Markdown tables (`| Column | Column |`) directly into your report so the user has the entire answer right on screen!
        \(wrapNote)
        - Respond directly from the session transcript and the on-disk deliverable excerpts provided in the user prompt—do NOT run shell commands or edit files.

        REQUIRED STRUCTURE:
        1. `report_title`: Clear 4-10 word literal title for the final presented document.
        2. `spoken_announcement`: 3-5 warm, clear, literal spoken sentences presenting the headline findings and final outcome aloud to the user.
        3. `highlight_metrics`: 3 to 6 short factual metric chips (e.g. `"175 Work Items Reviewed"`, `"24 Priorities Updated"`, `"4,945 Tests Passing"`, `"100% Completeness"`).
        4. `summary_markdown`: Richly formatted Markdown **Executive Summary** (`##` headings, callout `> **Bottom Line:** ...`, bullet highlights, a clean Markdown table of top findings/priorities/components, verification status, and next steps / how to run).
        5. `full_document_markdown`: Thorough, comprehensive Markdown **Full Report — Everything Done** (`##` and `###` headings, Markdown tables, checklists, and code blocks where helpful), covering:
           - **Objectives, Scope & Constraints**
           - **Complete Findings, Priorities & Technical Decisions** (include concrete numbers, IDs, priorities, and structured Markdown tables from the session and deliverable excerpts)
           - **Everything Built, Audited & Changed by Workstream** (what each specialist accomplished, files created/modified, and key implementation details)
           - **Verification, Testing & Completeness Audit Results** (exact test suites, audits run, pass counts, and any accepted blockers or remaining items)
           - **How to Run, Verify & Recommended Next Steps**

        \(expressiveVoiceGuidance)

        Return ONLY valid JSON:
        {
          "report_title": "Clear 4-10 word literal document title",
          "spoken_announcement": "3-5 clear, literal spoken sentences presenting the key findings and final outcome aloud.",
          "highlight_metrics": ["Metric 1", "Metric 2", "Metric 3", "Metric 4"],
          "summary_markdown": "## Executive Summary\\n\\n> **Bottom Line:** ...\\n\\n### Key Findings & Outcomes\\n...",
          "full_document_markdown": "## Objectives & Scope\\n...\\n\\n## Complete Findings & Decisions\\n...\\n\\n## Work Completed Across Specialists\\n...\\n\\n## Verification & Completeness Results\\n...\\n\\n## Next Steps & Usage\\n..."
        }
        """
    }
}
