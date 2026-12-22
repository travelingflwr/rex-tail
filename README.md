<p align="center"><img src="assets/logo.svg" alt="Rex's Tail logo: a dino tail mounted on a steel plate" width="160"></p>

# Rex's Tail

A widget panel that docks to the right side of the Rex terminal window on macOS.

Rex's Tail is a separate, independent app, not made by Superlogical. It doesn't modify, patch or inject anything into Rex. It follows Rex's window using the macOS Accessibility API and gets its data from Rex's public `rex` command-line tool.

## Widgets

- **Weather.** Current conditions for your Mac's location from [Open-Meteo](https://open-meteo.com), which is free and needs no API key.
- **Agents.** Every Claude Code and Codex session running in a Rex pane, on this Mac and on any Rex host you're connected to, and any other agent that reports its status to Rex (OpenCode, Pi and so on; status only). They're grouped by state, with the same shapes and colors as Gadwall's panel in Rex: ◆ needs you, ✖ trouble, ● done, ◐ working, ○ idle. Each Claude Code and Codex card shows:
  - how long it has been running
  - the number of turns
  - context size and output tokens; hover for the full token breakdown
  - a timeline of its states since the Tail started, how much of that time it was working, and its last steps

  Click a card to open it, and double-click to jump to that pane.
- **Hosts.** The Rex version on this Mac and on each Rex host: what's running, what's installed, and whether a newer release is out. Where a host allows it, **Upgrade** installs the newer `rex` package and **Restart** restarts its Rex server. Both always ask first and list exactly what they'll do (see How it works). The question goes to Rex's command palette, so it reaches every Rex app you have open, on the Mac, an iPad or a phone, and the first answer wins. When no Rex app can show it yet, Rex's Tail asks with a dialog on the Mac instead. **Update Everything** at the bottom runs the Update Everything… action from your Rex config (`update_all.lua`) as the Rex app on this Mac, which opens the run in its own session.

## How it works

- **Docking.** The panel is a borderless window placed beside Rex's main window. When it appears, it narrows Rex just enough to fit and gives the width back when hidden. It follows Rex across moves, resizes, Spaces and full screen. When Rex isn't the app in front (another app is active, or Rex is hidden, minimized, quit or on another Space), the panel becomes a drawer: a slim handle on the right edge of the screen. Point at the handle and the panel slides out over other apps; move away and it slides back. It re-docks when Rex comes back.
- **Local agents.** Rex reports each pane's foreground program and status. Token usage comes from the agents' own logs: `~/.claude/projects/…/<session>.jsonl` for Claude Code and `~/.codex/sessions/…/rollout-*.jsonl` for Codex.
- **Remote agents.** Status comes from `rex -S <host>`. For token usage, Rex's Tail keeps one SSH connection per host and runs `Resources/agent_reader.py` there. The script only reads the agent logs and returns summary numbers. It's sent over the connection each time, so nothing is installed on the remote machine. The SSH alias must be the Rex host label in lowercase, and key-based login must work without a prompt (`BatchMode=yes`).

- **Hosts.** This Mac's versions come from the Rex app on disk, and the newest release from the app's own update feed. A remote host is checked over SSH, the same way as remote agents: the installed `rex` package, its apt channel, and whether it runs as `rex-user.service`. The newest Linux release comes from Superlogical's apt repository (`pkgs.superlogical.com`). **Upgrade** appears only on hosts where `sudo` works without a password. It runs `sudo apt-get install --only-upgrade rex`, then restarts `rex-user.service`. **Restart** does the last step alone. While the server is down for the restart, a `rex` command or another app can autostart a server of its own without Tailscale, which takes the socket and keeps the service (and the host's tailnet name) from coming back. So the restart stops any such server before it starts the service, and checks that the service came up. If a host has dropped off the tailnet for that reason, the widget says so and offers **Restart** to fix it. Nothing runs until you confirm.
- **This Mac.** Rex updates itself on the Mac, and its server is a separate program that only picks up a new version when it restarts. So This Mac's row offers **Update** when a newer app build is out and **Restart** when a newer server is installed but not running, and right-clicking the row offers either at any time. It asks whether to update the app and then restart the server, update the app only (Rex relaunches and your terminals keep running), or restart the server only (which closes every terminal on this Mac; Rex brings the sessions back and resumes Claude Code and Codex). It works through the Rex app's own actions (`client.update.install`, `client.server.restart`), not SSH, so the app needs Remote Control turned on in its settings.

- **Asking in Rex.** Upgrade and Restart ask with [`rex.ui.pick`](https://www.superlogical.com/rex/docs/customize/custom-ui) (`RexPrompt.swift`). The prompt lists the action first (Return takes it), then each step, then Cancel. Rex shows prompts only from actions in your `init.lua`, not from `rex do -e` scripts, so this needs the small `rex_tail_pick` action in [`rex/rex_tail.lua`](rex/rex_tail.lua): copy it next to your `init.lua`, add `pcall(require, "rex_tail")`, and run `rex config reload`. Without it, or when no connected app can show prompts, the Mac dialog asks instead.

## Build

You need macOS 15 or later, Xcode or the Swift 6 toolchain, and Rex.

```sh
scripts/build.sh --run
```

The script builds `build/Rex's Tail.app` and signs it with your `Apple Development` certificate. Override the certificate with `SIGN_IDENTITY`. Signing with the same certificate every time keeps the Accessibility permission across rebuilds. Without a certificate, the script signs the app for your Mac only, and macOS asks for the Accessibility permission again after each rebuild.

On first launch, allow **Rex's Tail** in System Settings → Privacy & Security → Accessibility.

## Use

- **⌃⌥⌘W** shows or hides the panel.
- The menu bar icon has the same toggle, plus Quit.

## License

MIT. See [LICENSE](LICENSE).
