import AppKit
import SwiftUI

enum AgentKind: String {
    case claude = "Claude Code"
    case codex = "Codex"
    /// Any other program that reports its status to Rex, such as OpenCode or
    /// Pi: its state and status lines, without usage (AgentInfo.app names it).
    case other = "Agent"

    /// Apps whose icon stands for this agent, best match first.
    private var iconBundleIDs: [String] {
        switch self {
        case .claude: ["com.anthropic.claudefordesktop"]
        case .codex: ["com.openai.codex", "com.openai.chat"]
        case .other: []
        }
    }

    var fallbackSymbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .other: "terminal"
        }
    }

    /// The installed app's icon, read from macOS (nothing is bundled).
    var icon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        let icon = iconBundleIDs.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            .first
        Self.iconCache[self] = icon
        return icon
    }

    private static var iconCache: [AgentKind: NSImage?] = [:]
}

enum AgentState: Int, Comparable {
    case waiting = 0, error, done, working, unknown, idle // sort order: needs you first

    static func < (a: AgentState, b: AgentState) -> Bool { a.rawValue < b.rawValue }

    init(rexState raw: String) {
        let s = raw.lowercased()
        if ["wait", "input", "attention", "permission", "approv", "ask", "blocked"].contains(where: s.contains) {
            self = .waiting
        } else if ["error", "fail"].contains(where: s.contains) {
            self = .error
        } else if ["work", "busy", "run", "think", "generat"].contains(where: s.contains) {
            self = .working
        } else if ["done", "complete", "finish"].contains(where: s.contains) {
            self = .done
        } else if ["idle", "ready"].contains(where: s.contains) {
            self = .idle
        } else {
            self = .unknown
        }
    }

    var label: String {
        switch self {
        case .waiting: "Needs you"
        case .error: "Trouble"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        case .unknown: "Running"
        }
    }

    /// ◆ ✖ ● ◐ ○, the shapes Gadwall's panel in Rex and its iPhone app use, so the state
    /// never rests on color alone.
    var symbol: String {
        switch self {
        case .waiting: "diamond.fill"
        case .error: "xmark"
        case .done: "circle.fill"
        case .working, .unknown: "circle.lefthalf.filled"
        case .idle: "circle"
        }
    }

    var color: Color {
        switch self {
        case .waiting: Tone.magenta
        case .error: Tone.red
        case .done: Tone.green
        case .working, .unknown: Tone.yellow
        case .idle: Tone.blue
        }
    }
}

extension AgentState {
    /// For its history.
    var stage: Stage {
        Stage(name: label, symbol: symbol, color: color, loud: self == .waiting || self == .error,
              working: self == .working || self == .unknown)
    }
}

/// The states' colors, the same as NodKit's Theme: Everforest Dark Hard's at
/// night, and deeper ones by day, since its light colors are faint as text.
enum Tone {
    static let magenta = dynamic(0xa83f86, 0xd699b6)
    static let red = dynamic(0xc53b36, 0xe67e80)
    static let green = dynamic(0x5a6b00, 0xa7c080)
    static let yellow = dynamic(0x8a6300, 0xdbbc7f)
    static let blue = dynamic(0x2a6f95, 0x7fbbb3)
    /// Text and shapes on a fill of any of these.
    static let on = dynamic(0xffffff, 0x272e33)

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

// MARK: Views (AgentCards.swift)

/// The agent's app icon with its state's shape as a corner badge.
struct AgentIcon: View {
    let kind: AgentKind
    let state: AgentState

    var body: some View {
        Group {
            if let icon = kind.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
            } else {
                Image(systemName: kind.fallbackSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .frame(width: 26, height: 26)
        .overlay(alignment: .bottomTrailing) {
            StateIcon(state: state, size: 8)
                .padding(2)
                .background(Circle().fill(.background))
                .offset(x: 3, y: 3)
        }
    }
}

struct StateIcon: View {
    let state: AgentState
    var size: CGFloat = 10
    var color: Color?
    @State private var pulse = false

    var body: some View {
        Image(systemName: state.symbol)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(color ?? state.color)
            .opacity(state == .working && pulse ? 0.45 : 1)
            .animation(state == .working ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default,
                       value: pulse)
            .onAppear { pulse = true }
            .accessibilityLabel(state.label)
    }
}

enum Format {
    static func tokens(_ n: Int) -> String {
        switch n {
        case 1_000_000...: String(format: "%.1fM", Double(n) / 1_000_000)
        case 10_000...: "\(n / 1000)k"
        case 1000...: String(format: "%.1fk", Double(n) / 1000)
        default: "\(n)"
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(Int(seconds) / 60, 0)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h \(minutes % 60)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }
}
