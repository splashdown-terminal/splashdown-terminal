import SplashdownCore
@testable import SplashdownDaemonKit
import Foundation
import Security
import Testing

@Suite struct SecretsServiceTests {
    /// Every file the service has written, as one string.
    static func everythingOnDisk(_ h: Harness) -> String {
        var text = ""
        let files = FileManager.default.enumerator(atPath: h.paths.home.path)
        while let name = files?.nextObject() as? String {
            let path = h.paths.home.appendingPathComponent(name).path
            if name.hasSuffix(".sock") || name.hasPrefix("logs/") { continue }
            if let data = FileManager.default.contents(atPath: path) { text += String(decoding: data, as: UTF8.self) }
        }
        return text
    }

    @Test func secretsReachSessionsAndStayOffDisk() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let open = await h.shell(name: "open")
        let value = "s3cret 'quoted' $HOME value-9917"
        let entry = SecretEntry(name: "BF_TOKEN")
        h.client.send(.putSecrets([entry, SecretEntry(name: "BF_UNSET"), SecretEntry(name: "BF_OFF", enabled: false)]))
        h.client.send(.setSecretValue(id: entry.id, value: value))
        await h.wait("stored") { h.snapshot.workspace.secrets.first?.hasValue == true }
        #expect(h.snapshot.workspace.secrets.map(\.hasValue) == [true, false, false])
        #expect(h.secrets.values == [entry.id: value])

        // A shell that was already open gets it at its next prompt.
        h.type(open, "\r")
        h.type(open, "echo \"[$BF_TOKEN]\"\r")
        #expect(await h.screenContains(open, "[\(value)]"))

        // A new session has it as a real environment variable from the start.
        let fresh = await h.open(SessionSpec(contextID: h.contextID, kind: .tool, name: "fresh", command: "env | grep BF_; echo listed; sleep 30"))
        #expect(await h.screenContains(fresh, "BF_TOKEN=\(value)"))
        #expect(await h.screenContains(fresh, "listed"))
        #expect(!(await h.screen(fresh, lines: 50)).contains { $0.contains("BF_UNSET") || $0.contains("BF_OFF") })

        // Nothing the service wrote holds the value: not the workspace, not the shell scripts.
        h.on { $0.saveNow() }
        let disk = SecretsServiceTests.everythingOnDisk(h)
        #expect(disk.contains("BF_TOKEN"))
        #expect(!disk.contains("value-9917"))
        // And snapshots sent to windows do not either.
        #expect(!String(decoding: try JSONStore.encoder().encode(h.snapshot), as: UTF8.self).contains("value-9917"))

