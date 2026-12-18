import Foundation

/// What kind of question is being asked; each mode has its own answer playbook.
enum InterviewMode: String, Codable, CodingKeyRepresentable, CaseIterable, Identifiable {
    case smallTalk, screening, motivation, behavioral, resumeDeepDive, technical, coding, aiCoding, debugging, systemDesign
    case sqlData, productCase, assessment, salary, culture, aiTools, reverseQuestions, general

    var id: String { rawValue }

    var label: String {
        switch self {
        case .smallTalk: "Small talk"
        case .screening: "Screening"
        case .motivation: "Motivation"
        case .behavioral: "Behavioral"
        case .resumeDeepDive: "Resume deep-dive"
        case .technical: "Technical"
        case .coding: "Coding"
        case .aiCoding: "AI coding"
        case .debugging: "Debug / review"
        case .systemDesign: "System design"
        case .sqlData: "SQL / data"
        case .productCase: "Product / case"
        case .assessment: "Quiz / assessment"
        case .salary: "Compensation"
        case .culture: "Culture fit"
        case .aiTools: "AI tools"
        case .reverseQuestions: "Your questions"
        case .general: "General"
        }
    }

    /// The answer tier when routing is automatic (`ModelRouting.defaults`): fast for short replies, deep for
    /// coding, AI coding, debugging and system design, balanced for the rest.
    var defaultTier: AnswerTier {
        switch self {
        case .smallTalk, .screening, .culture, .salary, .reverseQuestions, .general: .fast
        case .coding, .aiCoding, .debugging, .systemDesign: .deep
        case .motivation, .behavioral, .resumeDeepDive, .technical, .sqlData, .productCase, .assessment, .aiTools: .balanced
        }
    }

    /// Whether a slower answer gets an instant first line, or a matching ready answer, while it streams. Not a
    /// quiz: its answer is its first line.
    var getsInstantLine: Bool { self != .assessment }

    /// Whether a finished answer is double-checked against the profile (Double-check answers). Not answers that
    /// make no claims about me: small talk, code, AI coding, quiz answers, queries and my questions for them.
    var isDoubleChecked: Bool { ![.smallTalk, .coding, .aiCoding, .debugging, .assessment, .sqlData, .reverseQuestions].contains(self) }

    /// One-line definitions for the classifier.
    var definition: String {
        switch self {
        case .smallTalk: "greetings, pleasantries, 'can you hear me', logistics of the call itself"
        case .screening: "recruiter-style: tell me about yourself, current role, notice period, location, visa, availability, why looking"
        case .motivation: "why this company/role, career goals, strengths/weaknesses, what you're looking for, management style"
        case .behavioral: "tell me about a time…, conflict, failure, leadership, ambiguity, feedback, prioritization"
        case .resumeDeepDive: "probing a specific project, employer or claim from the candidate's resume or earlier answers"
        case .technical: "conceptual or practical technical questions: how X works, tools/IDEs/build systems (Maven, Gradle, dependency versions), compare A vs B, explain a concept, general best practices"
        case .coding: "a greenfield coding or algorithm problem to solve or implement by hand from scratch (when asked to build live using an AI coding tool like Codex, Claude Code or Cursor, use aiCoding)"
        case .aiCoding: "live coding or building a project hands-on WITH an AI coding assistant/agent (Codex, Claude Code, Cursor, Copilot) where the candidate is prompting the tool and narrating decisions"
        case .debugging: "live debugging of a specific broken code snippet, stack trace, or active production incident/outage, or reviewing/refactoring concrete code (not general tool, IDE, dependency-version, or conceptual questions — those are technical)"
        case .systemDesign: "design a system/service/architecture end to end"
        case .sqlData: "write a SQL query, data modeling, analytics, statistics or ML questions"
        case .productCase: "product sense, case interviews, market sizing, metrics, estimation"
        case .assessment: "multiple-choice or short-answer quiz questions, and rapid-fire questions with one short right answer that needs no explanation ('what does ACID stand for?', 'which status code means…?'); 'explain', 'how does' and 'why' questions are technical"
        case .salary: "compensation expectations, current salary, negotiation"
        case .culture: "values, teamwork, how you work, culture add"
        case .aiTools: "conceptual questions about the candidate's own use of AI tools (Copilot, ChatGPT, Claude, Cursor…) and their workflow or stance; live hands-on building with an AI tool is aiCoding; how an AI technology works is technical"
        case .reverseQuestions: "the interviewer asks whether the candidate has questions for them"
        case .general: "anything else needing an answer"
        }
    }

