import SplashdownCore
import CSplashdownPTY
import Darwin
import Foundation

/// Updating the service without ending anything: the running service replaces itself
/// with the new program in the same process (exec). The terminals and the listening
/// socket stay open across that, the programs in the sessions remain children of the
/// same process, and the new service rebuilds each screen from the scrollback log.
extension SessionHost {
    /// Hands every running session to the service program at `ctl`. Call on `queue`.
    /// Does not return when it works; returns the reason when it does not, with nothing changed.
    func handOff(to ctl: String) -> String {
        guard FileManager.default.isExecutableFile(atPath: ctl) else { return "there is no program at that path" }
        saveWorkflow()
        saveNow()
        var sessions: [Handoff.Session] = []
        for (id, session) in live where session.isRunning && session.master >= 0 && workspace.session(id) != nil {
            drain(session)
            guard session.isRunning, session.master >= 0 else { continue } // ended while draining
            try? session.log?.synchronize()
            var entry = Handoff.Session(id: id, fd: session.master, pid: session.pid, cols: session.cols, rows: session.rows,
                                            startedAt: session.startedAt, commandStartedAt: session.commandStartedAt,
                                            sawOSC7: session.sawOSC7, tracker: session.tracker,
                                            pendingWrite: session.pendingWrite.isEmpty ? nil : session.pendingWrite,
                                            currentTranscript: session.currentTranscript)
            entry.liveTranscript = session.liveTranscript
            entry.liveConversation = session.liveConversation
            sessions.append(entry)
        }
        let handoff = Handoff(listenFD: listenFD >= 0 ? listenFD : nil, sessions: sessions, runtimes: runtimes, actions: actions,
                              lastSize: [lastSize.cols, lastSize.rows], deletedIDs: Array(deletedIDs))
        let file = paths.handoffFile
        do { try JSONStore.save(handoff, to: file) } catch { return "the session list could not be written" }

        // Only the terminals and the listening socket survive into the new program.
        let keep = Set(sessions.map(\.fd) + (listenFD >= 0 ? [listenFD] : []))
        let limit = Int32(min(Int(getdtablesize()), 65_536))
        for fd in 3..<limit {
            let flags = fcntl(fd, F_GETFD)
            guard flags >= 0 else { continue }
            _ = fcntl(fd, F_SETFD, keep.contains(fd) ? flags & ~FD_CLOEXEC : flags | FD_CLOEXEC)
        }
        let arguments: [String] = [ctl, "daemon", "--adopt", file.path]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        // Nothing registered to run at the end of a process runs here.
        FrozenGit.tidy()
        execv(ctl, argv)

        let reason = String(cString: strerror(errno))
        for pointer in argv { free(pointer) }
        for fd in keep { _ = fcntl(fd, F_SETFD, fcntl(fd, F_GETFD) | FD_CLOEXEC) }
        try? FileManager.default.removeItem(at: file)
        return reason
    }

    /// State that is not tied to one session.
    func prepareAdoption(_ handoff: Handoff) {
        let known = Set(workspace.sessions.map(\.id))
        actions = handoff.actions.filter { known.contains($0.sessionID) }
        if let size = handoff.lastSize, size.count == 2, size[0] >= 2, size[1] >= 1 { lastSize = (size[0], size[1]) }
        deletedIDs.formUnion(handoff.deletedIDs ?? [])
        // Terminals of sessions that no longer exist.
        for entry in handoff.sessions where !known.contains(entry.id) {
            if entry.fd >= 3 { close(entry.fd) }
            // pid 0 would signal this service's own process group.
            guard entry.pid > 0 else { continue }
            kill(-entry.pid, SIGHUP)
            kill(entry.pid, SIGHUP)
            // Still a child of this process: collect it once it has ended (the periodic tick retries).
            var status: Int32 = 0
            if waitpid(entry.pid, &status, WNOHANG) != entry.pid { pidsToReap.insert(entry.pid) }
        }
    }

