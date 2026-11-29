@testable import SplashdownCore
import Foundation
import Testing

@Suite struct SecretsTests {
    @Test func scriptsAskForSecretsAndNeverContainThem() throws {
        let context = "context-1"
        let secrets = [SecretEntry(id: "a", name: "API_TOKEN", hasValue: true),
                       SecretEntry(id: "b", name: "OFF", enabled: false, hasValue: true),
                       SecretEntry(id: "c", name: "EMPTY", hasValue: false),
                       SecretEntry(id: "d", name: "OTHER_REALM", contextID: "context-2", hasValue: true),
                       SecretEntry(id: "e", name: "bad name", hasValue: true)]
        #expect(AliasEnvFile.effectiveSecrets(secrets, contextID: context).map(\.name) == ["API_TOKEN"])
        #expect(AliasEnvFile.effectiveSecrets(secrets, contextID: "context-2").map(\.name) == ["API_TOKEN", "OTHER_REALM"])

        let posix = AliasEnvFile.posixScript(aliases: [], env: [EnvEntry(name: "PLAIN", value: "x")], secrets: secrets, contextID: context)
        #expect(posix.contains("export PLAIN=x"))
        #expect(posix.contains("secrets-env"))
        #expect(!posix.contains("API_TOKEN"))
        let fish = AliasEnvFile.fishScript(aliases: [], env: [], secrets: secrets, contextID: context)
        #expect(fish.contains("secrets-env --fish"))
        // No usable secret: the scripts do not call out at all.
        #expect(!AliasEnvFile.posixScript(aliases: [], env: [], secrets: [secrets[1], secrets[2]], contextID: context).contains("secrets-env"))
    }

    @Test func exportedSecretsSurviveTheShellExactly() throws {
        let value = "p@ss 'quoted' \"double\" $HOME `id` \\ back\nline two; rm -rf /"
        let text = AliasEnvFile.secretExports(["TOKEN": value, "bad name": "x", "B": "plain"])
        #expect(text.split(separator: "\n").first == "export B=plain")
        #expect(!text.contains("bad name"))
        let printed = try runShell("/bin/zsh", "eval \"$(cat <<'SPLASHDOWN_EOF'\n\(text)\nSPLASHDOWN_EOF\n)\"; printf '%s' \"$TOKEN\"")
        #expect(printed == value)
        let bash = try runShell("/bin/bash", "eval \"$(cat <<'SPLASHDOWN_EOF'\n\(text)\nSPLASHDOWN_EOF\n)\"; printf '%s' \"$TOKEN\"")
        #expect(bash == value)
        #expect(AliasEnvFile.secretExports(["T": "it's"], fish: true) == "set -gx T 'it\\'s'")
        #expect(AliasEnvFile.secretExports([:]).isEmpty)
    }

    @Test func workspacesFromBeforeSecretsStillLoad() throws {
        // Exactly what version 1.0.0 wrote: no "secrets" key.
        let old = #"{"activeRealmID":"r","aliases":[],"env":[{"enabled":true,"id":"e","name":"A","secret":false,"value":"1"}],"realms":[{"colorTag":"aurora","id":"r","name":"Main","notes":""}],"sessions":[],"todos":[]}"#
        let ws = try JSONStore.decoder().decode(Workspace.self, from: Data(old.utf8))
        #expect(ws.secrets.isEmpty)
        #expect(ws.env.first?.name == "A")
        #expect(ws.contexts.first?.name == "Main")

        var new = ws
        new.secrets = [SecretEntry(id: "s", name: "TOKEN", contextID: "gone", hasValue: true), SecretEntry(id: "t", name: "KEEP", contextID: "r")]
        new.normalize()
        #expect(new.secrets.map(\.name) == ["KEEP"])
        let again = try JSONStore.decoder().decode(Workspace.self, from: JSONStore.encoder().encode(new))
        #expect(again == new)
        // A secret has no field that could hold its value.
        #expect(String(decoding: try JSONStore.encoder().encode(new.secrets), as: UTF8.self) == #"[{"enabled":true,"hasValue":false,"id":"t","name":"KEEP","realmID":"r"}]"#)
    }