        // Changing it reaches the open shell again; clearing it removes it from the store.
        h.client.send(.setSecretValue(id: entry.id, value: "second-4410"))
        await h.wait("changed") { h.secrets.values[entry.id] == "second-4410" }
        h.type(open, "clear\r")
        h.type(open, "echo \"now=$BF_TOKEN\"\r")
        #expect(await h.screenContains(open, "now=second-4410"))
        h.client.send(.setSecretValue(id: entry.id, value: ""))
        await h.wait("cleared") { h.snapshot.workspace.secrets.first?.hasValue == false }
        #expect(h.secrets.values.isEmpty)
        // A value for a secret that does not exist is ignored.
        h.client.send(.setSecretValue(id: "nope", value: "x"))
        h.client.send(.ping(request: 1))
        await h.wait("settled") { h.on { $0.secretValues?.isEmpty == true } }
    }

    @Test func secretsAreScopedToContextsAndBeatPlainVariables() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let prod = WorkContext(name: "Prod")
        h.client.send(.putContext(prod))
        let global = SecretEntry(name: "DB_PASSWORD"), scoped = SecretEntry(name: "DB_PASSWORD", contextID: prod.id), only = SecretEntry(name: "ONLY_PROD", contextID: prod.id)
        h.client.send(.putEnv([EnvEntry(name: "DB_PASSWORD", value: "plain")]))
        h.client.send(.putSecrets([global, scoped, only]))
        h.client.send(.setSecretValue(id: global.id, value: "dev-pw"))
        h.client.send(.setSecretValue(id: scoped.id, value: "prod-pw"))
        h.client.send(.setSecretValue(id: only.id, value: "yes"))
        await h.wait("stored") { h.snapshot.workspace.secrets.allSatisfy(\.hasValue) && h.snapshot.workspace.secrets.count == 3 }
        let dev = await h.shell(name: "dev")
        let hot = await h.shell(name: "hot", context: prod.id)
        h.type(dev, "echo \"P=$DB_PASSWORD O=${ONLY_PROD:-unset}\"\r")
        h.type(hot, "echo \"P=$DB_PASSWORD O=${ONLY_PROD:-unset}\"\r")
        #expect(await h.screenContains(dev, "P=dev-pw O=unset"))
        #expect(await h.screenContains(hot, "P=prod-pw O=yes"))

        // The CLI a shell runs to refresh its secrets prints exactly its context's values.
        h.type(hot, "\"$SPLASHDOWN_CTL\" secrets-env | sort\r")
        #expect(await h.screenContains(hot, "export DB_PASSWORD=prod-pw"))
        #expect(await h.screenContains(hot, "export ONLY_PROD=yes"))
        h.type(dev, "SPLASHDOWN_SOCKET=/nope \"$SPLASHDOWN_CTL\" secrets-env; echo quiet=$?\r")
        #expect(await h.screenContains(dev, "quiet=0"))

        // Deleting a secret deletes its value; deleting the context takes its secrets along.
        h.client.send(.putSecrets([global, scoped]))
        await h.wait("pruned") { h.secrets.values.count == 2 }
        #expect(h.secrets.values[only.id] == nil)
        h.client.send(.deleteContext(prod.id))
        await h.wait("context gone") { h.snapshot.workspace.secrets.count == 1 }
    }

    @Test func valuesAreShownOnlyOnRequest() async throws {
        let entry = SecretEntry(id: "kept", name: "KEPT", hasValue: false)
        let h = try Harness(secrets: ["kept": "from-before", "orphan": "x"], prepare: { dir in
            // A workspace saved earlier, with the secret's name but (as always) not its value.
            var ws = Workspace.starter()
            ws.secrets = [entry]
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent("state"), withIntermediateDirectories: true)
            try? JSONStore.save(ws, to: dir.appendingPathComponent("state/workspace.json"))
        })
        defer { h.cleanup() }
        // At start the service notices which secrets have a value.
        await h.wait("flag") { h.snapshot.workspace.secrets.first?.hasValue == true }
        let shown = await withCheckedContinuation { continuation in h.client.secretValue("kept") { continuation.resume(returning: $0) } }
        #expect(shown == "from-before")
        let missing = await withCheckedContinuation { continuation in h.client.secretValue("nope") { continuation.resume(returning: $0) } }
        #expect(missing == nil)
        let none = await withCheckedContinuation { continuation in h.client.secretEnv(session: "nope") { continuation.resume(returning: $0) } }
        #expect(none.isEmpty)
    }

    @Test func aLockedKeychainIsReportedAndNothingIsLost() async throws {
        let h = try Harness(secrets: ["a": "precious"])
        defer { h.cleanup() }
        h.secrets.failure = SecretStoreError("The Keychain is locked")
        let entry = SecretEntry(id: "a", name: "TOKEN")
        h.client.send(.putSecrets([entry]))
        h.client.send(.setSecretValue(id: "a", value: "overwrite-attempt"))
        await h.wait("problem shown") { h.snapshot.secretsProblem == "The Keychain is locked" }
        #expect(h.snapshot.actions.contains { $0.title == "Secrets are not available" })
        #expect(h.snapshot.workspace.secrets.first?.hasValue == false)
        // Sessions still start, just without secrets.
        let id = await h.shell()
        h.type(id, "echo \"T=${TOKEN:-none}\"\r")
        #expect(await h.screenContains(id, "T=none"))
        #expect(h.secrets.values == ["a": "precious"])

        // Unlocked again: the stored value is there and can be changed.
        h.secrets.failure = nil
        h.client.send(.putSecrets([entry]))
        await h.wait("recovered") { h.snapshot.secretsProblem == nil && h.snapshot.workspace.secrets.first?.hasValue == true }
        // Writing can fail on its own too.
        h.on { host in
            h.secrets.failure = SecretStoreError("read-only")
            host.storeSecrets(["a": "new"])
        }
        #expect(h.on { $0.secretsProblem } == "read-only")
        #expect(h.secrets.values == ["a": "precious"])
    }

    @Test func theRealKeychainStoresAndRemoves() throws {
        // A throwaway item in the login Keychain, removed again whatever happens.
        let store = KeychainSecretStore(service: "io.github.splashdown-terminal.splashdown.test.\(UUID().uuidString)")
        defer { try? store.save([:]) }
        do {
            _ = try store.load()
        } catch {
            // No usable Keychain here (a headless or locked session): nothing to check.
            return
        }
        #expect(try store.load().isEmpty)
        try store.save(["id-1": "värde with 'quotes'", "id-2": "two"])
        #expect(try store.load() == ["id-1": "värde with 'quotes'", "id-2": "two"])
        try store.save(["id-1": "changed"])
        #expect(try store.load() == ["id-1": "changed"])
        try store.save([:])
        #expect(try store.load().isEmpty)
        #expect(store.location.contains("Keychain"))
        // The real home uses the fixed name; a relocated one gets its own item.
        #expect(KeychainSecretStore.forHome(SplashdownPaths(environment: ["HOME": NSHomeDirectory()])).service == "io.github.splashdown-terminal.splashdown.secrets")
        let other = KeychainSecretStore.forHome(SplashdownPaths(home: URL(fileURLWithPath: "/tmp/x")))
        #expect(other.service.hasPrefix("io.github.splashdown-terminal.splashdown.secrets.") && other.service == KeychainSecretStore.forHome(SplashdownPaths(home: URL(fileURLWithPath: "/tmp/x"))).service)
        // Splashdown Dev has items of its own, named so.
        let dev = SplashdownPaths(environment: ["HOME": NSHomeDirectory()], variant: .dev)
        #expect(KeychainSecretStore.forHome(dev).service.hasPrefix("io.github.splashdown-terminal.splashdown.secrets."))
        #expect(KeychainSecretStore.forHome(dev).label == "Splashdown Dev secrets")
        #expect(KeychainSecretStore.workflowKey(forHome: dev).service.hasPrefix("io.github.splashdown-terminal.splashdown.workflow."))
        #expect(KeychainSecretStore.error(errSecAuthFailed, "read").description.hasPrefix("Splashdown could not read its secrets in the Keychain"))
    }

    @Test func storeIsChosenFromTheEnvironment() throws {
        let dir = URL(fileURLWithPath: "/tmp/bf-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = SplashdownPaths(home: dir)
        let file = SessionHost(paths: paths, ctlPath: "/x", environment: ["SPLASHDOWN_SECRETS_FILE": dir.appendingPathComponent("s.json").path])
        #expect(file.secretStore is FileSecretStore)
        #expect(SessionHost(paths: paths, ctlPath: "/x", environment: [:]).secretStore is KeychainSecretStore)
    }
}

