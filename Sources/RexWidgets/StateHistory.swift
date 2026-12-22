import SwiftUI

// What an agent has been doing over time: a timeline of its states, how much
// of it was work, and its last steps, as in Gadwall's panel in Rex. Nobody
// keeps an agent's past states, so the app writes down each change it sees;
// a stretch it wasn't watching stays blank.
//
// The Tail (rex-widgets) has a copy of this file: it shares no code with
// NodKit. Keep the two the same.

/// A state as history draws it.
public struct Stage: Equatable, Sendable {
    public var name: String
    public var symbol: String
    public var color: Color
    /// It wants you: marked on the timeline.
    public var loud: Bool
    public var working: Bool
    public init(name: String, symbol: String, color: Color, loud: Bool = false, working: Bool = false) {
        self.name = name; self.symbol = symbol; self.color = color; self.loud = loud; self.working = working
    }
    public static func == (a: Stage, b: Stage) -> Bool { a.name == b.name }
}

/// From `at`, the agent was in `stage`; nil when nobody was watching.
public struct Step: Equatable, Sendable {
    public var stage: Stage?
    public var at: Date
    public init(stage: Stage?, at: Date) { self.stage = stage; self.at = at }
}

@MainActor
public final class StateHistory: ObservableObject {
    public static let shared = StateHistory()
    @Published public private(set) var logs: [String: [Step]] = [:]
    private static let most = 60

    public init() {}

    /// The app stops watching now (it's going to sleep, or lost the Mac): what
    /// happens until the next `note` is unknown.
    public func pause() { pausedAt = pausedAt ?? Date() }
    private var pausedAt: Date?

    /// Writes down every agent's state that changed.
    public func note(_ now: [(id: String, stage: Stage)], at date: Date = Date()) {
        var next = logs.filter { log in now.contains { $0.id == log.key } }
        for (id, stage) in now {
            var log = next[id] ?? []
            // A moment away with nothing changed is no gap.
            if let pausedAt, let last = log.last, last.stage != nil,
               last.stage != stage || date.timeIntervalSince(pausedAt) > 60 { log.append(Step(stage: nil, at: max(last.at, pausedAt))) }
            if log.last?.stage != stage { log.append(Step(stage: stage, at: date)) }
            if log.count > Self.most { log.removeFirst(log.count - Self.most) }
            next[id] = log
        }
        pausedAt = nil
        if next != logs { logs = next }
    }

    /// For the demo and previews.
    public func set(_ log: [Step], for id: String) { logs[id] = log }

    /// The shortest of these that holds everything written down, so that every
    /// card's timeline covers the same stretch.
    public func span(at now: Date = Date()) -> TimeInterval {
        let oldest = logs.values.compactMap { $0.first?.at }.min() ?? now
        let minutes = [5, 15, 30, 60, 180].first { now.timeIntervalSince(oldest) <= Double($0) * 60 } ?? 180
        return Double(minutes) * 60
    }
}

extension Array where Element == Step {
    /// How much of the time it was watched, since `from`, the agent worked.
    func share(from: Date, to now: Date) -> Double? {
        var work = 0.0, all = 0.0
        for (i, s) in enumerated() {
            guard let stage = s.stage else { continue }
            let length = (i + 1 < count ? self[i + 1].at : now).timeIntervalSince(Swift.max(s.at, from))
            guard length > 0 else { continue }
            all += length
            if stage.working { work += length }
        }
        return all > 0 ? work / all : nil
    }
}

/// The timeline, with the share of time it worked at its end; and, when
/// `steps` is on, its last steps under it. Draws nothing until the agent has
/// done more than one thing.
public struct HistoryView: View {
    var log: [Step]
    var span: TimeInterval
    var steps: Bool
    public init(log: [Step], span: TimeInterval, steps: Bool) { self.log = log; self.span = span; self.steps = steps }

