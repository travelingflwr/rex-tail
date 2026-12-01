import AppKit
import SwiftUI
import Synchronization

/// What one Rex server is running versus what's available for it.
struct HostVersionInfo: Identifiable, Equatable {
    enum Status: Equatable {
        case checking
        case upToDate
        case restartNeeded           // newer package installed, server still on the old one
        case updateAvailable         // newer package published
        case macUpdateAvailable(String)
        case unknown(String)
        case unreachable
        case working(String)
        case failed(String)

        var isMacUpdate: Bool { if case .macUpdateAvailable = self { return true } else { return false } }
    }

    var id: String { label ?? "local" }
    var label: String?               // nil = this Mac
    var icon: String
    var platform: String?
    var running: String?
    var runningDate: Date?
    var installed: String?
    var latest: String?
    var latestDate: Date?
    var sessions: [String] = []
    var canUpgrade = false           // apt + passwordless sudo
    var canRestart = false           // rex-user.service exists and is what's running
    var restartBlocked: String?      // why Restart is unavailable, when it is
    var hasRexurrect = false
    var strayServer = false          // a Rex server without --tailscale holds the socket, so the service can't start
    var status: Status = .checking
    // This Mac only: the Rex app and its bundled server are versioned separately.
    var appVersion: String?          // "0.1.0 (1754)"
    var serverBuild: String?         // Rex Server.app build, when it's the one running
    var serverPending = false        // a newer server is installed but not running yet

    var name: String { label ?? "This Mac" }
}

/// Tracks Rex versions on this Mac and every Rex host, and runs upgrades.
final class HostsModel: ObservableObject {
    @Published private(set) var hosts: [HostVersionInfo] = []
    @Published private(set) var lastChecked: Date?

    private let queue = DispatchQueue(label: "io.github.travelingflwr.RexTail.hosts", qos: .utility)
    private var versionTimer: Timer?
    private var latestTimer: Timer?
    private var busy = false
    // Facts that change rarely, refreshed with the "latest" check (on `queue`).
    private var facts: [String: RemoteFacts] = [:]
    private var latestBySuiteArch: [String: String] = [:]
    private var latestMacBuild: String?

    private struct RemoteFacts {
        var installed: String?
        var suite: String?
        var arch: String?
        var hasUserUnit = false
        var unitActive = false
        var hasRexurrect = false
        var sudo = false
        var stray = false
    }

