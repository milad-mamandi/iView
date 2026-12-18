import Foundation

/// Session lifecycle: start and stop, recording (trace, autosave, audio), flags, reports and QA.
extension AppState {
    func toggleSession() {
        if isRunning { stopSession() } else { startSession() }
    }

    /// Starts recording an interview. A mock interview turns auto-answer off for its own duration only.
    func startSession(mock: Bool = false) {
        guard !isRunning else { return }
        guard !stopping else {
            show(.info, "Still saving the last session. Start again in a moment.")
            return
        }
        isRunning = true
        refreshPriorRounds()
        refreshOpenRouterKeyInfo()
        transcript.reset()
        session = InterviewSession(isMock: mock, overrides: .init(autoAnswer: mock ? false : nil), recordAudio: settings.recordAudio,
                                   sessions: sessions, transcriber: transcriber) { [weak self] in
            guard let self else { return .init() }
            return .init(utterances: transcript.utterances, answers: copilot.answers, ledger: copilot.ledger,
                         profile: sessionContext.profile, projects: projects, settings: effectiveSettings)
        }
        let sessionID = session?.id
        var warnings = sessionWillStart()
        let keyterms = STTKeyterms.extract(profile: sessionContext.profile, projects: projects)
        startupTask = Task {
            guard !Task.isCancelled, session?.id == sessionID else { return }
            do {
                try await transcriber.start(settings: effectiveSettings, captureInterviewer: !mock, keyterms: keyterms)
                guard !Task.isCancelled, session?.id == sessionID else { return }
                warnings = transcriber.takeStartWarnings() + warnings
                // One notice, so start-up problems aren't replaced by "Listening" a moment later.
                let listening = "Listening · \(transcriber.engineName) · \(InterviewLanguage.name(settings.language))"
                show(warnings.contains { $0.kind == .error } ? .error : warnings.isEmpty ? .info : .warning,
                     ([listening] + warnings.map(\.text)).joined(separator: "\n"))
                if !stealthCheckedThisLaunch, !overlayHidden {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, !overlayHidden, session?.id == sessionID else { return }
                    runStealthCheck()
                }
            } catch {
                guard !Task.isCancelled, session?.id == sessionID else { return }
                let pendingApply = timeZoneTask
                timeZoneTask?.cancel()
                timeZoneTask = nil
                isRunning = false
                stopping = true
                await transcriber.stop()
                _ = await pendingApply?.value
                await restoreSystemTimeZoneAfterSession()
                if !Task.isCancelled, session?.id == sessionID {
                    show(.error, error.localizedDescription)
                    endSession(.startFailed(error.localizedDescription))
                    stopping = false
                }
            }
        }
    }

    func refreshPriorRounds() {
        priorRounds = SessionRecord.priorRounds(for: activeProfile?.id, in: sessions.sessions)
    }

    func stopSession() {
        guard isRunning else { return }
        if mock.active { mock.end(); return }
        isRunning = false
        weatherTask?.cancel()
        languageSwitchTask?.cancel()
        languageSwitchTask = nil
        let pendingApply = timeZoneTask
        timeZoneTask?.cancel()
        timeZoneTask = nil
        stopping = true
        let starting = startupTask
        startupTask = nil
        starting?.cancel()
        copilot.cancelAll()
        Task {
            await transcriber.stop()
            _ = await pendingApply?.value
            await restoreSystemTimeZoneAfterSession()
            endSession(.completed)
            stopping = false
        }
    }

    /// Resets the copilot for a new session; returns what to warn about once listening starts.
    func sessionWillStart() -> [(kind: Notice.Kind, text: String)] {
        warnedAboutMissingMicWords = false
        clearQueuedShots()
        readyPhase = .opening
        overlayPage = .facts
        resetReferenceTracking()
        copilot.reset(context: sessionContext)
        refreshLocalFacts()
        var warnings: [(kind: Notice.Kind, text: String)] = []
        if activeProfile == nil {
            warnings.append((.warning, "No active profile: answers won't be tailored. Add your resume and JD in Profiles & Prep."))
        }
        if let w = modelKeyWarning() { warnings.append(w) }
        return warnings
    }