    public var body: some View {
        if log.count > 1 {
            TimelineView(.periodic(from: .now, by: 15)) { ctx in
                let now = Swift.max(ctx.date, log[log.count - 1].at)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        line(now).frame(height: 10)
                        if let share = log.share(from: now.addingTimeInterval(-span), to: now) {
                            Text("\(Int((share * 100).rounded()))%")
                                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                                .help("How much of this time it was working")
                        }
                    }
                    if steps { flow(now) }
                }
            }
            .accessibilityElement()
            .accessibilityLabel(spoken)
        }
    }

    private func line(_ now: Date) -> some View {
        Canvas { g, size in
            let from = now.addingTimeInterval(-span), mid = size.height / 2, width = size.width - 5
            func x(_ d: Date) -> CGFloat { width * Swift.min(1, Swift.max(0, d.timeIntervalSince(from) / span)) }
            func stroke(_ a: CGFloat, _ b: CGFloat, _ color: Color, _ style: StrokeStyle) {
                guard b > a else { return }
                g.stroke(Path { $0.move(to: CGPoint(x: a, y: mid)); $0.addLine(to: CGPoint(x: b, y: mid)) }, with: .color(color), style: style)
            }
            let unseen = StrokeStyle(lineWidth: 1, dash: [1, 4])
            stroke(0, x(log[0].at), .secondary.opacity(0.6), unseen)
            var marks: [(CGFloat, Stage)] = []
            for (i, s) in log.enumerated() {
                let a = x(s.at), b = i + 1 < log.count ? x(log[i + 1].at) : width
                guard let stage = s.stage else { stroke(a, b, .secondary.opacity(0.6), unseen); continue }
                stroke(a, b, stage.color, StrokeStyle(lineWidth: stage.working || stage.loud ? 2 : 1))
                if i == log.count - 1 { marks.append((width, stage)) }
                else if stage.loud, b > 0 { marks.append((a, stage)) }
            }
            for (at, stage) in marks {
                let mark = g.resolve(Text(Image(systemName: stage.symbol)).font(.system(size: 7, weight: .bold)).foregroundStyle(stage.color))
                g.draw(mark, at: CGPoint(x: Swift.max(4, at), y: mid))
            }
        }
    }

    /// ◐ 22m → ◆ 12m → ◐ 16s, as many as fit, the newest always.
    private func flow(_ now: Date) -> some View {
        let seen = log.enumerated().compactMap { i, s in
            s.stage.map { ($0, Self.took((i + 1 < log.count ? log[i + 1].at : now).timeIntervalSince(s.at))) }
        }
        return ViewThatFits(in: .horizontal) {
            ForEach([6, 5, 4, 3, 2, 1], id: \.self) { n in row(Array(seen.suffix(n)), more: seen.count > n) }
        }
    }

    private func row(_ steps: [(Stage, String)], more: Bool) -> some View {
        HStack(spacing: 5) {
            if more { Text("…").foregroundStyle(.tertiary) }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                if i > 0 { Text("→").foregroundStyle(.tertiary) }
                HStack(spacing: 3) {
                    Image(systemName: s.0.symbol).font(.system(size: 7, weight: .bold))
                    Text(s.1).monospacedDigit().fontWeight(s.0.loud ? .semibold : .regular)
                }
                .foregroundStyle(s.0.color)
            }
        }
        .font(.caption2).lineLimit(1).fixedSize()
    }

    private var spoken: String {
        let last = log.suffix(4).compactMap { $0.stage?.name }
        return "Lately: " + last.joined(separator: ", then ")
    }

    static func took(_ seconds: TimeInterval) -> String {
        let s = Swift.max(0, Int(seconds))
        return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h"
    }
}

/// ╭ │ ╰: the thin edge that holds a card together. It starts beside the title.
public struct Brace: Shape {
    public init() {}
    public func path(in r: CGRect) -> Path {
        let top = r.minY + 9, curve: CGFloat = 6
        return Path { p in
            p.move(to: CGPoint(x: r.minX + curve, y: top))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: top + curve), control: CGPoint(x: r.minX, y: top))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - curve))
            p.addQuadCurve(to: CGPoint(x: r.minX + curve, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        }
    }
}

/// A thin line through the states' colors.
public struct RainbowRule: View {
    var colors: [Color]
    public init(_ colors: [Color]) { self.colors = colors }
    public var body: some View {
        HStack(spacing: 0) { ForEach(Array(colors.enumerated()), id: \.offset) { $0.element } }
            .frame(height: 1).accessibilityHidden(true)
    }
}