    /// Shell that prints the PIDs of this user's Rex servers listening on the
    /// default socket without --tailscale: servers a rex command or another app
    /// autostarted, which keep rex-user.service (and the host's tailnet node)
    /// from starting.
    static let strayServers = #"""
    stray_servers() {
        sock=/run/user/$(id -u)/rex/server.sock
        for pid in $(pgrep -u "$(id -u)" -f "rex server run"); do
            cmd=$(tr '\0' ' ' </proc/"$pid"/cmdline 2>/dev/null) || continue
            case " $cmd " in *" --listen unix://$sock "*|*" --listen $sock "*) ;; *) continue ;; esac
            case "$cmd" in *--tailscale*) continue ;; esac
            echo "$pid"
        done
    }
    stop_stray() {
        for pid in $(stray_servers); do
            echo "==> stopping Rex server $pid, which holds the socket without Tailscale"
            kill -TERM "$pid" 2>/dev/null || true
            i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
            kill -KILL "$pid" 2>/dev/null || true
        done
    }

    """#

    func start() {
        refresh(full: true)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == RexTracker.bundleID else { return }
            // Give the relaunched server a moment to come up before asking it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.refresh(full: false) }
        }
        // Running versions are cheap to ask for; new builds are checked every few hours.
        versionTimer = Timer.scheduledTimer(withTimeInterval: 10 * 60, repeats: true) { [weak self] _ in
            self?.refresh(full: false)
        }
        latestTimer = Timer.scheduledTimer(withTimeInterval: 3 * 60 * 60, repeats: true) { [weak self] _ in
            self?.refresh(full: true)
        }
    }

    func refresh(full: Bool) {
        guard !busy else { return }
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.collect(full: full)
            DispatchQueue.main.async {
                // Keep in-progress upgrade rows as they are.
                let working = Dictionary(uniqueKeysWithValues: self.hosts.filter {
                    if case .working = $0.status { return true }; return false
                }.map { ($0.id, $0) })
                self.hosts = result.map { working[$0.id] ?? $0 }
                if full { self.lastChecked = Date() }
                self.busy = false
            }
        }
    }

    // MARK: Collecting

    private func collect(full: Bool) -> [HostVersionInfo] {
        let listed = (RexCLI.json(["api", "call", "hosts.list"])?["hosts"] as? [[String: Any]] ?? [])
            .compactMap { h -> (String, String)? in
                guard let label = h["label"] as? String else { return nil }
                // A host reached over ssh:// is SSH'd to by that name, not its label.
                let ssh = (h["endpoints"] as? [String] ?? []).first { $0.hasPrefix("ssh://") }
                    .map { String($0.dropFirst(6)) }
                Self.sshNames.withLock { $0[label] = ssh }
                return (label, h["icon"] as? String ?? "server.rack")
            }

        if full {
            latestMacBuild = Self.latestMacBuild()
            var newFacts: [String: RemoteFacts] = [:]
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: listed.count) { i in
                let label = listed[i].0
                if let f = Self.remoteFacts(ssh: Self.sshName(label)) {
                    lock.lock(); newFacts[label] = f; lock.unlock()
                }
            }
            facts = newFacts
            latestBySuiteArch = [:]
            for f in newFacts.values {
                guard let suite = f.suite, let arch = f.arch else { continue }
                let key = "\(suite)/\(arch)"
                if latestBySuiteArch[key] == nil, let v = Self.latestAptVersion(suite: suite, arch: arch) {
                    latestBySuiteArch[key] = v
                }
            }
        }

        var rows = [macRow()]
        var remote = [HostVersionInfo?](repeating: nil, count: listed.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: listed.count) { i in
            let row = remoteRow(label: listed[i].0, icon: listed[i].1)
            lock.lock(); remote[i] = row; lock.unlock()
        }
        rows += remote.compactMap { $0 }
        return rows
    }

    private func macRow() -> HostVersionInfo {
        var row = HostVersionInfo(label: nil, icon: "desktopcomputer")
        let server = RexCLI.json(["api", "call", "server.version"])
        row.platform = (server?["platform"] as? String).map(Self.prettyPlatform)
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RexTracker.bundleID),
              let info = Self.infoPlist(appURL) else {
            row.status = .unknown("Rex app not found")
            return row
        }
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        row.appVersion = "\(short) (\(build))"

        // The server: what's running versus the copy Rex has installed.
        let runningServer = server?["rex_version"] as? String
        row.running = runningServer
        row.runningDate = (server?["built_at"] as? String).flatMap(ISO8601.parse)
        if let path = RexCLI.path, path.contains("/Rex Server.app/") {
            let serverApp = URL(fileURLWithPath: path).deletingLastPathComponent()  // MacOS
                .deletingLastPathComponent().deletingLastPathComponent()           // Rex Server.app
            let installed = Shell.run(path, ["version"]).flatMap {
                String(decoding: $0, as: UTF8.self).split(separator: "\n").first
                    .map { $0.replacingOccurrences(of: "rex ", with: "") }
            }
            row.installed = installed
            if let installed, let runningServer, installed != runningServer {
                row.serverPending = true
            } else {
                row.serverBuild = Self.infoPlist(serverApp)?["CFBundleVersion"] as? String
            }
        }

        row.canUpgrade = Self.macClientID() != nil   // Rex's update actions need the app connected
        row.canRestart = row.canUpgrade
        if let latest = latestMacBuild {
            row.latest = latest
            if Versions.compare(build, latest) == .orderedAscending {
                row.status = .macUpdateAvailable(latest)
            } else {
                row.status = row.serverPending ? .restartNeeded : .upToDate
            }
        } else {
            row.status = row.serverPending ? .restartNeeded : .unknown("Couldn't check for updates")
        }
        return row
    }

    /// Reads an app's Info.plist from disk. `Bundle` caches it for the life of the
    /// process, which would keep showing the old build after Rex updates itself.
    static func infoPlist(_ appURL: URL) -> [String: Any]? {
        NSDictionary(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
    }

    private func remoteRow(label: String, icon: String) -> HostVersionInfo {
        var row = HostVersionInfo(label: label, icon: icon)
        guard let server = RexCLI.json(["-S", label, "api", "call", "server.version"]) else {
            row.status = .unreachable
            // The facts may be hours old, and this is when they matter: a server
            // that took the socket without Tailscale is the usual reason after a
            // restart, and Restart can fix it.
            if let f = Self.remoteFacts(ssh: Self.sshName(label)) {
                row.installed = f.installed
                row.hasRexurrect = f.hasRexurrect
                row.strayServer = f.hasUserUnit && f.stray
                row.canRestart = row.strayServer
            }
            return row
        }
        row.running = server["rex_version"] as? String
        row.platform = (server["platform"] as? String).map(Self.prettyPlatform)
        row.runningDate = row.running.flatMap(Versions.date) ?? (server["built_at"] as? String).flatMap(ISO8601.parse)
        row.sessions = (RexCLI.json(["-S", label, "api", "call", "session.list"])?["sessions"] as? [[String: Any]] ?? [])
            .compactMap { $0["label"] as? String }

        guard let f = facts[label] else {
            row.status = .unknown("No SSH access")
            return row
        }
        row.installed = f.installed
        row.canUpgrade = f.sudo && f.suite != nil
        // Only restart through systemd when systemd is what runs the server;
        // otherwise a second server would start beside the one already running.
        row.canRestart = f.hasUserUnit && f.unitActive
        if f.hasUserUnit && f.stray {
            row.strayServer = true
            row.canRestart = true
        } else if !f.hasUserUnit {
            row.restartBlocked = "This host has no rex-user.service to restart."
        } else if !f.unitActive {
            row.restartBlocked = "Rex here isn't running under rex-user.service (it was started another way), so restarting the service would start a second server. Restart it by hand."
        }
        row.hasRexurrect = f.hasRexurrect
        if let suite = f.suite, let arch = f.arch { row.latest = latestBySuiteArch["\(suite)/\(arch)"] }
        row.latestDate = row.latest.flatMap(Versions.date)

        guard let running = row.running else {
            row.status = .unknown("Unknown version")
            return row
        }
        let newest = [row.latest, row.installed].compactMap { $0 }
            .max { Versions.compare($0, $1) == .orderedAscending }
        if let latest = row.latest, let installed = row.installed,
           Versions.compare(installed, latest) == .orderedAscending {
            row.status = .updateAvailable
        } else if let installed = row.installed, Versions.compare(running, installed) == .orderedAscending {
            row.status = .restartNeeded
        } else if row.installed == nil, let latest = row.latest, Versions.compare(running, latest) == .orderedAscending {
            row.status = .updateAvailable
        } else if newest == nil {
            row.status = .unknown("Couldn't check for updates")
        } else {
            row.status = .upToDate
        }
        return row
    }

    private static let sshNames = Mutex<[String: String]>([:])

    /// The SSH destination for a Rex host: its ssh:// endpoint, else its label in lower case.
    static func sshName(_ label: String) -> String {
        sshNames.withLock { $0[label] } ?? label.lowercased()
    }

    private static func remoteFacts(ssh host: String) -> RemoteFacts? {
        let script = strayServers + #"""
        printf 'installed=%s\n' "$(dpkg-query -W -f='${Version}' rex 2>/dev/null)"
        printf 'suite=%s\n' "$(sed -n 's/^Suites: *//p' /etc/apt/sources.list.d/rex.sources 2>/dev/null | head -1)"
        printf 'arch=%s\n' "$(dpkg --print-architecture 2>/dev/null)"
        systemctl --user cat rex-user.service >/dev/null 2>&1 && echo unit=yes
        systemctl --user is-active --quiet rex-user.service && echo active=yes
        systemctl --user cat rexurrect-autosave.service >/dev/null 2>&1 && echo rexurrect=yes
        sudo -n true 2>/dev/null && echo sudo=yes
        [ -n "$(stray_servers)" ] && echo stray=yes
        exit 0
        """#
        let r = Shell.ssh(host, script: script)
        guard r.ok else { return nil }
        var f = RemoteFacts()
        for line in r.output.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[1].isEmpty else { continue }
            switch parts[0] {
            case "installed": f.installed = parts[1]
            case "suite": f.suite = parts[1]
            case "arch": f.arch = parts[1]
            case "unit": f.hasUserUnit = true
            case "active": f.unitActive = true
            case "rexurrect": f.hasRexurrect = true
            case "sudo": f.sudo = true
            case "stray": f.stray = true
            default: break
            }
        }
        return f
    }

    /// The newest `rex` in Superlogical's apt repository for a channel and CPU.
    private static func latestAptVersion(suite: String, arch: String) -> String? {
        guard let url = URL(string: "https://pkgs.superlogical.com/rex/apt/dists/\(suite)/main/binary-\(arch)/Packages"),
              let data = try? Data(contentsOf: url) else { return nil }
        var inRex = false
        var versions: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("Package: ") { inRex = line == "Package: rex" }
            else if inRex, line.hasPrefix("Version: ") { versions.append(String(line.dropFirst(9))) }
        }
        return versions.max { Versions.compare($0, $1) == .orderedAscending }
    }

    /// The newest build in the update feed the installed Rex app uses.
    private static func latestMacBuild() -> String? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RexTracker.bundleID),
              let feed = infoPlist(appURL)?["SUFeedURL"] as? String,
              let url = URL(string: feed), let data = try? Data(contentsOf: url) else { return nil }
        let xml = String(decoding: data, as: UTF8.self)
        let regex = try! NSRegularExpression(pattern: #"<sparkle:version>([^<]+)</sparkle:version>|sparkle:version="([^"]+)""#)
        let builds = regex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml)).compactMap { m -> String? in
            for i in 1...2 where m.range(at: i).location != NSNotFound {
                return Range(m.range(at: i), in: xml).map { String(xml[$0]) }
            }
            return nil
        }
        return builds.max { Versions.compare($0, $1) == .orderedAscending }
    }

    private static func prettyPlatform(_ p: String) -> String {
        p.replacingOccurrences(of: "darwin", with: "macOS").replacingOccurrences(of: "_", with: " ")
    }

    // MARK: Upgrading

    /// What an Upgrade or Restart will do, said once for both ways of asking.
    private struct Plan {
        var upgrading: Bool
        var target: String?
        var title: String       // "Upgrade Rex on Mallard?"
        var action: String      // "Upgrade"
        var versions: String    // "Running … → New …"
        var steps: [String]
        var sessionsNote: String?
    }

    private func plan(_ host: HostVersionInfo, label: String) -> Plan {
        let upgrading = host.status == .updateAvailable
        let target = upgrading ? host.latest : host.installed
        var steps: [String] = []
        if upgrading { steps.append("install the newer rex package with apt (sudo)") }
        if host.hasRexurrect { steps.append("save your sessions with rexurrect") }
        steps.append(host.strayServer
            ? "stop the Rex server that took this host's socket without Tailscale, so rex-user.service can start (its sessions will close)"
            : "stop any Rex server that takes this host's socket without Tailscale during the restart")
        steps.append("restart rex-user.service, the Rex server your Mac connects to")
        var note: String?
        if !host.sessions.isEmpty {
            note = "Open sessions on \(label): \(host.sessions.joined(separator: ", ")). Rex brings them back after the restart, but what's running in them stops; Rex resumes Claude Code and Codex."
        }
        return Plan(upgrading: upgrading, target: target,
                    title: upgrading ? "Upgrade Rex on \(label)?" : "Restart Rex on \(label)?",
                    action: upgrading ? "Upgrade" : "Restart",
                    versions: "Running \(Versions.describe(host.running)) → New \(Versions.describe(target))",
                    steps: steps, sessionsNote: note)
    }

    /// Asks first, then upgrades (or restarts) Rex on a remote host over SSH.
    /// The question goes to Rex's command palette, so it reaches every Rex app
    /// you have open (Mac, iPad, phone) and the first answer wins. When no Rex
    /// app can show it, it's asked here with a dialog instead.
    func confirmAndUpgrade(_ host: HostVersionInfo) {
        guard let label = host.label else { return confirmMac(host) }
        let p = plan(host, label: label)
        // Its own thread: the answer can take minutes, and the hosts queue
        // keeps refreshing the widget meanwhile.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            switch Self.askInRex(p, label: label) {
            case .picked("go"):
                DispatchQueue.main.async { self?.run(host, upgrading: p.upgrading, target: p.target) }
            case .picked, .cancelled:
                return
            case .unavailable:
                DispatchQueue.main.async { self?.askHere(host, p) }
            }
        }
    }

    /// The palette version: the action first (Return takes it), then each step
    /// as a row so it's all in view, then Cancel. Choosing a step row asks again.
    private static func askInRex(_ p: Plan, label: String) -> RexPrompt.Answer {
        var items = [RexPrompt.Item(id: "go", title: "\(p.action) Rex on \(label)", subtitle: p.versions, icon: "server")]
        for (i, step) in p.steps.enumerated() {
            items.append(.init(id: "step\(i)", title: step, icon: "gear", detail: "\(i + 1)/\(p.steps.count)"))
        }
        if let note = p.sessionsNote { items.append(.init(id: "sessions", title: note, icon: "terminal")) }
        items.append(.init(id: "cancel", title: "Cancel"))
        for _ in 0..<5 {
            let a = RexPrompt.pick(title: p.title, placeholder: "\(p.action) or Cancel", items: items)
            if case .picked(let id) = a, id != "go", id != "cancel" { continue }
            return a
        }
        return .cancelled
    }

    private func askHere(_ host: HostVersionInfo, _ p: Plan) {
        guard let label = host.label else { return }
        let alert = NSAlert()
        alert.messageText = p.title
        var info = [p.versions.replacingOccurrences(of: " → ", with: "\n")]
        info.append("Over SSH to \(Self.sshName(label)), this will:\n" + p.steps.map { "• " + $0 }.joined(separator: "\n"))
        if let note = p.sessionsNote { info.append(note) }
        alert.informativeText = info.joined(separator: "\n\n")
        alert.addButton(withTitle: p.action)
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = p.sessionsNote == nil ? .informational : .warning
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(host, upgrading: p.upgrading, target: p.target)
    }

    private func run(_ host: HostVersionInfo, upgrading: Bool, target: String?) {
        guard let label = host.label else { return }
        setStatus(host.id, .working(upgrading ? "Upgrading…" : "Restarting…"))
        queue.async { [weak self] in
            var script = "set -e\n"
            if upgrading {
                script += """
                echo '==> apt-get update'
                sudo -n apt-get update -qq
                echo '==> apt-get install rex'
                sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --only-upgrade rex

                """
            }
            if host.hasRexurrect {
                script += "echo '==> saving sessions'\nsystemctl --user start rexurrect-autosave.service || true\n"
            }
            // Restarting leaves a moment with no server, and a rex command or an
            // app can autostart one without Tailscale in it. Stop the service,
            // clear any such server, start it, and check it took the socket.
            script = Self.strayServers + script
            script += """
            echo '==> restarting rex-user.service'
            systemctl --user stop rex-user.service
            stop_stray
            systemctl --user reset-failed rex-user.service 2>/dev/null || true
            systemctl --user start rex-user.service
            sleep 3
            if ! systemctl --user is-active --quiet rex-user.service; then
                stop_stray
                systemctl --user reset-failed rex-user.service 2>/dev/null || true
                systemctl --user start rex-user.service
                sleep 3
                systemctl --user is-active --quiet rex-user.service || { echo "rex-user.service didn't start: $(journalctl --user -u rex-user.service -n 1 -o cat 2>/dev/null)" >&2; exit 1; }
            fi

            """

            let r = Shell.ssh(Self.sshName(label), script: script)
            guard r.ok else {
                let reason = (r.error.split(separator: "\n").last.map(String.init) ?? "")
                    .trimmingCharacters(in: .whitespaces)
                self?.finish(host.id, .failed(reason.isEmpty ? "Failed (exit \(r.status))" : reason))
                return
            }
            // Wait for the server to come back on the tailnet with the new version.
            self?.setStatus(host.id, .working("Waiting for \(label)…"))
            for _ in 0..<30 {
                Thread.sleep(forTimeInterval: 2)
                if let v = RexCLI.json(["-S", label, "api", "call", "server.version"])?["rex_version"] as? String,
                   target == nil || Versions.compare(v, target!) != .orderedAscending {
                    self?.finish(host.id, nil)
                    return
                }
            }
            self?.finish(host.id, .failed("\(label) didn't come back on the new version"))
        }
    }

    // MARK: This Mac

    /// The Rex app on this Mac, as Rex lists it, so its update and server
    /// actions can be sent to it with `rex -C`.
    static func macClientID() -> String? {
        guard let list = RexCLI.json(["client", "ls", "--json"])?["clients"] as? [[String: Any]] else { return nil }
        return list.first { c in
            let info = c["info"] as? [String: Any]
            return info?["kind"] as? String == "app" && info?["platform"] as? String == "macos"
                && c["connection_state"] as? String == "connected"
        }?["client_id"] as? String
    }

    /// The app's build, read back from Rex's client list once it reconnects.
    private static func macClientBuild() -> String? {
        guard let id = macClientID(),
              let list = RexCLI.json(["client", "ls", "--json"])?["clients"] as? [[String: Any]],
              let version = (list.first { $0["client_id"] as? String == id }?["info"] as? [String: Any])?["version"] as? String,
              let open = version.firstIndex(of: "("), let close = version.firstIndex(of: ")") else { return nil }
        return String(version[version.index(after: open)..<close])
    }

    private enum MacStep: String { case both = "go_both", app = "go_app", server = "go_server" }

    /// On the Mac, Rex updates itself, and its server is a separate program
    /// that only picks up a new version when it restarts. So this offers
    /// either or both, through the app's own actions rather than SSH.
    private func confirmMac(_ host: HostVersionInfo) {
        var appTarget: String?
        if case .macUpdateAvailable(let b) = host.status { appTarget = b }
        let app = host.appVersion ?? "?"
        var items: [RexPrompt.Item] = []
        if let b = appTarget {
            items.append(.init(id: MacStep.both.rawValue, title: "Update the app, then restart the server",
                               subtitle: "App \(app) → build \(b), then the server picks up its new version", icon: "package"))
            items.append(.init(id: MacStep.app.rawValue, title: "Update the app only",
                               subtitle: "Rex relaunches; your terminals keep running", icon: "package"))
        }
        items.append(.init(id: MacStep.server.rawValue,
                           title: host.serverPending ? "Restart the server onto its new version" : "Restart the server",
                           subtitle: host.serverPending ? "A newer server is installed and waiting" : "Stops and starts the Rex server on this Mac",
                           icon: "server"))
        items.append(.init(id: "note", title: "Restarting the server closes every terminal on this Mac, agents included; Rex brings the sessions back and resumes Claude Code and Codex",
                           icon: "terminal"))
        items.append(.init(id: "cancel", title: "Cancel"))
        let title = appTarget != nil ? "Update Rex on this Mac?" : "Restart Rex's server on this Mac?"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var answer: RexPrompt.Answer = .cancelled
            for _ in 0..<5 {
                answer = RexPrompt.pick(title: title, placeholder: "Choose, or Cancel", items: items)
                if case .picked(let id) = answer, MacStep(rawValue: id) == nil, id != "cancel" { continue }
                break
            }
            switch answer {
            case .picked(let id):
                if let step = MacStep(rawValue: id) { DispatchQueue.main.async { self?.runMac(host, step, appTarget: appTarget) } }
            case .cancelled:
                return
            case .unavailable:
                DispatchQueue.main.async { self?.askMacHere(host, appTarget: appTarget) }
            }
        }
    }

    private func askMacHere(_ host: HostVersionInfo, appTarget: String?) {
        let alert = NSAlert()
        var choices: [MacStep] = []
        if let b = appTarget {
            alert.messageText = "Update Rex on this Mac?"
            alert.informativeText = "App \(host.appVersion ?? "?") → build \(b). Rex relaunches and your terminals keep running.\n\nRestarting the server as well closes every terminal on this Mac, agents included; Rex brings the sessions back and resumes Claude Code and Codex."
            alert.addButton(withTitle: "Update and Restart Server"); choices.append(.both)
            alert.addButton(withTitle: "Update App Only"); choices.append(.app)
        } else {
            alert.messageText = "Restart Rex's server on this Mac?"
            alert.informativeText = "This closes every terminal on this Mac, agents included; Rex brings the sessions back and resumes Claude Code and Codex."
            alert.addButton(withTitle: "Restart Server"); choices.append(.server)
        }
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        let i = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard i >= 0, i < choices.count else { return }
        runMac(host, choices[i], appTarget: appTarget)
    }

    private func runMac(_ host: HostVersionInfo, _ step: MacStep, appTarget: String?) {
        setStatus(host.id, .working(step == .server ? "Restarting server…" : "Updating…"))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if step != .server {
                guard let id = Self.macClientID() else { self?.finish(host.id, .failed("The Rex app isn't connected")); return }
                // client.update.install downloads the update itself if needed. It is
                // refused while the updater is busy (checking or downloading on its
                // own), so wait that out first.
                for _ in 0..<60 {
                    let phase = RexCLI.json(["-C", id, "do", "client.update.status"])?["phase"] as? String
                    if phase == nil || !["checking", "downloading", "extracting", "installing"].contains(phase!) { break }
                    Thread.sleep(forTimeInterval: 2)
                }
                // Relaunches the app, so the call may end without an answer.
                let r = RexCLI.runLong(["--timeout", "300s", "-C", id, "do", "client.update.install"])
                if !r.ok, r.error.contains("in progress") {
                    Thread.sleep(forTimeInterval: 5)
                    _ = RexCLI.runLong(["--timeout", "300s", "-C", id, "do", "client.update.install"])
                }
                self?.setStatus(host.id, .working("Waiting for Rex…"))
                var back = false
                for _ in 0..<150 {   // up to 5 minutes to download, install and relaunch
                    Thread.sleep(forTimeInterval: 2)
                    if let b = Self.macClientBuild(), appTarget == nil || Versions.compare(b, appTarget!) != .orderedAscending {
                        back = true; break
                    }
                }
                guard back else { self?.finish(host.id, .failed("Rex didn't come back on build \(appTarget ?? "new")")); return }
                if step == .app { self?.finish(host.id, nil); return }
                Thread.sleep(forTimeInterval: 3)   // let the relaunched app settle
            }
            guard let id = Self.macClientID() else { self?.finish(host.id, .failed("The Rex app isn't connected")); return }
            self?.setStatus(host.id, .working("Restarting server…"))
            _ = RexCLI.runLong(["--timeout", "60s", "-C", id, "do", "client.server.restart"])
            for _ in 0..<45 {
                Thread.sleep(forTimeInterval: 2)
                // --autostart=false: a poll must not start a server of its own.
                if RexCLI.json(["--autostart=false", "api", "call", "server.version"]) != nil, Self.macClientID() != nil {
                    self?.finish(host.id, nil); return
                }
            }
            self?.finish(host.id, .failed("The server didn't come back"))
        }
    }

    /// Runs the Update Everything… action (update_all.lua in Rex's config):
    /// updates on this Mac and every machine, in a session of their own, which
    /// it then opens in the Rex app.
    func updateEverything() {
        NSRunningApplication.runningApplications(withBundleIdentifier: RexTracker.bundleID).first?.activate()
        DispatchQueue.global(qos: .userInitiated).async {
            // Run it as the Rex app on this Mac (-C), so the session.select it
            // queues for its new session goes to that app.
            let r: Shell.Result
            if let client = Self.macClientID() {
                r = RexCLI.runLong(["--timeout", "30s", "do", "-C", client, "update_all"])
            } else {
                r = Shell.Result(status: 1, output: "", error: "The Rex app on this Mac isn't connected.")
            }
            if !r.ok {
                let why = r.error.trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = "Couldn't start Update Everything"
                    alert.informativeText = why.isEmpty ? "Is update_all.lua loaded from Rex's init.lua?" : why
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                }
            }
        }
    }

    private func setStatus(_ id: String, _ status: HostVersionInfo.Status) {
        DispatchQueue.main.async {
            guard let i = self.hosts.firstIndex(where: { $0.id == id }) else { return }
            self.hosts[i].status = status
        }
    }

    /// Ends an upgrade: shows a failure, or re-checks everything on success.
    private func finish(_ id: String, _ failure: HostVersionInfo.Status?) {
        if let failure {
            setStatus(id, failure)
        } else {
            setStatus(id, .checking)
            DispatchQueue.main.async { self.refresh(full: true) }
        }
    }
}

/// Debian-style version comparison, enough for Rex's version strings.
enum Versions {
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        // The server says 0.1.0-snapshot.2813 and apt says 0.1.0~alpha.2813 for
        // the same build, so compare those by base version, then build number.
        if let x = numbered(a), let y = numbered(b) {
            let base = compare(x.base, y.base)
            if base != .orderedSame { return base }
            return x.build == y.build ? .orderedSame : (x.build < y.build ? .orderedAscending : .orderedDescending)
        }
        let ta = tokens(a), tb = tokens(b)
        for i in 0..<max(ta.count, tb.count) {
            let x = i < ta.count ? ta[i] : nil
            let y = i < tb.count ? tb[i] : nil
            if x == y { continue }
            guard let x else { return y == "~" ? .orderedDescending : .orderedAscending }
            guard let y else { return x == "~" ? .orderedAscending : .orderedDescending }
            if x == "~" { return .orderedAscending }
            if y == "~" { return .orderedDescending }
            if let nx = Int(x), let ny = Int(y) { return nx < ny ? .orderedAscending : .orderedDescending }
            return x < y ? .orderedAscending : .orderedDescending
        }
        return .orderedSame
    }

    private static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var current = ""
        var digits: Bool?
        for ch in s {
            if ch == "~" {
                if !current.isEmpty { out.append(current) }
                out.append("~"); current = ""; digits = nil
                continue
            }
            guard ch.isLetter || ch.isNumber else {
                if !current.isEmpty { out.append(current) }
                current = ""; digits = nil
                continue
            }
            let isDigit = ch.isNumber
            if digits != nil && digits != isDigit { out.append(current); current = "" }
            current.append(ch); digits = isDigit
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Numbered builds: 0.1.0-snapshot.2813 (server) or 0.1.0~alpha.2813 (apt).
    static func numbered(_ v: String) -> (base: String, build: Int)? {
        guard let m = v.wholeMatch(of: #/(\d+\.\d+\.\d+)[-~][a-z]+\.(\d+)/#), let n = Int(m.2) else { return nil }
        return (String(m.1), n)
    }

    /// Snapshot builds are numbered by their Unix build time: 0.0.<seconds>-g<commit>.
    static func date(_ version: String) -> Date? {
        let parts = version.split(separator: ".")
        guard parts.count >= 3, parts[0] == "0", parts[1] == "0",
              let seconds = Double(parts[2].prefix { $0.isNumber }), seconds > 1_600_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func describe(_ version: String?) -> String {
        guard let version else { return "unknown" }
        if let d = date(version) { return "\(d.formatted(date: .abbreviated, time: .shortened)) build (\(version))" }
        if let n = numbered(version) { return "build \(n.build)" }
        return version
    }
}

// MARK: Views

struct HostsWidget: View {
    @ObservedObject var model: HostsModel

    var body: some View {
        WidgetCard(title: "Rex Hosts", systemImage: "server.rack") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(model.hosts) { host in
                    HostRow(host: host) { model.confirmAndUpgrade(host) }
                }
                HStack {
                    if let checked = model.lastChecked {
                        Text("Checked \(checked.formatted(date: .omitted, time: .shortened))")
                    }
                    Spacer()
                    Button {
                        model.updateEverything()
                    } label: {
                        Label("Update Everything", systemImage: "square.and.arrow.down.on.square")
                    }
                    .buttonStyle(.borderless)
                    .help("Run Update Everything… in Rex: updates here and on every machine")
                    Button {
                        model.refresh(full: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Check for new Rex builds now")
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.top, 2)
            }
        }
    }
}

struct HostRow: View {
    let host: HostVersionInfo
    let onAction: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: host.icon)
                .font(.system(size: 13))
                .frame(width: 20)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(host.name).font(.system(size: 12, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(host.serverPending ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
        .padding(.vertical, 4)
        .help(tooltip)
        .contextMenu {
            if host.label == nil, host.canRestart {
                Button(host.status.isMacUpdate ? "Update or Restart…" : "Restart Server…", action: onAction)
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if host.label == nil {
            // The platform is obvious for this Mac; leave room for the versions.
            return host.appVersion.map { "App \($0)" } ?? ""
        } else if let d = host.runningDate {
            parts.append("\(d.formatted(.dateTime.month(.abbreviated).day())) build")
        }
        if let p = host.platform { parts.append(p) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var trailing: some View {
        switch host.status {
        case .checking:
            ProgressView().controlSize(.mini)
        case .upToDate:
            Label("Up to date", systemImage: "checkmark.circle.fill")
                .labelStyle(.iconOnly)
                .foregroundStyle(.green)
        case .restartNeeded:
            actionButton("Restart", enabled: host.canRestart)
        case .updateAvailable:
            VStack(alignment: .trailing, spacing: 2) {
                actionButton("Upgrade", enabled: host.canUpgrade && host.canRestart)
                if let behind = behindText { Text(behind).font(.system(size: 9.5)).foregroundStyle(.orange) }
            }
        case .macUpdateAvailable(let build):
            VStack(alignment: .trailing, spacing: 2) {
                actionButton("Update", enabled: host.canUpgrade)
                Text("build \(build)").font(.system(size: 9.5)).foregroundStyle(.orange)
            }
        case .unknown(let why):
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help(why)
        case .unreachable where host.strayServer:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                actionButton("Restart", enabled: host.canRestart)
            }
        case .unreachable:
            Image(systemName: "wifi.slash").foregroundStyle(.secondary)
        case .working(let what):
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(what).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        case .failed(let why):
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                actionButton("Retry", enabled: true)
            }
            .help(why)
        }
    }

    private func actionButton(_ title: String, enabled: Bool) -> some View {
        Button(title, action: onAction)
            .controlSize(.small)
            .disabled(!enabled)
    }

    private var behindText: String? {
        guard let running = host.runningDate, let latest = host.latestDate else { return nil }
        let days = Int(latest.timeIntervalSince(running) / 86400)
        return days >= 1 ? "\(days)d behind" : "behind"
    }

    /// This Mac's second line: the server version, which updates separately from the app.
    private var detail: String? {
        guard host.label == nil, host.running != nil else { return nil }
        let date = host.runningDate.map { "\($0.formatted(.dateTime.month(.abbreviated).day())) build" }
        if host.serverPending { return "Server \(date ?? "old build") · new one waiting on restart" }
        if let build = host.serverBuild { return "Server \(build)" + (date.map { " · \($0)" } ?? "") }
        return date.map { "Server \($0)" }
    }

    private var tooltip: String {
        var lines = ["Running: \(Versions.describe(host.running))"]
        if host.label != nil {
            lines.append("Installed: \(Versions.describe(host.installed))")
            lines.append("Latest: \(Versions.describe(host.latest))")
            if !host.sessions.isEmpty { lines.append("Sessions: \(host.sessions.joined(separator: ", "))") }
        } else {
            lines = ["App: \(host.appVersion ?? "unknown")",
                     "Server running: \(Versions.describe(host.running))",
                     "Server installed: \(Versions.describe(host.installed))"]
            if let latest = host.latest { lines.append("Latest app build: \(latest). Rex updates itself on the Mac.") }
        }
        switch host.status {
        case .restartNeeded:
            lines.append("A newer Rex is installed but the server hasn't restarted onto it.")
            if !host.canRestart { lines.append(host.restartBlocked ?? "Restart isn't available on this host.") }
        case .updateAvailable where !(host.canUpgrade && host.canRestart):
            lines.append(host.restartBlocked ?? "Upgrade needs apt with passwordless sudo and rex-user.service on this host.")
        case .failed(let why): lines.append("Last attempt failed: \(why)")
        case .unknown(let why): lines.append(why)
        case .unreachable where host.strayServer:
            lines.append("Another Rex server took this host's socket without Tailscale (a rex command or an app started it), so rex-user.service can't start. Restart stops it and starts the service.")
        case .unreachable: lines.append("Rex on this host isn't answering.")
        default: break
        }
        return lines.joined(separator: "\n")
    }
}
