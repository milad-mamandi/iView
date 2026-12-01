import Foundation

/// Session lifecycle: start and stop, recording (trace, autosave, audio), flags, reports and QA.
extension AppState {
    /// Called when an answer finishes streaming.
    func answerDidFinish(_ answer: CopilotAnswer) {}

    func toggleSession() {
        if isRunning { stopSession() } else { startSession() }
    }

    func startSession() {
        guard !isRunning else { return }
        guard !stopping else {
            show(.info, "Still saving the last session. Start again in a moment.")
            return
        }
        isRunning = true
        let start = Date()
        sessionStart = start
        transcript.reset()
        beginRecording(start: start)
        sessionWillStart()
        Task {
            do {
                try await transcriber.start(settings: settings)
                show(.info, "Listening · \(transcriber.engineName) · \(InterviewLanguage.name(settings.language))")
                if !stealthCheckedThisLaunch {
                    stealthCheckedThisLaunch = true
                    try? await Task.sleep(for: .seconds(2))
                    runStealthCheck()
                }
            } catch {
                await transcriber.stop()
                isRunning = false
                show(.error, error.localizedDescription)
                abandonRecording(reason: error.localizedDescription)
                sessionStart = nil
            }
        }
    }

    func stopSession() {
        guard isRunning else { return }
        if mock.active { mock.end(); return }
        isRunning = false
        stopping = true
        Task {
            await transcriber.stop()
            sessionDidStop()
            stopping = false
        }
    }

    func sessionWillStart() {
        copilot.reset(profile: activeProfile)
        refreshLocalFacts()
        if activeProfile == nil {
            show(.warning, "No active profile: answers won't be tailored. Add your resume and JD in Profiles & Prep.")
        }
    }

    func sessionDidStop() {
        copilot.logTeleprompter()
        copilot.cancelAll()
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        autosaveSoon?.cancel()
        pendingFlag = nil
        transcriber.recorder = nil
        recordedAudio = audioRecorder?.finish() ?? false
        audioRecorder = nil
        guard let id = currentSessionID, let tracer, var record = currentRecord(endReason: .completed) else { return }
        tracer.log(TraceType.sessionStop, ["reason": "completed", "utterances": .n(record.utterances.count),
                                           "answers": .n(record.answers.count), "flags": .n(flags.count)])
        tracer.flush()
        record.flags += SignalDetector.flags(in: TraceTimeline.load(id))
        tracer.close()
        Trace.current = nil
        self.tracer = nil
        currentSessionID = nil
        let wasMock = isMockSession
        isMockSession = false
        // Every session is kept, even one that captured nothing: that is often the evidence of an audio problem.
        sessions.save(record)
        Log.info(.session, "Session \(id) saved: \(record.utterances.count) utterances, \(record.answers.count) answers, \(record.flags.count) flags")
        let interviewerTurns = record.utterances.filter { $0.speaker == .interviewer }.count
        if (record.duration >= 5 * 60 && interviewerTurns >= 3) || (wasMock && interviewerTurns >= 2) {
            generateReport(record.id)
            show(.info, "Session saved. Your interview report is being written. Open Session History to read it.")
        } else {
            show(.info, "Session saved to Session History.")
        }
    }

    /// Profile place + local time now; the weather arrives a moment later (never blocks the start).
    func refreshLocalFacts() {
        guard let p = activeProfile else { localFacts = nil; return }
        let facts = LocalFacts(profile: p)
        localFacts = facts
        Trace.log(TraceType.contextLocal, ["facts": TraceValue.encoding(facts)])
        guard settings.fetchWeather, !facts.city.isEmpty else { return }
        Task {
            do {
                let updated = try await WeatherService.fetch(for: facts)
                if localFacts?.city == updated.city { localFacts = updated }
                Trace.log(TraceType.contextLocal, ["facts": TraceValue.encoding(updated)])
            } catch {
                Log.warning(.app, "Weather lookup failed: \(error.localizedDescription)")
            }
        }
    }

