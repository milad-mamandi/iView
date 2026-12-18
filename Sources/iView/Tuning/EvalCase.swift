import Foundation

/// A moment from a real interview turned into a regression test. Cases keep the *context*
/// (transcript, profile, ledger, settings), not the prompts, so each run tests the current prompt code.
/// Stored as `evals/cases/<id>.json` in the data folder (they contain personal data; keep them out of git).
struct EvalCase: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable { case detection, answer }
    enum ReviewDecision: String, Codable { case answer, noAnswer, uncertain }

    /// A transcript review is independent of the automatically inferred label.
    struct DetectionReview: Codable, Equatable {
        var decision: ReviewDecision
        var reason: String

        fileprivate enum CodingKeys: String, CodingKey { case decision, reason }
    }

    var id = UUID()
    var kind: Kind
    var createdAt = Date()
    var title: String
    var note: String = ""
    var sessionID: UUID?
    /// The utterance (detection) or answer (answer) this case came from.
    var sourceID: UUID?
    var sourcePromptVersion: String = ""
    /// The set an imported case belongs to (`transcript:<file>`), nil for cases from your own sessions.
    /// Cases in a suite run only when asked for (`--eval --suite`).
    var suite: String?

    // Detection
    var transcript: String = ""
    var utteranceText: String = ""
    var lastQuestion: String?
    var candidateRespondedSinceLastAnswer = false
    var language: String = "en"
    var isEarlyCheck = false
    var shouldAnswer: Bool?
    var detectionReview: DetectionReview?
    var expectedMode: String?
    var expectedQuestion: String?

    // Answer
    var question: String = ""
    var mode: String = ""
    var isFollowUp = false
    /// The tier of the answer this one followed up on.
    var previousTier: AnswerTier?
    var walkthroughProject: String?
    var interviewer: String = ""
    var conversation: String = ""
    var profile: Profile?
    var projects: [ProjectContext] = []
    var settings: AppSettings?
    var ledger: [LedgerFact] = []
    var wanted: String = ""
    var mustInclude: [String] = []
    var mustAvoid: [String] = []
    var rightNow: String = ""
    var sessionDirective: String = ""
    /// The answer the copilot gave at the time.
    var baseline: String = ""

    fileprivate enum CodingKeys: String, CodingKey {
        case id, kind, createdAt, title, note, sessionID, sourceID, sourcePromptVersion, suite, transcript, utteranceText, lastQuestion
        case candidateRespondedSinceLastAnswer, language, isEarlyCheck
        case shouldAnswer, detectionReview, expectedMode, expectedQuestion, question, mode, isFollowUp, previousTier, walkthroughProject, interviewer, conversation, profile, projects, settings
        case ledger, wanted, mustInclude, mustAvoid, rightNow, sessionDirective, baseline
    }

    init(kind: Kind, title: String) { self.kind = kind; self.title = title }


    /// The label for scoring; an uncertain review is intentionally unscored.
    var expectedAnswer: Bool? {
        switch detectionReview?.decision {
        case .answer: true
        case .noAnswer: false
        case .uncertain: nil
        case nil: shouldAnswer ?? ((expectedMode != nil || expectedQuestion != nil) ? true : nil)
        }
    }

    var isScorable: Bool { kind != .detection || expectedAnswer != nil }

    var evaluationTitle: String {
        guard kind == .detection, detectionReview != nil, let expectedAnswer else { return title }
        return "\(expectedAnswer ? "Answer" : "Don't answer"): “\(utteranceText.prefix(80))”"
    }

    /// The suite prefix of cases imported from a transcript (`transcript:<file name>`).
    static let importedSuitePrefix = "transcript:"

    /// The transcript file an imported case came from.
    var importedFrom: String? {
        guard let suite, suite.hasPrefix(Self.importedSuitePrefix) else { return nil }
        return String(suite.dropFirst(Self.importedSuitePrefix.count))
    }

    /// Whether the case belongs to the suite asked for (`--suite`):
    /// - nil: your own cases, those with no suite;
    /// - "all": every case;
    /// - "transcript": every imported case;
    /// - a file name: that file's cases (case-insensitive); a trailing "*" matches names starting with the rest.
    func inSuite(_ wanted: String?) -> Bool {
        guard let wanted else { return suite == nil }
        switch wanted.lowercased() {
        case "all": return true
        case "transcript": return importedFrom != nil
        case "reviewed": return kind == .detection && detectionReview != nil
        default:
            guard let file = importedFrom?.lowercased() else { return false }
            let w = wanted.lowercased()
            return w.hasSuffix("*") ? file.hasPrefix(String(w.dropLast())) : file == w
        }
    }

    // MARK: From recorded moments

    static func detection(_ c: Replayer.DetectionCase, shouldAnswer: Bool, record: SessionRecord?, note: String = "") -> EvalCase {
        var e = EvalCase(kind: .detection, title: "\(shouldAnswer ? "Answer" : "Don't answer"): “\(c.utterance.text.prefix(80))”")
        e.note = note
        e.sessionID = c.sessionID
        e.sourceID = c.utterance.id
        e.sourcePromptVersion = record?.promptVersion ?? ""
        e.transcript = c.input.transcript
        e.utteranceText = c.input.turn
        e.lastQuestion = c.input.lastQuestion
        e.candidateRespondedSinceLastAnswer = c.input.candidateRespondedSinceLastAnswer
        e.language = c.input.language
        e.isEarlyCheck = c.input.isEarlyCheck
        e.shouldAnswer = shouldAnswer
        return e
    }

    static func answer(_ c: Replayer.AnswerCase, wanted: String, record: SessionRecord?) -> EvalCase {
        var e = EvalCase(kind: .answer, title: "Answer: \(c.answer.question.prefix(80))")
        e.sessionID = c.sessionID
        e.sourceID = c.answer.id
        e.sourcePromptVersion = record?.promptVersion ?? ""
        e.question = c.answer.question
        e.mode = c.mode.rawValue
        e.isFollowUp = c.isFollowUp
        e.previousTier = c.previousTier
        e.walkthroughProject = c.answer.walkthroughProject
        e.interviewer = c.interviewer
        e.conversation = c.prompt.conversation
        e.profile = c.prompt.profile
        e.projects = c.prompt.projects
        e.settings = c.prompt.settings
        e.ledger = c.prompt.ledger
        e.rightNow = c.prompt.rightNow
        e.sessionDirective = c.prompt.sessionDirective
        e.wanted = wanted
        e.baseline = c.baseline ?? c.answer.full
        return e
    }

    /// What a detection case reads.
    var detectionInput: QuestionDetector.Input {
        QuestionDetector.Input(
            turn: utteranceText,
            transcript: transcript,
            lastQuestion: lastQuestion,
            candidateRespondedSinceLastAnswer: candidateRespondedSinceLastAnswer,
            language: language, isEarlyCheck: isEarlyCheck
        )
    }

    /// How the current code would answer this case.
    var answerPlan: AnswerPlan {
        answerPrompt.plan(question: question, mode: InterviewMode.from(mode), isFollowUp: isFollowUp,
                          previousTier: previousTier, extra: walkthroughProject.map(AnswerPrompt.projectWalkthroughTask))
    }

    /// The prompt context to answer with the current prompt code.
    var answerPrompt: AnswerPrompt {
        AnswerPrompt(profile: profile, settings: settings ?? AppSettings(), ledger: ledger, conversation: conversation,
                     lastInterviewerLine: interviewer.components(separatedBy: "\n").last ?? "",
                     retriever: Retriever(profile: profile, projects: projects),
                     rightNow: rightNow, projects: projects, sessionDirective: sessionDirective)
    }
}