    /// When the chosen models can't run as set: a substitute provider stands in, or a role has no key at all.
    func modelKeyWarning() -> (kind: Notice.Kind, text: String)? {
        guard llmOverride == nil, llm is LLMService else { return nil } // tests and the scripted model
        let subs = ModelFallback.substitutions(effectiveSettings, hasKey: LLMService.hasKey)
        func names(_ items: [String]) -> String {
            var seen: [String] = []
            for i in items where !seen.contains(i) { seen.append(i) }
            return seen.joined(separator: ", ")
        }
        let failing = subs.filter { !LLMService.hasKey($0.to.provider) }
        if !failing.isEmpty {
            let roles = names(failing.map(\.role.rawValue))
            return (.error, "No API key for \(names(failing.map(\.from.provider.label))): the \(roles) model\(failing.count == 1 ? "" : "s") can't run, so \(failing.contains { $0.role != .vision } ? "questions won't be answered" : "screen analysis won't work"). Add a key in Settings → AI Providers.")
        }
        guard let to = subs.first?.to else { return nil }
        return (.warning, "No API key for \(names(subs.map(\.from.provider.label))): using \(to.provider.label) (\(names(subs.map(\.to.model)))) instead.")
    }

    /// The one way a session ends, whether it stopped or never started: the copilot and the mock
    /// interviewer stop, then the session finishes (saved, or deleted after a failed start).
    func endSession(_ ending: InterviewSession.Ending) {
        guard let s = session else { return }
        weatherTask?.cancel()
        languageSwitchTask?.cancel()
        languageSwitchTask = nil
        clearQueuedShots()
        transcript.finishOpenTurns(notify: false) // finish any open/held turns cleanly without triggering copilot during teardown
        copilot.logTeleprompter()
        copilot.cancelActiveAnswers(reason: "sessionStop")
        copilot.cancelAll()
        mock.sessionEnded()
        let record = s.finish(ending)
        session = nil
        priorRounds = []
        guard let record else { return }
        costs.refresh(record.id)
        refreshOpenRouterKeyInfo()
        let cost = SessionCost(events: s.costEvents, prices: settings.priceBook) // in memory, no disk read
        let exact = cost.hasExactModelCosts && cost.speechMinutes == 0
        let keyNote = openRouterKeyInfo.map { " (\($0.note))" } ?? ""
        let spent = cost.isEmpty ? "" : " It cost\(exact ? "" : " about") \(SessionCost.format(cost.total))\(keyNote)."
        if record.deservesReport {
            generateReport(record.id)
            show(.info, "Session saved.\(spent) Your interview report is being written. Open Session History to read it.")
        } else {
            show(.info, "Session saved to Session History.\(spent)")
        }
    }

