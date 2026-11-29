import AppKit
import SplashdownCore
import SwiftUI

/// Plan usage at the top, the five heaviest sessions, and the selected session in detail.
struct UsageView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let selected = model.focusedSession
        let selectedAgent = selected.flatMap { StatusDot.agent(model.runtime($0.id), spec: $0) } ?? .claude
        let ranked = model.sessionsByUsage().filter { item in
            StatusDot.agent(model.runtime(item.session.id), spec: item.session) == selectedAgent
        }
        VStack(spacing: 0) {
            PanelHeader(title: "Usage", subtitle: "\(selectedAgent.displayName) usage, all contexts", close: { model.toggle(.tokens) }) { EmptyView() }
            Divider().overlay(Tok.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if selectedAgent == .claude {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            PlanUsageCard(plan: model.snapshot.plan?.current(now: context.date), now: context.date)
                        }
                    }
                    TotalsCard(ranked: ranked, agentName: selectedAgent.displayName)
                    TopSessionsCard(model: model, ranked: ranked)
                    SelectedSessionCard(model: model)
                }
                .padding(12)
            }
        }
        .background(Tok.bg1)
    }
}

/// A horizontal meter. The fill turns amber and then red as a limit gets close.
struct UsageBar: View {
    var fraction: Double
    var color: Color?

    static func tone(_ fraction: Double) -> Color {
        fraction >= 0.9 ? Tok.bad : (fraction >= 0.7 ? Tok.warn : Tok.accent)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Tok.bg3)
                Capsule().fill(color ?? UsageBar.tone(fraction))
                    .frame(width: max(fraction > 0 ? 3 : 0, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 5)
    }
}

struct PlanUsageCard: View {
    var plan: PlanUsage?
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupLabel(text: "Plan usage")
            VStack(alignment: .leading, spacing: 12) {
                if let plan, !plan.isEmpty {
                    if let window = plan.fiveHour { row("Current 5-hour window", window, id: "fiveHour") }
                    if let window = plan.sevenDay { row("This week", window, id: "sevenDay") }
                    if let window = plan.spendLimit {
                        row("Spend limit" + (window.limitUSD.map { " · \(TokenFormat.cost(window.usedUSD ?? 0)) of \(TokenFormat.cost($0))" } ?? ""), window, id: "spend")
                    }
                    Text("Reported by Claude Code \(TextUtil.relativeTime(plan.updatedAt, now: now) == "now" ? "just now" : TextUtil.relativeTime(plan.updatedAt, now: now) + " ago")")
                        .font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 15)).foregroundStyle(Tok.text3)
                        Text("No plan usage yet. It appears once a Claude Code session in Splashdown has answered a prompt, for Claude subscriptions (Pro, Max). API-key accounts have no plan limits to show.")
                            .font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
        }
    }

    func row(_ title: String, _ window: UsageWindow, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text)
                Spacer()
                Text("\(Int(window.usedPercent.rounded()))%")
                    .font(.system(size: 17, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(window.usedPercent >= 70 ? UsageBar.tone(window.usedPercent / 100) : Tok.text)
                Text("used").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
            }
            UsageBar(fraction: window.usedPercent / 100)
            if let reset = window.resetsAt {
                Text("Resets \(TokenFormat.until(reset, now: now)) · \(reset.formatted(date: reset.timeIntervalSince(now) > 20 * 3600 ? .abbreviated : .omitted, time: .shortened))")
                    .font(.system(size: 10.5)).foregroundStyle(Tok.text3)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(Int(window.usedPercent.rounded())) percent used")
        .autoID("tokens.plan.\(id)")
    }
}

struct TotalsCard: View {
    var ranked: [(session: SessionSpec, usage: TokenUsage)]
    var agentName: String = "Claude Code"

    var body: some View {
        let usages = ranked.map(\.usage)
        let total = usages.reduce(0) { $0 + $1.total }
        let costs = usages.compactMap(\.costUSD)
        VStack(alignment: .leading, spacing: 6) {
            GroupLabel(text: "All \(agentName) sessions")
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(TokenFormat.short(total)).font(.system(size: 22, weight: .semibold)).monospacedDigit().foregroundStyle(Tok.text)
                    Text("tokens").font(.system(size: 11.5)).foregroundStyle(Tok.text3)
                    Spacer()
                    if !costs.isEmpty {
                        Text("≈ " + TokenFormat.cost(costs.reduce(0, +))).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text2)
                            .help("What these conversations would cost at API list prices, as estimated by Claude Code. A subscription is not billed this way.")
                    }
                }
                TokenBreakdown(usage: usages.reduce(into: TokenUsage()) { sum, part in
                    sum.input += part.input
                    sum.output += part.output
                    sum.cacheWrite += part.cacheWrite
                    sum.cacheRead += part.cacheRead
                })
                let shares = usages.compactMap(\.weekPercent)
                if !shares.isEmpty {
                    Divider().overlay(Tok.stroke)
                    WeekShareFact(percent: shares.reduce(0, +)).autoID("tokens.all.week")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
        }
    }
}