    /// Takes over one session from the service this process replaced. Always settles the
    /// session (so the ordinary start-up path is skipped for it).
    func adopt(_ spec: SessionSpec, from handoff: Handoff) -> Bool {
        let id = spec.id
        let previous = handoff.runtimes[id]
        if let entry = handoff.sessions.first(where: { $0.id == id }) {
            if takeOver(entry, spec: spec, runtime: previous) { return true }
            // Its terminal did not come across: start it again where it was.
            startSession(id, restored: true)
            return true
        }
        guard var runtime = previous else {
            runtimes[id]?.runState = .stopped
            runtimes[id]?.cwd = runtimeState.cwd[id]
            return true
        }
        let wasWaitingToRestart = runtime.runState == .exited && spec.autoRestart && !runtimeState.stopped.contains(id)
        if runtime.runState == .running || runtime.runState == .starting { runtime.runState = .exited }
        runtime.pid = 0
        runtimes[id] = runtime
        if wasWaitingToRestart {
            runtimes[id]?.restartCount += 1
            startSession(id, restored: false)
        }
        return true
    }

    private func takeOver(_ entry: Handoff.Session, spec: SessionSpec, runtime previous: SessionRuntime?) -> Bool {
        let id = spec.id, fd = entry.fd, pid = entry.pid
        let flags = fcntl(fd, F_GETFD)
        guard fd >= 3, flags >= 0, isatty(fd) == 1, pid > 0, kill(pid, 0) == 0 else {
            if flags >= 0 && fd >= 3 { close(fd) }
            return false
        }
        _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC)
        let agent = spec.kind == .agent ? (spec.agent ?? catalog.detect(commandLine: spec.command ?? "")) : nil
        let session = LiveSession(id: id, cols: max(2, entry.cols), rows: max(1, entry.rows), scrollback: settings.scrollbackLines,
                                  declaredAgent: agent, catalog: catalog)
        // The screen as it was: everything the program has printed is in the log.
        let logURL = paths.log(for: id)
        SessionHost.createLogIfMissing(logURL)
        if let old = try? Data(contentsOf: logURL), !old.isEmpty {
            replay(old, in: session)
        }
        session.log = try? FileHandle(forUpdating: logURL)
        session.logSize = Int((try? session.log?.seekToEnd()) ?? 0)
        session.master = fd
        session.pid = pid
        session.startedAt = entry.startedAt
        session.commandStartedAt = entry.commandStartedAt
        session.sawOSC7 = entry.sawOSC7
        session.currentTranscript = entry.currentTranscript
        if let path = entry.currentTranscript {
            // Read again from the start: token use, and a name given with /rename, do not wait for the next hook.
            session.transcripts[path] = TranscriptScanner()
            session.usageDirty = true
        }
        if let tracker = entry.tracker {
            session.tracker = tracker
            session.tracker.catalog = catalog
        }
        live[id] = session

        var runtime = previous ?? SessionRuntime(id: id)
        runtime.pid = pid
        runtime.runState = .running
        // A service from before the compact view did not say where the conversation is kept.
        // What the service before this one showed; one from before the compact view said nothing, and
        // the conversation it followed is then the best guess.
        if session.tracker.agent == nil {
            session.forgetLiveTranscript()
        } else if let shown = entry.liveTranscript {
            session.liveTranscript = shown
            session.liveConversation = entry.liveConversation
        } else {
            session.liveTranscript = session.currentTranscript
            session.liveConversation = session.currentTranscript == nil ? nil : session.tracker.agentSessionID
        }
        runtime.transcriptPath = session.tracker.agent == .claude ? session.liveTranscript : nil
        runtimes[id] = runtime
        watch(session, master: fd, pid: pid)
        if let pending = entry.pendingWrite { write(session, pending) }

        // A full-screen program repaints when its size changes, which covers anything the log no longer holds.
        if session.engine.terminal.inputStateSnapshot().isAlternateBuffer, session.rows > 2 {
            _ = splashdown_pty_resize(fd, UInt16(clamping: session.cols), UInt16(clamping: session.rows - 1))
            queue.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak session] in
                guard let session, session.master == fd else { return }
                _ = splashdown_pty_resize(fd, UInt16(clamping: session.cols), UInt16(clamping: session.rows))
            }
        }
        // It may have ended in the instant between the two services.
        var info = siginfo_t()
        if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid {
            exited(session, pid: pid)
        }
        return true
    }
}