    func generateReport(_ id: UUID) {
        guard let session = sessions.session(id), !reportsInProgress.contains(id) else { return }
        reportsInProgress.insert(id)
        let gen = ReportGenerator(llm: llm, profile: profiles.profile(session.profileID), language: session.language)
        Task {
            defer { reportsInProgress.remove(id) }
            do {
                let report = try await gen.generate(for: session)
                guard var s = sessions.session(id) else { return }
                s.report = report
                sessions.save(s)
            } catch {
                show(.error, "Report failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Recording

    func beginRecording(start: Date) {
        let id = UUID()
        currentSessionID = id
        flags = []
        let t = Tracer(sessionID: id, start: start)
        tracer = t
        Trace.current = t
        let p = activeProfile
        var data: [String: TraceValue] = [
            "version": .string(BuildInfo.version), "commit": .string(BuildInfo.gitCommit),
            "settings": .string(settingsJSON), "language": .string(settings.language), "mock": .bool(isMockSession),
            "promptVersion": .string(PromptRegistry.version),
            "prompts": .object(PromptRegistry.fingerprints().mapValues { .string($0) }),
            "profileID": .id(p?.id), "profileName": .s(p?.name), "role": .s(p?.targetRole), "company": .s(p?.company),
        ]
        if let p, let json = try? Store.encoder.encode(p) { data["profile"] = .string(t.blob(String(decoding: json, as: UTF8.self))) }
        t.log(TraceType.sessionStart, at: start, data)
        Log.info(.session, "Session \(id) started")
        recordedAudio = false
        if settings.recordAudio {
            audioRecorder = SessionAudioRecorder(directory: Tracer.directory(for: id))
            transcriber.recorder = audioRecorder
        }
        if let r = currentRecord(endReason: nil) { sessions.save(r) }
        autosaveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
    }

    /// Start failed (permissions, missing key…): drop the empty session.
    func abandonRecording(reason: String) {
        transcriber.recorder = nil
        audioRecorder?.finish()
        audioRecorder = nil
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        tracer?.log(TraceType.sessionStop, ["reason": "startFailed", "error": .string(reason)])
        tracer?.close()
        Trace.current = nil
        tracer = nil
        if let id = currentSessionID { sessions.delete(id) }
        currentSessionID = nil
        isMockSession = false
        Log.error(.session, "Session failed to start: \(reason)")
    }

    var settingsJSON: String {
        (try? Store.encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// The current session as a record (nil `endReason` = still running).
    func currentRecord(endReason: SessionRecord.EndReason?) -> SessionRecord? {
        guard let id = currentSessionID, let start = sessionStart else { return nil }
        let p = activeProfile
        var r = SessionRecord(id: id, startedAt: start, endedAt: Date(), profileID: p?.id, profileName: p?.name ?? "No profile",
                              role: p?.targetRole ?? "", company: p?.company ?? "", language: settings.language,
                              isMock: isMockSession, utterances: transcript.utterances,
                              answers: copilot.answers.filter { !$0.full.isEmpty }, ledger: copilot.ledger)
        r.flags = flags
        r.appVersion = BuildInfo.version
        r.gitCommit = BuildInfo.gitCommit
        r.settingsSnapshot = settingsJSON
        r.promptVersion = PromptRegistry.version
        r.endReason = endReason
        r.hasAudio = recordedAudio || audioRecorder != nil
        // Keep anything edited in Session History while the session runs.
        if let saved = sessions.session(id) {
            r.notes = saved.notes
            r.ratings = saved.ratings
            r.report = saved.report
        }
        return r
    }

    func autosave() {
        guard isRunning, let r = currentRecord(endReason: nil) else { return }
        sessions.save(r)
    }

    /// Saves a few seconds after activity, so a crash loses at most that much.
    func scheduleAutosave() {
        autosaveSoon?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.autosave() } }
        autosaveSoon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: Flags

    /// Marks this moment as a problem to review later. Category and note are optional.
    func flag(source: SessionFlag.Source, category: SessionFlag.Category? = nil, note: String = "") {
        guard isRunning, currentSessionID != nil else {
            show(.info, "Start a session to flag moments.")
            return
        }
        let f = SessionFlag(at: Date(), source: source, category: category, note: note,
                            answerID: copilot.current?.id, utteranceID: transcript.utterances.last?.id)
        flags.append(f)
        pendingFlag = f
        Trace.log(TraceType.flag, f.traceData)
        Log.info(.session, "Flag raised (\(source.rawValue))")
        scheduleAutosave()
        let id = f.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            if self.pendingFlag?.id == id { self.pendingFlag = nil }
        }
    }

    /// Sets the category or note of a flag raised in this session.
    func updateFlag(_ id: UUID, category: SessionFlag.Category? = nil, note: String? = nil) {
        guard let i = flags.firstIndex(where: { $0.id == id }) else { return }
        if let category { flags[i].category = category }
        if let note { flags[i].note = note }
        if pendingFlag?.id == id { pendingFlag = nil }
        Trace.log(TraceType.flagUpdate, ["flag": .id(id), "category": .s(category?.rawValue), "note": note.map { .string($0) } ?? .null])
        scheduleAutosave()
    }

    /// Reviews how the copilot did in a session (on demand; one model call).
    func generateQA(_ id: UUID) {
        guard let session = sessions.session(id), !qaInProgress.contains(id) else { return }
        qaInProgress.insert(id)
        let model = DebriefModel(session: session, timeline: TraceTimeline.load(id))
        let llm = self.llm
        Task {
            defer { qaInProgress.remove(id) }
            do {
                let report = try await CopilotQA.generate(model: model, llm: llm)
                sessions.update(id) { $0.qa = report }
            } catch {
                show(.error, "Copilot QA failed: \(error.localizedDescription)")
            }
        }
    }
}