/// Stand-in for Claude Code that writes a transcript and reports like the real one,
/// through `splashdownctl hook` and `splashdownctl statusline`.
let fakeClaudeWithUsage = #"""
#!/bin/sh
sid="conv-1"; t="$HOME/transcript-$sid.jsonl"
hook() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
answer() { # id input output cache-write cache-read
  printf '{"type":"assistant","requestId":"r-%s","timestamp":"2026-11-22T10:00:00Z","message":{"id":"%s","model":"claude-opus-5-5","usage":{"input_tokens":%s,"output_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s}}}\n' "$1" "$1" "$2" "$3" "$4" "$5" >> "$t"
}
hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"source\":\"startup\"}"
echo ready
while IFS= read -r line; do
  case "$line" in
    one) answer m1 10 200 3000 0; answer m1 10 200 3000 0
         hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"last_assistant_message\":\"done\"}";;
    two) answer m2 5 100 400 3010
         hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\"}";;
    status) printf '{"session_id":"%s","transcript_path":"%s","cost":{"total_cost_usd":0.42,"total_api_duration_ms":8000},"context_window":{"context_window_size":200000,"used_percentage":12.5},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":4102444800},"seven_day":{"used_percentage":41,"resets_at":4102444800}}}' "$sid" "$t" | "$SPLASHDOWN_CTL" statusline; echo "[line-shown]";;
    clear) sid="conv-2"; t="$HOME/transcript-$sid.jsonl"; answer n1 1 2 3 4
           hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"source\":\"clear\"}";;
    quit) exit 0;;
  esac
  echo "did:$line"