    @Test func fileAndMemoryStoresRoundTrip() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-secrets-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = FileSecretStore(url: url)
        #expect(try file.load().isEmpty)
        try file.save(["a": "one", "b": "två"])
        #expect(try file.load() == ["a": "one", "b": "två"])
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        try "not json".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: SecretStoreError.self) { try file.load() }
        #expect(file.location == url.path)

        let memory = MemorySecretStore(["x": "1"])
        try memory.save(["y": "2"])
        #expect(try memory.load() == ["y": "2"])
        memory.failure = SecretStoreError("locked")
        #expect(throws: SecretStoreError.self) { try memory.load() }
        #expect(throws: SecretStoreError.self) { try memory.save([:]) }
        #expect(memory.location == "memory")
        #expect("\(SecretStoreError("locked"))" == "locked")
    }

    @Test func secretsAreSearchableByNameOnly() {
        var ws = Workspace.starter()
        ws.secrets = [SecretEntry(id: "s", name: "STRIPE_KEY", hasValue: true)]
        let items = SearchEngine.items(snapshot: Snapshot(workspace: ws))
        let hit = SearchEngine.search("stripe", in: items, category: .settings, limit: 5).first
        #expect(hit?.item.title == "STRIPE_KEY")
        #expect(hit?.item.target == .secret("s"))
        #expect(hit?.item.subtitle == "Secret · stored in the Keychain")
    }

    @Test func sidebarArrangementIsASetting() {
        #expect(Settings().sidebarArrange == .type)
        let parsed = ConfigFile.parse("sidebar-arrange = folder\n")
        #expect(parsed.settings.sidebarArrange == .folder)
        #expect(parsed.diagnostics.isEmpty)
        #expect(ConfigFile.parse("sidebar-arrange = sideways").diagnostics.count == 1)
        #expect(ConfigFile.parse("sidebar-arrange = recent\n").settings.sidebarArrange == .recent)
        #expect(ConfigFile.parse(ConfigFile.serialize(parsed.settings)).settings == parsed.settings)
    }
}

@Suite struct TokenUsageTests {
    static func line(id: String, request: String, input: Int, output: Int, write: Int, read: Int, model: String = "claude-opus-5-5",
                     sidechain: Bool = false, stamp: String = "2026-11-22T10:00:00.000Z") -> String {
        #"{"type":"assistant","isSidechain":\#(sidechain),"requestId":"\#(request)","timestamp":"\#(stamp)","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_creation_input_tokens":\#(write),"cache_read_input_tokens":\#(read),"service_tier":"standard"}}}"#
    }

