import AppKit
import SwiftUI

enum AgentKind: String {
    case claude = "Claude Code"
    case codex = "Codex"

    /// Apps whose icon stands for this agent, best match first.
    private var iconBundleIDs: [String] {
        switch self {
        case .claude: ["com.anthropic.claudefordesktop"]
        case .codex: ["com.openai.codex", "com.openai.chat"]
        }
    }

    var fallbackSymbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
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
    case waiting = 0, working, idle, unknown // sort order: needs you first

    static func < (a: AgentState, b: AgentState) -> Bool { a.rawValue < b.rawValue }

    init(rexState raw: String) {
        let s = raw.lowercased()
        if ["wait", "input", "attention", "permission", "approv", "ask", "blocked"].contains(where: s.contains) {
            self = .waiting
        } else if ["work", "busy", "run", "think", "generat"].contains(where: s.contains) {
            self = .working
        } else if ["idle", "done", "ready", "complete", "finish"].contains(where: s.contains) {
            self = .idle
        } else {
            self = .unknown
        }
    }

    var label: String {
        switch self {
        case .waiting: "Needs you"
        case .working: "Working"
        case .idle: "Idle"
        case .unknown: "Running"
        }
    }

    var color: Color {
        switch self {
        case .waiting: .orange
        case .working: .green
        case .idle: .secondary
        case .unknown: .blue
        }
    }
}

// MARK: Views (AgentCards.swift)

/// The agent's app icon with its status dot as a corner badge.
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
            StatusDot(state: state)
                .padding(1.5)
                .background(Circle().fill(.background))
                .offset(x: 3, y: 3)
        }
    }
}

struct StatusDot: View {
    let state: AgentState
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: 8, height: 8)
            .opacity(state == .working && pulse ? 0.35 : 1)
            .animation(state == .working ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default,
                       value: pulse)
            .onAppear { pulse = true }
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
