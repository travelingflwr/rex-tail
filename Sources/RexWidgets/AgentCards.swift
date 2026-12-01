import AppKit
import SwiftUI

// The Agents widget: plan limits at the top, then agents grouped as Needs you,
// Working and Done. Every card shows its live status, Claude Code's recap and
// the numbers; opening one adds your last ask, the trail of recent status
// lines, and what it touched (PR, ports, branch, files).

struct AgentsWidget: View {
    @ObservedObject var model: AgentsModel
    /// Cards the user opened or closed by hand; the rest follow their state.
    @State private var opened: [String: Bool] = [:]

    var body: some View {
        WidgetCard(title: "Agents", systemImage: "sparkles") {
            if let problem = model.problem {
                Text(problem).foregroundStyle(.secondary)
            } else if model.agents.isEmpty {
                Text("No Claude Code or Codex sessions running in Rex.").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    summary
                    ForEach(groups, id: \.title) { group in
                        GroupHeader(title: group.title, count: group.agents.count)
                        ForEach(group.agents) { agent in
                            AgentCard(agent: agent, open: binding(for: agent)) { model.jump(to: agent) }
                        }
                    }
                }
            }
        }
    }

    private var groups: [(title: String, agents: [AgentInfo])] {
        let needs = model.agents.filter { $0.state == .waiting }
        let working = model.agents.filter { $0.state == .working || $0.state == .unknown }
        let done = model.agents.filter { $0.state == .idle }
        return [("Needs you", needs), ("Working", working), ("Done", done)].filter { !$0.1.isEmpty }
    }

    private func binding(for agent: AgentInfo) -> Binding<Bool> {
        Binding(get: { opened[agent.id] ?? (agent.state == .waiting || agent.state == .working) },
                set: { opened[agent.id] = $0 })
    }

    @ViewBuilder private var summary: some View {
        let costs = model.agents.compactMap { $0.cost?.usd }
        HStack(spacing: 10) {
            if let l = model.limits {
                LimitMeter(label: "Session", percent: l.session, resets: l.sessionResets, tint: .blue)
                LimitMeter(label: "Weekly", percent: l.weekly, resets: l.weeklyResets, tint: .purple)
            }
            if !costs.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Format.money(costs.reduce(0, +))).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    Text("\(model.agents.count) agent\(model.agents.count == 1 ? "" : "s")")
                        .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                }
                .help("What the agents open now have cost so far, at API prices")
            }
        }
        .padding(.bottom, 2)
    }
}

private struct LimitMeter: View {
    let label: String
    let percent: Int
    let resets: Date?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                Text("\(percent)%").monospacedDigit().foregroundStyle(.primary)
                Spacer(minLength: 0)
                if let resets {
                    TimelineView(.periodic(from: .now, by: 60)) { ctx in
                        Text("resets \(Format.duration(resets.timeIntervalSince(ctx.date)))")
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            Meter(fraction: Double(percent) / 100, tint: percent >= 85 ? .orange : tint)
        }
    }
}

private struct GroupHeader: View {
    let title: String
    let count: Int
    var body: some View {
        HStack {
            Text(title.uppercased()).kerning(0.6)
            Spacer()
            Text("\(count)")
        }
        .font(.system(size: 9.5, weight: .semibold))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 2)
        .padding(.top, 6)
    }
}