    @Test func transcriptIsCountedOncePerResponse() {
        var scanner = TranscriptScanner()
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"what does \"usage\" mean?"}}"#,
            TokenUsageTests.line(id: "m1", request: "r1", input: 10, output: 100, write: 2000, read: 0),
            // The same response again, once per content block.
            TokenUsageTests.line(id: "m1", request: "r1", input: 10, output: 100, write: 2000, read: 0),
            TokenUsageTests.line(id: "m1", request: "r1", input: 10, output: 140, write: 2000, read: 0),
            #"{"type":"assistant","message":{"id":"x","model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0}}}"#,
            "not json at all \"usage\" ………………………",
            TokenUsageTests.line(id: "m2", request: "r2", input: 5, output: 50, write: 300, read: 2010, model: "claude-fable-5-2", stamp: "2026-11-22T10:05:00Z"),
            TokenUsageTests.line(id: "s1", request: "r3", input: 7, output: 9, write: 0, read: 11, model: "claude-haiku-5-5", sidechain: true),
        ]
        let changed1 = scanner.ingest(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(changed1)
        let usage = scanner.usage
        #expect(usage.messages == 3)
        #expect(usage.input == 22)
        #expect(usage.output == 199)
        #expect(usage.cacheWrite == 2300)
        #expect(usage.cacheRead == 2021)
        #expect(usage.total == 22 + 199 + 2300 + 2021)
        // Context and model come from the main conversation, not from a subagent.
        #expect(usage.contextTokens == 5 + 300 + 2010)
        #expect(usage.model == "claude-fable-5-2")
        #expect(usage.updatedAt == ISO8601DateFormatter().date(from: "2026-11-22T10:00:00Z")) // the last line read
        let changed2 = scanner.ingest(Data())
        #expect(!changed2)
    }

    /// Lines split across reads at any byte (the scanner reads a megabyte at a time) count exactly as whole ones.
    @Test func linesSplitAcrossReadsCountTheSame() {
        let lines = [
            TokenUsageTests.line(id: "m1", request: "r1", input: 10, output: 100, write: 2000, read: 0),
            #"{"type":"user","message":{"content":"\#(String(repeating: "tool output mentioning usage ", count: 400))"}}"#,
            #"{"type":"custom-title","customTitle":"split","sessionId":"s"}"#,
            TokenUsageTests.line(id: "m2", request: "r2", input: 5, output: 50, write: 300, read: 2010, stamp: "2026-11-22T10:05:00Z"),
        ]
        let bytes = Data((lines.joined(separator: "\n") + "\n").utf8)
        var whole = TranscriptScanner()
        whole.ingest(bytes)
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            var pieces = TranscriptScanner()
            var at = 0
            while at < bytes.count {
                let size = Int.random(in: 1...700, using: &generator)
                // Slices that don't start at index 0, as Data from a file read can.
                pieces.ingest(bytes[at..<min(bytes.count, at + size)])
                at += size
            }
            #expect(pieces.usage == whole.usage)
            #expect(pieces.customTitle == "split")
        }
        #expect(whole.usage.messages == 2)
    }

    @Test func transcriptFileIsFollowedIncrementally() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-transcript-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        var scanner = TranscriptScanner()
        let changed3 = scanner.scan(path: url.path)
        #expect(!changed3) // not there yet
        let first = TokenUsageTests.line(id: "m1", request: "r1", input: 1, output: 2, write: 3, read: 4)
        let second = TokenUsageTests.line(id: "m2", request: "r2", input: 10, output: 20, write: 30, read: 40)
        // The second line is only half written.
        try Data((first + "\n" + second.prefix(60)).utf8).write(to: url)
        let changed4 = scanner.scan(path: url.path)
        #expect(changed4)
        #expect(scanner.usage.total == 10)
        let changed5 = scanner.scan(path: url.path)
        #expect(!changed5)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((second.dropFirst(60) + "\n").utf8))
        try handle.close()
        let changed6 = scanner.scan(path: url.path)
        #expect(changed6)
        #expect(scanner.usage.total == 110)
        #expect(scanner.usage.messages == 2)
        // Replaced by a shorter file: counted from scratch.
        try Data((first + "\n").utf8).write(to: url)
        let changed7 = scanner.scan(path: url.path)
        #expect(changed7)
        #expect(scanner.usage.total == 10)
        #expect(scanner.usage.messages == 1)
    }

    @Test func statusLineReportCarriesPlanLimits() throws {
        let json = #"""
        {"session_id":"abc","transcript_path":"/t/abc.jsonl","model":{"id":"claude-opus-5-5","display_name":"Opus"},
         "cost":{"total_cost_usd":1.25,"total_api_duration_ms":2300},
         "context_window":{"context_window_size":200000,"used_percentage":8},
         "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},
                        "seven_day":{"used_percentage":141.2,"resets_at":1738857600},
                        "spend_limit":{"used_percentage":62.8,"resets_at":1740787200,"used_usd":314.12,"limit_usd":500}}}
        """#
        let now = Date(timeIntervalSince1970: 1_738_420_000)
        let report = try #require(StatusLineReport(data: Data(json.utf8), now: now))
        #expect(report.agentSessionID == "abc")
        #expect(report.transcriptPath == "/t/abc.jsonl")
        #expect(report.modelName == "Opus")
        #expect(report.costUSD == 1.25)
        #expect(report.apiSeconds == 2.3)
        #expect(report.contextWindow == 200_000)
        #expect(report.contextPercent == 8)
        #expect(report.plan?.fiveHour == UsageWindow(usedPercent: 23.5, resetsAt: Date(timeIntervalSince1970: 1_738_425_600)))
        #expect(report.plan?.sevenDay?.usedPercent == 100) // clamped
        #expect(report.plan?.spendLimit?.limitUSD == 500)
        #expect(report.plan?.updatedAt == now)

        // Before the first answer, and for API-key accounts, there are no limits.
        let bare = try #require(StatusLineReport(data: Data(#"{"session_id":"abc","rate_limits":{}}"#.utf8)))
        #expect(bare.plan == nil)
        #expect(bare.costUSD == nil)
        #expect(StatusLineReport(data: Data("nope".utf8)) == nil)
    }

    @Test func planUsageMergesAndExpires() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let old = PlanUsage(fiveHour: UsageWindow(usedPercent: 50, resetsAt: t0.addingTimeInterval(100)),
                            sevenDay: UsageWindow(usedPercent: 20, resetsAt: t0.addingTimeInterval(5000)), updatedAt: t0)
        // A report that only mentions the week keeps the five-hour window while it still runs…
        let newer = PlanUsage(sevenDay: UsageWindow(usedPercent: 21, resetsAt: t0.addingTimeInterval(5000)), updatedAt: t0.addingTimeInterval(10))
        let merged = old.merging(newer, now: t0.addingTimeInterval(10))
        #expect(merged.fiveHour?.usedPercent == 50)
        #expect(merged.sevenDay?.usedPercent == 21)
        #expect(merged.updatedAt == newer.updatedAt)
        // …and drops it once it has reset.
        #expect(old.merging(newer, now: t0.addingTimeInterval(200)).fiveHour == nil)
        #expect(old.current(now: t0.addingTimeInterval(200)).fiveHour == nil)
        #expect(old.current(now: t0.addingTimeInterval(200)).sevenDay?.usedPercent == 20)
        #expect(old.current(now: t0) == old)
        #expect(PlanUsage().isEmpty)
        #expect(!old.isEmpty)
    }

    @Test func usePricedInsideTheWeeklyWindow() throws {
        // List prices per million tokens, by model.
        #expect(TokenPrice.rates(model: "claude-opus-5-5-20260101") == TokenPrice.Rates(input: 4, output: 20, cacheRead: 0.2))
        #expect(TokenPrice.rates(model: "claude-fable-5-2").input == 8)
        #expect(TokenPrice.rates(model: "claude-mythos-5-1").cacheRead == 0.25)
        #expect(TokenPrice.rates(model: "claude-fable-5").cacheRead == 1)
        #expect(TokenPrice.rates(model: "claude-opus-5").input == 5)
        #expect(TokenPrice.rates(model: "claude-opus-4-1-20250805").input == 15)
        #expect(TokenPrice.rates(model: "claude-opus-4-20250514").input == 15)
        #expect(TokenPrice.rates(model: "claude-opus-4-8").input == 5)
        #expect(TokenPrice.rates(model: "claude-sonnet-5-5").cacheRead == 0.1)
        #expect(TokenPrice.rates(model: "claude-sonnet-5").cacheRead == 0.2)
        #expect(TokenPrice.rates(model: "claude-sonnet-4-6").input == 3)
        #expect(TokenPrice.rates(model: "claude-haiku-5-5").input == 0.1)
        #expect(TokenPrice.rates(model: "claude-haiku-5-5", promptTokens: 150_000).input == 0.5)
        #expect(TokenPrice.rates(model: "claude-haiku-4-5").output == 5)
        #expect(TokenPrice.rates(model: "something-else").input == 5)
        #expect(TokenPrice.rates(model: "").input == 5)
        // 1M of each on Opus 5.5: input 4, output 20, read 0.2, a 5-minute write 5, a 1-hour write 8.
        let each = 1_000_000
        #expect(abs(TokenPrice.cost(model: "claude-opus-5-5", input: each, output: each, cacheWrite: each, cacheRead: each) - 29.2) < 1e-9)
        #expect(abs(TokenPrice.cost(model: "claude-opus-5-5", input: 0, output: 0, cacheWrite: each, cacheWriteOneHour: 2 * each, cacheRead: 0) - 8) < 1e-9)

        // Only responses stamped inside the window are priced; the token totals count everything.
        let start = try #require(ISO8601DateFormatter().date(from: "2026-11-20T09:00:00Z"))
        var scanner = TranscriptScanner()
        scanner.setWindow(start)
        let lines = [
            TokenUsageTests.line(id: "old", request: "r0", input: each, output: 0, write: 0, read: 0, stamp: "2026-11-20T08:59:59Z"),
            TokenUsageTests.line(id: "m1", request: "r1", input: each, output: 0, write: 0, read: 0, stamp: "2026-11-20T09:00:00Z"),
            // Written again as the response grows: priced once, at its last size.
            TokenUsageTests.line(id: "m1", request: "r1", input: each, output: each, write: 0, read: 0, stamp: "2026-11-21T09:00:00.500Z"),
            TokenUsageTests.line(id: "s1", request: "r2", input: 0, output: each, write: 0, read: 0, model: "claude-sonnet-5-5", sidechain: true, stamp: "2026-11-22T10:00:00Z"),
            #"{"type":"assistant","requestId":"r3","message":{"id":"nostamp","model":"claude-opus-5-5","usage":{"input_tokens":1000000,"output_tokens":0}}}"#,
            #"{"type":"assistant","requestId":"r4","timestamp":"2026-11-22T11:00:00Z","message":{"id":"hour","model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":1000000,"cache_creation":{"ephemeral_1h_input_tokens":1000000,"ephemeral_5m_input_tokens":0}}}}"#,
        ]
        scanner.ingest(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(scanner.usage.input == 3 * each)
        #expect(abs(scanner.windowCost - (4 + 20 + 10 + 8)) < 1e-9)
        // The same window again keeps what was read; another one starts over.
        scanner.setWindow(start)
        #expect(scanner.usage.messages == 5)
        scanner.setWindow(start.addingTimeInterval(3600))
        #expect(scanner.usage.messages == 0 && scanner.windowCost == 0 && scanner.windowStart == start.addingTimeInterval(3600))
        // Without a window nothing is priced.
        var plain = TranscriptScanner()
        plain.ingest(Data((lines[1] + "\n").utf8))
        #expect(plain.windowCost == 0)

        // A file replaced by a shorter one is read again against the same window.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-week-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let conversation = dir.appendingPathComponent("project/conv.jsonl")
        let agents = dir.appendingPathComponent("project/conv/subagents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try Data((lines[1] + "\n" + lines[3] + "\n").utf8).write(to: conversation)
        var file = TranscriptScanner()
        file.setWindow(start)
        file.scan(path: conversation.path)
        #expect(abs(file.windowCost - 14) < 1e-9)
        try Data((lines[1] + "\n").utf8).write(to: conversation)
        file.scan(path: conversation.path)
        #expect(abs(file.windowCost - 4) < 1e-9 && file.windowStart == start)

        // Subagent transcripts sit in a folder named after the conversation; old files are left out of the week.
        try Data().write(to: agents.appendingPathComponent("agent-b.jsonl"))
        try Data().write(to: agents.appendingPathComponent("agent-a.jsonl"))
        try Data().write(to: agents.appendingPathComponent("notes.txt"))
        #expect(TranscriptScanner.subagentTranscripts(of: conversation.path).map { URL(fileURLWithPath: $0).lastPathComponent } == ["agent-a.jsonl", "agent-b.jsonl"])
        #expect(TranscriptScanner.subagentTranscripts(of: "/nowhere/conv.jsonl").isEmpty)
        #expect(TranscriptScanner.subagentTranscripts(of: "/nowhere/conv").isEmpty)
        let stale = dir.appendingPathComponent("project/stale.jsonl")
        try Data().write(to: stale)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-9 * 24 * 3600)], ofItemAtPath: stale.path)
        let recent = TranscriptScanner.transcripts(under: dir.path, modifiedSince: Date().addingTimeInterval(-7 * 24 * 3600))
        #expect(Set(recent.map { URL(fileURLWithPath: $0).lastPathComponent }) == ["conv.jsonl", "agent-a.jsonl", "agent-b.jsonl"])
        #expect(TranscriptScanner.transcripts(under: "/nowhere/at/all", modifiedSince: start).isEmpty)
    }

    @Test func weekIsSplitBetweenSessionsByCost() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000 + 7 * 24 * 3600 + 20)
        let plan = PlanUsage(sevenDay: UsageWindow(usedPercent: 40, resetsAt: reset))
        // To the hour: a reset time that moves by seconds is still the same week.
        #expect(plan.weekStart == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(PlanUsage(sevenDay: UsageWindow(usedPercent: 40, resetsAt: reset.addingTimeInterval(-45))).weekStart == plan.weekStart)
        #expect(plan.weekShare(sessionCost: 5, allCost: 20) == 10)
        #expect(plan.weekShare(sessionCost: 0, allCost: 20) == 0)
        #expect(plan.weekShare(sessionCost: 30, allCost: 20) == 40) // never more than the week itself
        #expect(plan.weekShare(sessionCost: 5, allCost: 0) == nil)
        #expect(PlanUsage(sevenDay: UsageWindow(usedPercent: 40)).weekShare(sessionCost: 5, allCost: 20) == nil)
        #expect(PlanUsage(fiveHour: UsageWindow(usedPercent: 40, resetsAt: reset)).weekStart == nil)
        #expect(TokenFormat.percent(0) == "0%")
        #expect(TokenFormat.percent(0.04) == "<0.1%")
        #expect(TokenFormat.percent(0.26) == "0.3%")
        #expect(TokenFormat.percent(2) == "2%")
        #expect(TokenFormat.percent(9.94) == "9.9%")
        #expect(TokenFormat.percent(9.96) == "10%")
        #expect(TokenFormat.percent(41.4) == "41%")
    }

    @Test func numbersAreFormattedForReading() {
        #expect(TokenFormat.short(0) == "0")
        #expect(TokenFormat.short(999) == "999")
        #expect(TokenFormat.short(1000) == "1k")
        #expect(TokenFormat.short(1234) == "1.2k")
        #expect(TokenFormat.short(48_833) == "48.8k")
        #expect(TokenFormat.short(123_456) == "123k")
        #expect(TokenFormat.short(999_960) == "1M")
        #expect(TokenFormat.short(3_400_000) == "3.4M")
        #expect(TokenFormat.short(1_200_000_000) == "1.2B")
        #expect(TokenFormat.cost(0.256) == "$0.26")
        #expect(TokenFormat.cost(31.4) == "$31")
        let now = Date(timeIntervalSince1970: 0)
        #expect(TokenFormat.until(now, now: now) == "now")
        #expect(TokenFormat.until(now.addingTimeInterval(30), now: now) == "in under a minute")
        #expect(TokenFormat.until(now.addingTimeInterval(45 * 60), now: now) == "in 45m")
        #expect(TokenFormat.until(now.addingTimeInterval(2 * 3600 + 14 * 60), now: now) == "in 2h 14m")
        #expect(TokenFormat.until(now.addingTimeInterval(3 * 86_400 + 4 * 3600), now: now) == "in 3d 4h")
        #expect(TokenFormat.modelName("claude-opus-5-5-20260101") == "Opus 5.5")
        #expect(TokenFormat.modelName("claude-fable-5-2") == "Fable 5.2")
        #expect(TokenFormat.modelName("claude-haiku-5-5[1m]") == "Haiku 5")
        #expect(TokenFormat.modelName("gpt") == "Gpt")
        #expect(TokenFormat.modelName("") == "")
    }

    @Test func theUsersOwnStatusLineIsFound() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("bf-sl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let env = ["HOME": home.path]
        let payload = Data(#"{"workspace":{"project_dir":"\#(project.path)"}}"#.utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == nil)
        try #"{"statusLine":{"type":"command","command":" ~/.claude/line.sh "}}"#.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == "~/.claude/line.sh")
        #expect(UserStatusLine.command(payload: Data(), environment: env) == "~/.claude/line.sh")
        // The project's settings win over the user's.
        try #"{"statusLine":{"type":"command","command":"echo project"}}"#.write(to: project.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == "echo project")
        // Splashdown's own command is never chained to itself.
        try #"{"statusLine":{"type":"command","command":"/x/splashdownctl statusline"}}"#.write(to: project.appendingPathComponent(".claude/settings.local.json"), atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == nil)
        // CLAUDE_CONFIG_DIR relocates the user's settings.
        #expect(UserStatusLine.command(payload: Data(), environment: ["HOME": home.path, "CLAUDE_CONFIG_DIR": project.path + "/.claude"]) == "echo project")
        // Claude Code's switches and an administrator's policy are respected.
        try #"{"statusLine":{"type":"command","command":"echo project"}}"#.write(to: project.appendingPathComponent(".claude/settings.local.json"), atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == "echo project")
        try #"{"disableAllHooks":true,"statusLine":{"type":"command","command":" ~/.claude/line.sh "}}"#.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env) == nil)
        try #"{"statusLine":{"type":"command","command":" ~/.claude/line.sh "}}"#.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        let managed = home.appendingPathComponent("managed.json")
        try #"{"allowManagedHooksOnly":true}"#.write(to: managed, atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env, managedFile: managed.path) == nil)
        try #"{"allowManagedHooksOnly":true,"statusLine":{"type":"command","command":"echo managed"}}"#.write(to: managed, atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env, managedFile: managed.path) == "echo managed")
        try #"{"disableAllHooks":true,"statusLine":{"type":"command","command":"echo managed"}}"#.write(to: managed, atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env, managedFile: managed.path) == nil)
        try #"{"model":"x"}"#.write(to: managed, atomically: true, encoding: .utf8)
        #expect(UserStatusLine.command(payload: payload, environment: env, managedFile: managed.path) == "echo project")
    }

    @Test func claudeSettingsReportTheStatusLine() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(ClaudeHooks.settingsJSON(ctlPath: "/Apps/My Splashdown/splashdownctl").utf8)) as? [String: Any])
        let line = try #require(json["statusLine"] as? [String: Any])
        #expect(line["type"] as? String == "command")
        #expect(line["command"] as? String == "'/Apps/My Splashdown/splashdownctl' statusline")
        let event = HookEvent(json: ["hook_event_name": "Stop", "transcript_path": "/t/x.jsonl"])
        #expect(event?.transcriptPath == "/t/x.jsonl")
    }
}

@Suite struct FolderTreeTests {
    func groups(_ items: [(String, String?)]) -> [String] {
        FolderTree.build(items.map { (id: $0.0, path: $0.1) }, home: "/Users/me").map {
            String(repeating: "  ", count: $0.depth) + $0.label + ($0.ids.isEmpty ? "" : " [" + $0.ids.joined(separator: ",") + "]")
        }
    }

    @Test func sessionsFollowTheFolderStructure() {
        #expect(groups([("a", "/Users/me/Projects/app"), ("b", "/Users/me"), ("c", "/Users/me/Projects/app/site"),
                        ("d", "/Users/me/Projects/api"), ("e", "/Users/me/Projects/app")]) == [
            "~ [b]",
            "  Projects",
            "    api [d]",
            "    app [a,e]",
            "      site [c]",
        ])
    }

    @Test func emptyChainsAreFolded() {
        // One project: a single heading, no ladder of parents.
        #expect(groups([("a", "/Users/me/Projects/app"), ("b", "/Users/me/Projects/app")]) == ["~/Projects/app [a,b]"])
        // Two siblings: their common parent, then each.
        #expect(groups([("a", "/Users/me/work/x/api"), ("b", "/Users/me/work/x/web/src")]) == ["~/work/x", "  api [a]", "  web/src [b]"])
        // Nothing in common but the root.
        #expect(groups([("a", "/opt/tool"), ("b", "/Users/me/x")]) == ["/opt/tool [a]", "~/x [b]"])
        #expect(groups([]) == [])
    }

    @Test func oddPathsAreHandled() {
        #expect(groups([("a", nil), ("b", "relative/path"), ("c", "/private/tmp/x"), ("d", "/tmp/x/"), ("e", "/")]) == [
            "/ [e]", "  tmp/x [c,d]", "No folder [a,b]",
        ])
        let unknown = FolderTree.build([(id: "a", path: nil)])
        #expect(unknown.first?.path == nil)
        // Natural order: 2 before 10.
        #expect(groups([("a", "/w/repo10"), ("b", "/w/repo2"), ("c", "/w/Alpha")]) == ["/w", "  Alpha [c]", "  repo2 [b]", "  repo10 [a]"])
    }

    @Test func projectIconsAreFound() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: "/tmp/bf-icons-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: home) }
        func make(_ path: String, _ bytes: Int = 10) throws {
            let url = home.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: bytes).write(to: url)
        }
        let h = home.path
        // A git repository: found from any folder inside it.
        try make("web/.git/HEAD")
        try make("web/src/deep/file.ts")
        #expect(ProjectIcon.projectRoot(for: h + "/web/src/deep", home: h) == h + "/web")
        #expect(ProjectIcon.find(for: h + "/web/src/deep", home: h) == nil)
        try make("web/public/favicon.ico")
        #expect(ProjectIcon.find(for: h + "/web/src/deep", home: h) == h + "/web/public/favicon.ico")
        try make("web/assets/logo.svg")
        #expect(ProjectIcon.find(for: h + "/web", home: h) == h + "/web/assets/logo.svg")
        try make("web/.splashdown/icon.png")
        #expect(ProjectIcon.find(for: h + "/web", home: h) == h + "/web/.splashdown/icon.png")

        // An Xcode project: the largest picture of the app icon set.
        try make("mac/.git/HEAD")
        try make("mac/App/Assets.xcassets/AppIcon.appiconset/icon_16.png", 10)
        try make("mac/App/Assets.xcassets/AppIcon.appiconset/icon_1024.png", 500)
        try make("mac/App/Assets.xcassets/AppIcon.appiconset/Contents.json", 900)
        try make("mac/node_modules/pkg/AppIcon.appiconset/huge.png", 9000)
        #expect(ProjectIcon.find(for: h + "/mac/App", home: h) == h + "/mac/App/Assets.xcassets/AppIcon.appiconset/icon_1024.png")

        // A packaged icon, an empty file that is not one, and a plain folder without git.
        try make("tool/Resources/Tool.icns")
        try make("tool/icon.png", 0)
        #expect(ProjectIcon.find(for: h + "/tool", home: h) == h + "/tool/Resources/Tool.icns")
        #expect(ProjectIcon.projectRoot(for: h + "/tool/Resources", home: h) == h + "/tool/Resources")

        // The home folder and the root are not projects.
        try make("icon.png")
        #expect(ProjectIcon.find(for: h, home: h) == nil)
        #expect(ProjectIcon.find(for: "/", home: h) == nil)
        #expect(ProjectIcon.find(for: "relative", home: h) == nil)
        #expect(ProjectIcon.find(for: h + "/nothing-here", home: h) == nil)
    }
}