done
"""#

@Suite struct TokenUsageServiceTests {
    @Test func usageIsReadFromTheTranscriptAndPlanFromTheStatusLine() async throws {
        let h = try Harness(prepare: { dir in
            Harness.script(dir, "claude", fakeClaudeWithUsage)
            // The user's own status line keeps working behind Splashdown's.
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent("userhome/.claude"), withIntermediateDirectories: true)
            try? #"{"statusLine":{"type":"command","command":"cat >/dev/null; echo my-own-status-line"}}"#
                .write(to: dir.appendingPathComponent("userhome/.claude/settings.json"), atomically: true, encoding: .utf8)
        })
        defer { h.cleanup() }
        // Started the way the screenshot shows: typed into an ordinary shell.
        let id = await h.shell()
        h.type(id, "claude\r")
        #expect(await h.screenContains(id, "ready"))
        await h.wait("agent seen") { h.runtime(id)?.detectedAgent == .claude && h.runtime(id)?.agentSessionID == "conv-1" }
        #expect(h.runtime(id)?.usage == nil)

        h.type(id, "one\r")
        await h.wait("first answer counted") { h.runtime(id)?.usage?.messages == 1 }
        var usage = try #require(h.runtime(id)?.usage)
        #expect(usage.total == 3210)
        #expect(usage.model == "claude-opus-5-5")
        #expect(usage.contextTokens == 3010)
        #expect(usage.costUSD == nil)

        h.type(id, "two\r")
        await h.wait("second answer counted") { h.runtime(id)?.usage?.messages == 2 }
        usage = try #require(h.runtime(id)?.usage)
        #expect((usage.input, usage.output, usage.cacheWrite, usage.cacheRead) == (15, 300, 3400, 3010))

        // The status line report: plan limits for everyone, cost and context for this session.
        #expect(h.snapshot.plan == nil)
        h.type(id, "status\r")
        await h.wait("plan") { h.snapshot.plan?.fiveHour?.usedPercent == 23.5 }
        #expect(h.snapshot.plan?.sevenDay?.usedPercent == 41)
        await h.wait("session extras") { h.runtime(id)?.usage?.costUSD == 0.42 }
        #expect(h.runtime(id)?.usage?.contextPercent == 12.5)
        #expect(h.runtime(id)?.usage?.contextWindow == 200_000)
        #expect(h.runtime(id)?.usage?.apiSeconds == 8)
        #expect(await h.screenContains(id, "my-own-status-line"))
        #expect(await h.screenContains(id, "[line-shown]"))

        // /clear starts a new conversation: the session keeps what it used and adds the new one.
        h.type(id, "clear\r")
        await h.wait("new conversation") { h.runtime(id)?.agentSessionID == "conv-2" && h.runtime(id)?.usage?.messages == 3 }
        #expect(h.runtime(id)?.usage?.total == 6725 + 10)
        #expect(h.runtime(id)?.usage?.contextTokens == 8)

        // Back at the prompt the numbers stay; the plan survives a restart of the service.
        h.type(id, "quit\r")
        await h.wait("agent gone") { h.runtime(id)?.detectedAgent == nil }
        #expect(h.runtime(id)?.agentSessionID == nil)
        #expect(h.runtime(id)?.usage?.messages == 3)
        h.on { $0.saveNow() }
        let saved = try #require(JSONStore.load(RuntimeState.self, from: h.paths.runtimeFile))
        #expect(saved.plan?.fiveHour?.usedPercent == 23.5)
    }

    @Test func eachSessionGetsItsShareOfTheWeek() async throws {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let reset = Int(Date().timeIntervalSince1970) + 2 * 24 * 3600
        func line(_ id: String, input: Int, stamp: String) -> String {
            #"{"type":"assistant","requestId":"r-\#(id)","timestamp":"\#(stamp)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":\#(input),"output_tokens":0}}}"# + "\n"
        }
        let h = try Harness(configure: { $0.weekScanTicks = 2 }, prepare: { dir in
            // Claude Code as it really lays out its files: a conversation, and its subagents in a folder beside it.
            Harness.script(dir, "claude", #"""
            #!/bin/sh
            sid="conv-1"; d="$HOME/.claude/projects/mine"; t="$d/$sid.jsonl"; mkdir -p "$d/$sid/subagents"
            hook() { printf '%s' "$1" | "$SPLASHDOWN_CTL" hook; }
            answer() { printf '{"type":"assistant","requestId":"r-%s","timestamp":"STAMP","message":{"id":"%s","model":"claude-opus-5-5","usage":{"input_tokens":%s,"output_tokens":0}}}\n' "$2" "$2" "$3" >> "$1"; }
            hook "{\"hook_event_name\":\"SessionStart\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\",\"source\":\"startup\"}"
            echo ready
            while IFS= read -r line; do
              case "$line" in
                one) answer "$t" m1 1000000; answer "$d/$sid/subagents/agent-1.jsonl" a1 1000000
                     hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\"}";;
                more) answer "$t" m2 2000000
                     hook "{\"hook_event_name\":\"Stop\",\"session_id\":\"$sid\",\"transcript_path\":\"$t\"}";;
                status) printf '{"session_id":"%s","transcript_path":"%s","rate_limits":{"seven_day":{"used_percentage":40,"resets_at":RESET}}}' "$sid" "$t" | "$SPLASHDOWN_CTL" statusline;;
              esac
              echo "did:$line"
            done
            """#.replacingOccurrences(of: "STAMP", with: stamp).replacingOccurrences(of: "RESET", with: "\(reset)"))
            // Another conversation on this Mac, not open in Splashdown: twice the use, plus some from before this week began.
            let other = dir.appendingPathComponent("userhome/.claude/projects/other")
            try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let before = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-6 * 24 * 3600))
            try? (line("x1", input: 2_000_000, stamp: stamp) + line("x0", input: 50_000_000, stamp: before))
                .write(to: other.appendingPathComponent("elsewhere.jsonl"), atomically: true, encoding: .utf8)
        })
        defer { h.cleanup() }
        let id = await h.shell()
        h.type(id, "claude\r")
        #expect(await h.screenContains(id, "ready"))
        h.type(id, "one\r")
        // What the subagent used belongs to the session.
        await h.wait("subagent counted") { h.runtime(id)?.usage?.total == 2_000_000 }
        #expect(h.runtime(id)?.usage?.messages == 2)
        // No weekly percentage reported yet, so nothing to take a share of.
        #expect(h.runtime(id)?.usage?.weekPercent == nil)

        // Half of what was used here this week, of a week 40% used.
        h.type(id, "status\r")
        await h.wait("share of the week") { h.runtime(id)?.usage?.weekPercent == 20 }
        #expect(h.on { $0.weekTotalCost } == 16)

        // More use moves the share once everything has been added up again: 16 of 24.
        h.type(id, "more\r")
        await h.wait("larger share") { abs((h.runtime(id)?.usage?.weekPercent ?? 0) - 40 * 16 / 24) < 0.001 }

        // The week resets: the old percentage says nothing about the new week.
        h.on { $0.plan = PlanUsage(sevenDay: UsageWindow(usedPercent: 40, resetsAt: Date().addingTimeInterval(0.5))) }
        // (The new plan's own week start empties the share for a moment before the window runs out, so
        // the wait is for the window gone as well, not for the first empty share.)
        await h.wait("no share after the reset") {
            h.on { $0.weekStart == nil && $0.weekTotalCost == nil } && h.runtime(id)?.usage != nil && h.runtime(id)?.usage?.weekPercent == nil
        }
        #expect(h.runtime(id)?.usage?.total == 4_000_000)
    }

    @Test func statusLineReportsAreSafeFromAnywhere() async throws {
        let h = try Harness()
        defer { h.cleanup() }
        let id = await h.shell()
        // Not JSON, an unknown session, and a window that has already reset.
        h.client.send(.statusLine(sessionID: id, payload: Data("nope".utf8)))
        h.client.send(.statusLine(sessionID: "ghost", payload: Data(#"{"rate_limits":{"seven_day":{"used_percentage":7,"resets_at":4102444800},"five_hour":{"used_percentage":99,"resets_at":1}}}"#.utf8)))
        await h.wait("plan from an unknown session") { h.snapshot.plan?.sevenDay?.usedPercent == 7 }
        #expect(h.snapshot.plan?.fiveHour == nil)
        // A report without a transcript still gives the session its context numbers.
        h.client.send(.statusLine(sessionID: id, payload: Data(#"{"context_window":{"context_window_size":1000000,"used_percentage":3}}"#.utf8)))
        await h.wait("context") { h.runtime(id)?.usage?.contextPercent == 3 }
        #expect(h.runtime(id)?.usage?.total == 0)
        // With no status line of their own the command prints nothing and never fails.
        h.type(id, "echo '{}' | \"$SPLASHDOWN_CTL\" statusline; echo shown=$?; printf '' | SPLASHDOWN_SOCKET=/nope \"$SPLASHDOWN_CTL\" statusline; echo nosock=$?\r")
        #expect(await h.screenContains(id, "shown=0"))
        #expect(await h.screenContains(id, "nosock=0"))
        // A window that runs out is dropped on the next tick.
        h.on { $0.plan = PlanUsage(fiveHour: UsageWindow(usedPercent: 50, resetsAt: Date().addingTimeInterval(0.4))) }
        await h.wait("window expired") { h.on { $0.plan?.fiveHour == nil } }
    }
}