extension EvalCase {
    /// Tolerant: a damaged or older case still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        kind = try c.decode(Kind.self, forKey: .kind)
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        sessionID = try? c.decode(UUID.self, forKey: .sessionID)
        sourceID = try? c.decode(UUID.self, forKey: .sourceID)
        sourcePromptVersion = (try? c.decode(String.self, forKey: .sourcePromptVersion)) ?? ""
        suite = try? c.decode(String.self, forKey: .suite)
        transcript = (try? c.decode(String.self, forKey: .transcript)) ?? ""
        utteranceText = (try? c.decode(String.self, forKey: .utteranceText)) ?? ""
        lastQuestion = try? c.decode(String.self, forKey: .lastQuestion)
        candidateRespondedSinceLastAnswer = (try? c.decode(Bool.self, forKey: .candidateRespondedSinceLastAnswer)) ?? false
        language = (try? c.decode(String.self, forKey: .language)) ?? "en"
        isEarlyCheck = (try? c.decode(Bool.self, forKey: .isEarlyCheck)) ?? false
        shouldAnswer = try? c.decode(Bool.self, forKey: .shouldAnswer)
        detectionReview = try? c.decode(DetectionReview.self, forKey: .detectionReview)
        expectedMode = try? c.decode(String.self, forKey: .expectedMode)
        expectedQuestion = try? c.decode(String.self, forKey: .expectedQuestion)
        question = (try? c.decode(String.self, forKey: .question)) ?? ""
        mode = (try? c.decode(String.self, forKey: .mode)) ?? ""
        isFollowUp = (try? c.decode(Bool.self, forKey: .isFollowUp)) ?? false
        previousTier = try? c.decode(AnswerTier.self, forKey: .previousTier)
        walkthroughProject = try? c.decode(String.self, forKey: .walkthroughProject)
        interviewer = (try? c.decode(String.self, forKey: .interviewer)) ?? ""
        conversation = (try? c.decode(String.self, forKey: .conversation)) ?? ""
        profile = try? c.decode(Profile.self, forKey: .profile)
        projects = (try? c.decodeIfPresent([Lossy<ProjectContext>].self, forKey: .projects))?.compactMap(\.value) ?? []
        settings = try? c.decode(AppSettings.self, forKey: .settings)
        ledger = (try? c.decodeIfPresent([Lossy<LedgerFact>].self, forKey: .ledger))?.compactMap(\.value) ?? []
        wanted = (try? c.decode(String.self, forKey: .wanted)) ?? ""
        mustInclude = (try? c.decodeIfPresent([Lossy<String>].self, forKey: .mustInclude))?.compactMap(\.value) ?? []
        mustAvoid = (try? c.decodeIfPresent([Lossy<String>].self, forKey: .mustAvoid))?.compactMap(\.value) ?? []
        rightNow = (try? c.decode(String.self, forKey: .rightNow)) ?? ""
        sessionDirective = (try? c.decode(String.self, forKey: .sessionDirective)) ?? ""
        baseline = (try? c.decode(String.self, forKey: .baseline)) ?? ""
    }
}


extension EvalCase.DetectionReview {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        decision = (try? c.decode(EvalCase.ReviewDecision.self, forKey: .decision)) ?? .uncertain
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    }
}