    /// Profile place + local time now; the weather arrives a moment later (never blocks the start).
    func refreshLocalFacts() {
        weatherTask?.cancel()
        guard let p = activeProfile else { localFacts = nil; return }
        let facts = LocalFacts(profile: p)
        localFacts = facts
        Trace.log(TraceType.contextLocal, ["facts": TraceValue.encoding(facts)])
        if isRunning { syncSystemTimeZone(to: facts, mock: isMockSession) }
        guard settings.fetchWeather, !facts.city.isEmpty else { return }
        weatherTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(350))
                let updated = try await WeatherService.fetch(for: facts)
                guard !Task.isCancelled, activeProfile?.id == p.id, localFacts == facts else { return }
                localFacts = updated
                Trace.log(TraceType.contextLocal, ["facts": TraceValue.encoding(updated)])
                if isRunning, updated.timeZone != facts.timeZone {
                    syncSystemTimeZone(to: updated, mock: isMockSession)
                }
            } catch {
                guard !Task.isCancelled else { return }
                Log.warning(.app, "Weather lookup failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: System time zone

    func syncSystemTimeZone(to facts: LocalFacts?, mock: Bool) {
        guard !mock, effectiveSettings.syncSystemTimeZone, let tz = facts?.zone?.identifier else { return }
        let previous = timeZoneTask
        timeZoneTask?.cancel()
        timeZoneTask = Task { [weak self] in
            _ = await previous?.value
            guard let self, !Task.isCancelled, self.isRunning, !self.isMockSession,
                  self.effectiveSettings.syncSystemTimeZone else { return }
            do {
                if let applied = try await self.timeZoneSync.applyForSession(targetTimeZone: tz) {
                    Log.info(.app, "Switched Mac time zone to \(applied)")
                }
            } catch {
                guard !Task.isCancelled else { return }
                Log.warning(.app, "Couldn't switch Mac time zone to \(tz): \(error.localizedDescription)")
                let hint = self.silentTimeZoneHelperInstalled
                    ? error.localizedDescription
                    : "\(error.localizedDescription) Set up silent switching in Settings → General to switch without a prompt."
                self.show(.warning, "Couldn't switch Mac time zone to \(tz): \(hint)")
            }
        }
    }

    func restoreSystemTimeZoneAfterSession() async {
        guard timeZoneSync.hasPendingRestore else { return }
        do {
            if let restored = try await timeZoneSync.restoreIfNeeded() {
                Log.info(.app, "Restored Mac time zone to \(restored)")
            }
        } catch {
            Log.warning(.app, "Couldn't restore Mac time zone: \(error.localizedDescription)")
            show(.warning, "Couldn't restore Mac time zone: \(error.localizedDescription)")
        }
    }

    func refreshTimeZoneHelperStatus() {
        Task { [weak self] in
            guard let self else { return }
            self.silentTimeZoneHelperInstalled = await self.timeZoneSync.backend.isSilentHelperInstalled()
        }
    }

    func installTimeZoneHelper() {
        guard !timeZoneHelperBusy else { return }
        timeZoneHelperBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.timeZoneHelperBusy = false }
            do {
                try await self.timeZoneSync.installSilentHelper()
                self.silentTimeZoneHelperInstalled = await self.timeZoneSync.backend.isSilentHelperInstalled()
                self.show(.info, "Silent time zone switching enabled.")
            } catch {
                self.show(.warning, error.localizedDescription)
            }
        }
    }

    func removeTimeZoneHelper() {
        guard !timeZoneHelperBusy else { return }
        timeZoneHelperBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.timeZoneHelperBusy = false }
            do {
                try await self.timeZoneSync.removeSilentHelper()
                self.silentTimeZoneHelperInstalled = await self.timeZoneSync.backend.isSilentHelperInstalled()
                self.show(.info, "Silent time zone helper removed.")
            } catch {
                self.show(.warning, error.localizedDescription)
            }
        }
    }

    func restoreSystemTimeZoneNow() {
        guard !timeZoneHelperBusy else { return }
        timeZoneHelperBusy = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.timeZoneHelperBusy = false }
            do {
                if let restored = try await self.timeZoneSync.restoreIfNeeded() {
                    self.show(.info, "Restored Mac time zone to \(restored).")
                }
            } catch {
                self.show(.warning, "Couldn't restore Mac time zone: \(error.localizedDescription)")
            }
        }
    }

    func generateReport(_ id: UUID) {
        guard let session = sessions.session(id), !session.inProgress, self.session?.id != id,
              !reportsInProgress.contains(id) else { return }
        reportsInProgress.insert(id)
        let gen = ReportGenerator(llm: llm, profile: profiles.profile(session.profileID), language: session.language)
        Task {
            defer {
                reportsInProgress.remove(id)
                if sessions.session(id) != nil { costs.refresh(id) }
            }
            do {
                // Traced into the session, so its cost counts toward the session's.
                let report = try await Trace.into(session: id, start: session.startedAt, createIfMissing: false) {
                    try await gen.generate(for: session)
                }
                guard var s = sessions.session(id) else { return }
                s.report = report
                sessions.save(s)
            } catch {
                show(.error, "Report failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Flags

    /// Marks this moment as a problem to review later. Category and note are optional.
    func flag(source: SessionFlag.Source, category: SessionFlag.Category? = nil, note: String = "") {
        guard isRunning, let session else {
            show(.info, "Start a session to flag moments.")
            return
        }
        session.flag(source: source, category: category, note: note, answerID: copilot.current?.id,
                     utteranceID: transcript.utterances.last?.id)
    }

    /// Sets the category or note of a flag raised in this session.
    func updateFlag(_ id: UUID, category: SessionFlag.Category? = nil, note: String? = nil) {
        session?.updateFlag(id, category: category, note: note)
    }

    /// Reviews how the copilot did in a session (on demand; one model call).
    func generateQA(_ id: UUID) {
        guard let session = sessions.session(id), !session.inProgress, self.session?.id != id,
              !qaInProgress.contains(id) else { return }
        qaInProgress.insert(id)
        let model = DebriefModel(.load(session))
        let llm = self.llm
        Task {
            defer {
                qaInProgress.remove(id)
                if sessions.session(id) != nil { costs.refresh(id) }
            }
            do {
                let report = try await Trace.into(session: id, start: session.startedAt, createIfMissing: false) {
                    try await CopilotQA.generate(model: model, llm: llm)
                }
                guard sessions.session(id) != nil else { return }
                sessions.update(id) { $0.qa = report }
            } catch {
                show(.error, "Copilot QA failed: \(error.localizedDescription)")
            }
        }
    }
}