/// "Share of this week's limit    ≈ 2.3%": how much of the plan's weekly limit went here.
struct WeekShareFact: View {
    var percent: Double

    static let explanation = "An estimate. Claude Code reports one weekly percentage for the whole account; Splashdown splits it between sessions by what each used since the week began, weighted by API list price, out of everything Claude Code used on this Mac. Use on other devices is not seen, so the real share can be smaller."

    var body: some View {
        HStack {
            Text("Share of this week's limit").font(.system(size: 11.5)).foregroundStyle(Tok.text2)
            Spacer()
            Text("≈ " + TokenFormat.percent(percent)).font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text)
        }
        .help(WeekShareFact.explanation)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Share of this week's limit: about \(TokenFormat.percent(percent))")
    }
}

/// Input, output and cache tokens as one stacked bar with a legend.
struct TokenBreakdown: View {
    var usage: TokenUsage

    var parts: [(String, Int, Color)] {
        [("Input", usage.input, Tok.accent), ("Output", usage.output, Tok.violet),
         ("Cache write", usage.cacheWrite, Tok.warn), ("Cache read", usage.cacheRead, Tok.ok)]
    }

    var body: some View {
        let total = max(1, usage.total)
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geo in
                HStack(spacing: 1.5) {
                    ForEach(parts.filter { $0.1 > 0 }, id: \.0) { part in
                        RoundedRectangle(cornerRadius: 2).fill(part.2)
                            .frame(width: max(2, (geo.size.width - 6) * CGFloat(part.1) / CGFloat(total)))
                    }
                }
            }
            .frame(height: 6)
            .background(usage.total == 0 ? Tok.bg3 : Color.clear)
            .clipShape(Capsule())
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(parts, id: \.0) { part in
                    HStack(spacing: 5) {
                        Circle().fill(part.2).frame(width: 6, height: 6)
                        Text(part.0).font(.system(size: 11)).foregroundStyle(Tok.text2)
                        Spacer(minLength: 2)
                        Text(TokenFormat.short(part.1)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text)
                    }
                    .padding(.trailing, 8)
                }
            }
        }
    }
}

struct TopSessionsCard: View {
    @ObservedObject var model: AppModel
    var ranked: [(session: SessionSpec, usage: TokenUsage)]

    var body: some View {
        let top = Array(ranked.prefix(5))
        let most = max(1, top.first?.usage.total ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            GroupLabel(text: "Top sessions")
            VStack(alignment: .leading, spacing: 2) {
                if top.isEmpty {
                    Text("No session has used tokens yet.").font(.system(size: 11.5)).foregroundStyle(Tok.text2).padding(.vertical, 4)
                }
                ForEach(Array(top.enumerated()), id: \.element.session.id) { index, item in
                    TopSessionRow(model: model, rank: index + 1, session: item.session, usage: item.usage, most: most)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 8)
        }
    }
}

struct TopSessionRow: View {
    @ObservedObject var model: AppModel
    var rank: Int
    var session: SessionSpec
    var usage: TokenUsage
    var most: Int
    @State private var hovering = false