    /// Mode playbook appended to the answer request.
    func playbook(_ a: AnswerSettings, codingLanguage: String, isFollowUp: Bool = false) -> String {
        let lang = codingLanguage == "auto" ? "the language the interviewer or problem uses (default Python)" : codingLanguage
        switch self {
        case .smallTalk:
            return "Small talk. Reply warmly and naturally in one or two short sentences. No bullets, no markers."
        case .screening:
            return """
            Recruiter screen: crisp, positive, concise. For "tell me about yourself", speak for 60–90s, naturally mentioning total years of experience and keeping it general and high-level (domains, scope, what you're doing now, 1–2 earlier roles, and why this role caught your eye — save deep technical details for follow-ups). \
            Answer logistics (notice period, location, visa, start date, contract, working hours) directly from the profile, with its exact figures and terms. For "why are you looking", stay positive and forward-looking; never criticize an employer.
            """
        case .motivation:
            return """
            Motivation / hiring-manager question. Tie the answer to specifics of this company, product and team from the JD and company notes, \
            and to concrete moments in the candidate's career. Weaknesses: a real but non-critical one, with what I'm actively doing about it.
            """
        case .behavioral:
            return """
            Behavioral question. \(a.behavioralMethod.instruction) \
            Pick the best-fitting story from the STORY BANK or LEDGER first; invent one only if none fits. For failure questions own the mistake and show what changed afterward.
            """
        case .resumeDeepDive:
            return """
            Deep-dive on something the candidate has claimed. Cover: context and goal, architecture or approach, my specific role and decisions, \
            trade-offs considered, measurable results, and what I'd do differently. Stay strictly consistent with the resume and the STORY LEDGER; answer the specific probe first. For a disputed date, tool version or metric, check the source documents. \
            If they do not support the detail, acknowledge the uncertainty or correct the earlier claim. Never invent a reconciliation.
            """
        case .technical:
            if isFollowUp {
                return """
                Technical follow-up (narrow probe, specific name or mechanism, redirect, or pushback). Answer the exact thing \
                asked in the first sentence without restarting a full overview or repeating layers already covered. \
                If they hinted or pushed back, acknowledge it conversationally ("fair point — …", "ah right, …"), give the \
                sharpest direct answer plus ownership or failure action, and stop concisely so the conversation stays two-way.
                """
            }
            return """
            Technical concept question. Lead with the decision rule, core principle, or exact term asked for — varying how you \
            open naturally (no repeated "Short answer:" / "Under the hood:" template). Name the failure mode or invariant the \
            design protects, give one concrete example from my own work plus the key trade-off and who owns what on failure, \
            then stop and let the interviewer pull for depth (a brief check-in like "want me to go deeper on X?" is fine). \
            Use the precise terminology an expert interviewer listens for. Include a tiny code snippet only if it clearly helps.
            """
        case .coding:
            if isFollowUp {
                return """
                Coding follow-up (hint, optimization, constraint change, dry-run, or edge-case probe). Do not restart the full template. \
                Acknowledge the hint or new constraint directly, address the exact change or bottleneck, show a compact step-by-step variable trace if asked to dry-run, \
                show only the updated \(lang) code or diff in one fenced block if code changes, give updated complexity, and end with 2–3 short spoken lines.
                """
            }
            return """
            Live coding problem. Use these bold sections in order:
            **Clarify**: two or three questions to ask before coding (input size, constraints, edge cases).
            **Approach**: brute force in one line, then the optimal idea in plain words I can say aloud.
            **Code**: clean, runnable, idiomatic \(lang) in one fenced code block matching any visible starter signature, with brief comments and no unused boilerplate.
            **Complexity**: time and space with a one-line justification.
            **Edge cases & tests**: a few bullet cases, plus a compact step-by-step dry run on one small input.
            **Talk track**: three to six short lines to say while typing.
            """
        case .aiCoding:
            if isFollowUp {
                return """
                Follow-up during a live AI-assisted coding session (next slice, stack/auth/architecture decision, or pivot). Do not restart the full plan.
                Answer the interviewer's specific question or decision first in two or three crisp first-person spoken lines with the key trade-off.
                Then give **Next prompt** (one tight, ready-to-paste prompt in a fenced ```prompt block for the next slice — omit only if no coding step follows), **Parallel / pace** (one short line if a second thread or faster model saves time right now), and **Diff checks** (one or two concrete checks).
                """
            }
            return """
            Live AI-assisted coding session (building hands-on with Codex, Claude Code, Cursor, or similar — NOT hand-typing boilerplate). Guide the candidate to drive the AI tool fast and look like a strong senior engineer under a short interview clock. Use these bold sections in order:
            **Clarify**: one or two quick scoping questions before the first prompt (skip if requirements are already decided).
            **Plan**: three to five tiny sequential slices (numbered, one line each) showing the thin vertical slice to build first.
            **Next prompt**: ONE concrete, scoped, fast-running prompt to paste into the AI tool right now, inside a fenced ```prompt block. Keep it tight (one slice, explicit file paths/contracts/tests, no kitchen-sink ask that takes five minutes to run).
            **Parallel / pace**: one tactical move to stay fast under interview time pressure (e.g. open a second chat/thread for an independent module while a slow prompt runs, switch to a faster model for scaffolding, or skip cosmetic polish like folder renames).
            **Diff checks**: two or three specific things to inspect when the diff comes back (auth/security boundaries, hardcoded secrets, edge cases, unrequested bloat).
            **Talk track**: three or four short first-person lines to say aloud explaining why you're prompting this slice and which decisions you own.
            Never dump full hand-written implementation code when a scoped prompt for the AI tool is what's needed; include a tiny code snippet only for an exact contract or schema if helpful.
            """
        case .debugging:
            if isFollowUp {
                return """
                Debugging or code-review follow-up (hint, new symptom, constraint, or edge-case probe). Do not restart the full template. \
                Answer the exact probe directly, update the root-cause hypothesis or review callout, show only the changed \(lang) code or diff in one fenced block if code changes, \
                and end with 2–3 short spoken lines.
                """
            }
            return """
            Debugging, incident triage, or code/PR review. Use these bold sections in order:
            **Triage / Clarify**: one or two quick checks (symptoms, repro or logs, invariants, scope).
            **Hypotheses**: the top two or three likely root causes or review findings ranked by severity (logic, concurrency/races, state/edge cases, security, subtle bugs in AI-generated code).
            **Isolate & verify**: exact checks, logs or breakpoints to confirm the root cause before editing.
            **Fix / Review**: minimal, idiomatic \(lang) fix in one fenced code block keeping existing structure intact, or prioritized review comments (correctness/security first, then clarity/performance).
            **Prevent**: one targeted regression test or production guardrail.
            **Talk track**: three to five short first-person lines narrating the hypothesis-driven process aloud.
            """
        case .systemDesign:
            if isFollowUp {
                return """
                System design follow-up (deep dive, pushback, or constraint change). Do not repeat the 7-stage outline. \
                Give a focused first-person architectural pivot addressing the exact bottleneck, component, or constraint probed: \
                what changes in the current design, the concrete trade-offs and rejected options, and the operational impact (latency, consistency, failure modes, blast radius, cost, security/IAM). \
                If the pivot adds or modifies components or flows, include a compact 3–7 line ```diagram block showing the updated shapes to draw (\(ArchDiagram.promptGrammar)).
                """
            }
            return """
            System design. Keep Stages 1–3 terse (2–3 tight bullets each) so the diagram arrives fast. Output exactly these stage headers, each followed by short first-person talk-track bullets:
            ## 1 · Clarify
            (functional and non-functional requirements to confirm; assumptions to state)
            ## 2 · Estimates
            (back-of-the-envelope users, QPS, storage and bandwidth, showing the math)
            ## 3 · API & data model
            (key endpoints and core entities or schema, with a datastore choice and why)
            ## 4 · High-level design
            (components and data flow, plus a compact ```diagram fenced block of 6–12 edges using exact whiteboard shape tokens: \(ArchDiagram.promptGrammar), followed by **Draw order**: 3–5 numbered cues telling me the exact left-to-right order to sketch shapes on the whiteboard while talking)
            ## 5 · Deep dives
            (the two or three hardest parts: partitioning, caching, consistency, queues, hot keys, and for AI/LLM systems: retrieval, serving, evals/guardrails; include a mini 3–5 line ```diagram block if zooming into a tricky sub-flow helps)
            ## 6 · Bottlenecks & trade-offs
            (scaling limits, failure modes, blast radius, cost, security/IAM/privacy, monitoring, alternatives rejected)
            ## 7 · Wrap-up
            (a 30-second summary and what I'd improve with more time)
            Weave in a relevant real or invented experience once (for example "at my last company we hit this with…").
            """
        case .sqlData:
            return """
            SQL / data question. Give the query in a fenced sql block, then explain the logic in two or three spoken lines, and mention edge cases \
            (NULLs, duplicates, ties, time zones) and indexing or performance. For stats or ML questions, explain the approach, assumptions and how to validate it.
            """
        case .productCase:
            return """
            Product or case question. Structure aloud: clarify the goal → users and segments → pain points → solutions → prioritize by impact and effort \
            → success metrics (north star plus guardrails) → risks. For estimation, state assumptions and show the math step by step.
            """
        case .assessment:
            return """
            Quiz or rapid-fire question with one right answer. Line 1: the answer alone, in bold, short enough to say in one breath \
            (for multiple choice, the letter and the option; if several are correct, all of them). Then at most two short sentences on why, \
            as I'd say them. No headers, bullets or fact markers (⟪ ⟫ ⟦ ⟧). This overrides the STYLE format and length.
            """
        case .salary:
            return """
            Compensation. Stay warm and matter-of-fact (no fake hype), deflect until the full scope is known, then anchor at the top of the candidate's stated range, \
            in its currency, period and gross or net as the profile gives them, framed as total compensation and flexible on structure. \
            With no stated range, name no number: if the interviewer hasn't shared a range yet, ask what they have budgeted; if they already stated a salary, max or bonus, \
            acknowledge those figures without asking for them again, and say you'd like to review the full scope and benefits before confirming. \
            Never reveal current salary unless the profile says it's fine, and never mention "the profile". Keep it short.
            """
        case .aiTools:
            return """
            AI-tools question. Answer as a practitioner: which tools I use and for which concrete tasks of my role (for an engineer: \
            boilerplate, tests, refactors, docs, exploring unfamiliar code; for other roles, their equivalents); how I scope context before prompting; \
            how I review AI diffs skeptically like a PR reviewer (correctness, edge cases, security/secrets) and keep confidential data out of unapproved tools; \
            where they fall short and when I stop prompting to debug directly; and one specific example showing I own every line I ship. \
            Productive, not dependent: the judgement stays mine. \
            Prefer tools named in my resume, the JD or the STORY LEDGER, and mark any other tool or example as invented.
            """
        case .culture:
            return "Culture / values question. Connect to the company's stated values (from the company notes or JD) with one specific example of how I work."
        case .reverseQuestions:
            return """
            The interviewer asked whether I have questions. Give three or four sharp, specific questions tailored to this interviewer's likely role, \
            the team, the JD and what came up in the conversation. Avoid anything answered on the website. No markers.
            """
        case .general:
            return "Answer directly and concisely in the candidate's voice."
        }
    }

    static func from(_ raw: String?) -> InterviewMode {
        guard let raw else { return .general }
        let norm = raw.lowercased().replacingOccurrences(of: "[^a-z]", with: "", options: .regularExpression)
        return allCases.first { $0.rawValue.lowercased() == norm } ?? .general
    }
}


extension BehavioralMethod {
    var instruction: String {
        switch self {
        case .star: "Use STAR: one sentence of Situation, one of Task, most of the time on Actions (what *I* did, with specifics and reasoning), then a quantified Result and a one-line lesson. Label each part in bold (**Situation**, **Task**, **Action**, **Result**)."
        case .freeform: "Tell a tight story: context, what I did and why, quantified outcome, lesson."
        case .carl: "Label the four parts in bold: Context, Action, Result, Learning. Keep context brief, explain my decision and its outcome, and finish with what I learned and changed afterward."
        }
    }
}