struct Meter: View {
    let fraction: Double
    var tint: Color = .blue
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint).frame(width: max(2, g.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

struct AgentCard: View {
    let agent: AgentInfo
    @Binding var open: Bool
    let onJump: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            if agent.state == .waiting {
                ask
            } else if agent.state == .working, let msg = agent.stateMessage, !msg.isEmpty {
                Label(msg, systemImage: "play.fill")
                    .labelStyle(LiveLabelStyle())
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
                    .lineLimit(1)
            }
            if let recap = agent.recap {
                Text(recap)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(open ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if agent.hasStats || agent.cost != nil { numbers }
            if open { details }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(agent.state == .waiting ? Color.orange.opacity(0.45) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: onJump)
        .onTapGesture { withAnimation(.easeInOut(duration: 0.15)) { open.toggle() } }
        .help("Click to \(open ? "fold" : "open") · double-click to go to this agent")
    }

    private var background: AnyShapeStyle {
        if agent.state == .waiting { return AnyShapeStyle(Color.orange.opacity(0.10)) }
        return hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quaternary.opacity(0.55))
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            AgentIcon(kind: agent.kind, state: agent.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(agent.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let when = lastChange {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            Text(Format.ago(ctx.date.timeIntervalSince(when)))
                                .font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit()
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let host = agent.hostLabel { parts.append(host) }
        parts.append(agent.sessionLabel)
        if !agent.folder.isEmpty { parts.append(agent.folder) }
        if let b = agent.branch { parts.append(b) }
        var model = agent.modelName ?? agent.model.map(Format.modelName)
        if let e = agent.effort, model != nil { model! += " \(e)" }
        if let model { parts.append(model) }
        if let mode = agent.permissionMode, mode != "default" { parts.append(mode) }
        return parts.joined(separator: " · ")
    }

    private var lastChange: Date? { agent.trail.first?.date ?? agent.started }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(agent.stateMessage?.isEmpty == false ? agent.stateMessage! : "Waiting for you")
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Button("Go to agent", action: onJump)
                .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var numbers: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let fraction = contextFraction {
                HStack(spacing: 6) {
                    Text("ctx").foregroundStyle(.tertiary)
                    Meter(fraction: fraction, tint: fraction > 0.8 ? .orange : .blue)
                    Text(contextText).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 10))
            }
            HStack(spacing: 4) {
                if let started = agent.started {
                    TimelineView(.periodic(from: .now, by: 30)) { ctx in
                        Tile(value: Format.duration(ctx.date.timeIntervalSince(started)), label: "time")
                    }
                }
                if agent.hasStats { Tile(value: "\(agent.turns)", label: "turns") }
                if let c = agent.cost { Tile(value: Format.money(c.usd), label: "cost") }
                if let c = agent.cost, c.linesAdded + c.linesRemoved > 0 {
                    Tile(value: "+\(Format.count(c.linesAdded))", label: "−\(Format.count(c.linesRemoved))",
                         valueColor: .green, labelColor: .red)
                } else if agent.hasStats {
                    Tile(value: Format.tokens(agent.usage.output), label: "out")
                }
            }
        }
    }

    private var contextFraction: Double? {
        if let p = agent.contextPercent { return Double(p) / 100 }
        if let w = agent.contextWindow, w > 0 { return Double(agent.contextTokens) / Double(w) }
        return nil
    }

    private var contextText: String {
        var s = Format.tokens(agent.contextTokens)
        if let w = agent.contextWindow { s += " / \(Format.tokens(w))" }
        else if let p = agent.contextPercent { s += " · \(p)%" }
        return s
    }

    @ViewBuilder private var details: some View {
        if let prompt = agent.lastPrompt, !prompt.isEmpty {
            Section("You asked") {
                Text("“\(prompt.trimmingCharacters(in: .whitespacesAndNewlines))”")
                    .font(.system(size: 11)).italic()
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .padding(.leading, 6)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
            }
        }
        if agent.trail.count > 1 || (agent.trail.count == 1 && agent.state != .working) {
            Section("Trail") { TrailView(trail: Array(agent.trail.prefix(6))) }
        }
        if agent.pr != nil || !agent.ports.isEmpty || !agent.files.isEmpty {
            Section("Touched") {
                FlowChips(agent: agent)
                if !agent.files.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(agent.files.prefix(4), id: \.self) { f in
                            Text(Format.shortPath(f, under: agent.cwd))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                                .help(f)
                        }
                    }
                }
            }
        }
        HStack(spacing: 6) {
            Button("Go to agent", action: onJump)
            if agent.hostLabel == nil, !agent.cwd.isEmpty {
                Button("Open folder") { NSWorkspace.shared.open(URL(fileURLWithPath: agent.cwd)) }
            }
            if let pr = agent.pr, let url = URL(string: pr.url) {
                Button("Open PR") { NSWorkspace.shared.open(url) }
            }
        }
        .controlSize(.small)
        .padding(.top, 2)
    }
}

private struct LiveLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 7))
            configuration.title
        }
    }
}

private struct Section<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).kerning(0.6)
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            content
        }
        .padding(.top, 3)
    }
}

private struct Tile: View {
    let value: String
    let label: String
    var valueColor: Color = .primary
    var labelColor: Color = .secondary
    var body: some View {
        VStack(spacing: 0) {
            Text(value).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(valueColor).monospacedDigit()
            Text(label).font(.system(size: 9)).foregroundStyle(labelColor.opacity(0.8))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.7), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

private struct TrailView: View {
    let trail: [TrailEntry]
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(trail.enumerated()), id: \.offset) { i, e in
                    HStack(spacing: 6) {
                        Circle().fill(i == 0 ? Color.green : Color.secondary.opacity(0.5)).frame(width: 5, height: 5)
                        Text(e.message).lineLimit(1).foregroundStyle(i == 0 ? .primary : .secondary)
                        Spacer(minLength: 4)
                        Text(Format.ago(ctx.date.timeIntervalSince(e.date))).foregroundStyle(.tertiary).monospacedDigit()
                    }
                    .font(.system(size: 10.5))
                }
            }
        }
    }
}

private struct FlowChips: View {
    let agent: AgentInfo
    var body: some View {
        HStack(spacing: 4) {
            if let pr = agent.pr {
                Chip(text: "PR \(pr.short)", symbol: "arrow.triangle.pull", tint: .purple) {
                    if let u = URL(string: pr.url) { NSWorkspace.shared.open(u) }
                }
            }
            ForEach(agent.ports.prefix(3), id: \.self) { port in
                Chip(text: ":\(port)", symbol: "network", tint: .blue) {
                    if agent.hostLabel == nil, let u = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(u) }
                }
            }
        }
    }
}

private struct Chip: View {
    let text: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(text, systemImage: symbol)
                .font(.system(size: 10))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(tint.opacity(0.15), in: Capsule())
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain)
    }
}

extension Format {
    static func money(_ usd: Double) -> String {
        usd >= 100 ? String(format: "$%.0f", usd) : usd >= 10 ? String(format: "$%.1f", usd) : String(format: "$%.2f", usd)
    }

    static func count(_ n: Int) -> String {
        n >= 10_000 ? "\(n / 1000)k" : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }

    static func ago(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "now" : duration(seconds)
    }

    /// "claude-opus-5-5" → "Opus 5.5"
    static func modelName(_ id: String) -> String {
        let parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-")
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " \(version)")
    }

    static func shortPath(_ path: String, under cwd: String) -> String {
        if !cwd.isEmpty, path.hasPrefix(cwd + "/") { return String(path.dropFirst(cwd.count + 1)) }
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