    var body: some View {
        let selected = model.focusedSessionID == session.id
        let context = model.workspace.context(session.contextID)
        Button { model.select(session.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("\(rank)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(Tok.text3).frame(width: 10)
                    StatusDot(model: model, session: session)
                    Text(session.name).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).foregroundStyle(Tok.text).lineLimit(1)
                    if let context, model.workspace.contexts.count > 1 {
                        Text(context.name).font(.system(size: 10)).foregroundStyle(Tok.contextColor(context.colorTag)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(TokenFormat.short(usage.total)).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Tok.text)
                    if let percent = usage.weekPercent {
                        Text(TokenFormat.percent(percent)).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text2)
                            .frame(minWidth: 34, alignment: .trailing)
                            .help("About \(TokenFormat.percent(percent)) of this week's limit. " + WeekShareFact.explanation)
                    }
                }
                UsageBar(fraction: Double(usage.total) / Double(most), color: Tok.accent.opacity(0.8)).padding(.leading, 16)
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .background(selected ? Tok.selected : (hovering ? Tok.hover : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Go to \(session.name)")
        .accessibilityLabel("\(rank). \(session.name), \(TokenFormat.short(usage.total)) tokens"
                            + (usage.weekPercent.map { ", about \(TokenFormat.percent($0)) of this week's limit" } ?? ""))
        .autoID("tokens.top.\(rank)")
    }
}

struct SelectedSessionCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GroupLabel(text: "Selected session")
            VStack(alignment: .leading, spacing: 10) {
                if let session = model.focusedSession {
                    let agent = StatusDot.agent(model.runtime(session.id), spec: session)
                    HStack(spacing: 6) {
                        StatusDot(model: model, session: session)
                        Text(session.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tok.text).lineLimit(1)
                        Spacer()
                        if let usage = model.runtime(session.id)?.usage, !usage.model.isEmpty {
                            Pill(text: TokenFormat.modelName(usage.model), color: Tok.violet)
                        }
                    }
                    if let usage = model.runtime(session.id)?.usage, usage.total > 0 || usage.contextPercent != nil {
                        detail(usage)
                    } else {
                        Text(StatusDot.isClaude(model.runtime(session.id), spec: session)
                             ? "No tokens used yet. Numbers appear after Claude's first answer."
                             : agent == .codex
                                ? "No token report found yet. Codex usage appears after its first response."
                                : "\(agent?.displayName ?? "Agent") token usage is not currently available in Splashdown.")
                            .font(.system(size: 11.5)).foregroundStyle(Tok.text2).fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("No session selected.").font(.system(size: 11.5)).foregroundStyle(Tok.text2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
            .autoID("tokens.selected")
        }
    }

    @ViewBuilder func detail(_ usage: TokenUsage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(TokenFormat.short(usage.total)).font(.system(size: 22, weight: .semibold)).monospacedDigit().foregroundStyle(Tok.text)
            Text("tokens").font(.system(size: 11.5)).foregroundStyle(Tok.text3)
            Spacer()
            if let cost = usage.costUSD {
                Text("≈ " + TokenFormat.cost(cost)).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text2)
                    .help("At API list prices, as estimated by Claude Code.")
            }
        }
        TokenBreakdown(usage: usage)
        if let percent = contextPercent(usage) {
            Divider().overlay(Tok.stroke)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Context window").font(.system(size: 12, weight: .medium)).foregroundStyle(Tok.text)
                    Spacer()
                    Text("\(Int(percent.rounded()))% full").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(percent >= 70 ? UsageBar.tone(percent / 100) : Tok.text)
                }
                UsageBar(fraction: percent / 100)
                if let window = usage.contextWindow {
                    Text("\(TokenFormat.short(usage.contextTokens)) of \(TokenFormat.short(window)) tokens").font(.system(size: 10.5)).foregroundStyle(Tok.text3)
                }
            }
        } else if usage.contextTokens > 0 {
            Divider().overlay(Tok.stroke)
            fact("In context window", TokenFormat.short(usage.contextTokens) + " tokens")
        }
        Divider().overlay(Tok.stroke)
        VStack(spacing: 4) {
            if let percent = usage.weekPercent { WeekShareFact(percent: percent).autoID("tokens.selected.week") }
            if usage.messages > 0 { fact("Model responses", "\(usage.messages)") }
            if let seconds = usage.apiSeconds, seconds >= 1 {
                fact("Time the model worked", seconds >= 60 ? "\(Int(seconds) / 60)m \(Int(seconds) % 60)s" : "\(Int(seconds))s")
            }
            fact("Last activity", TextUtil.relativeTime(usage.updatedAt) == "now" ? "just now" : TextUtil.relativeTime(usage.updatedAt) + " ago")
        }
    }

    func contextPercent(_ usage: TokenUsage) -> Double? {
        if let percent = usage.contextPercent { return percent }
        if let window = usage.contextWindow, window > 0, usage.contextTokens > 0 { return min(100, Double(usage.contextTokens) / Double(window) * 100) }
        return nil
    }

    func fact(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Tok.text2)
            Spacer()
            Text(value).font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(Tok.text)
        }
    }
}
