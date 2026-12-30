# Optician

![Optician's menu bar item and panel](docs/optician.png)

Keeps an eye on your AI plan limits and Mac CPU load. A macOS menu bar item
showing how much of your Claude, Codex and Antigravity plan limits you have
used, alongside total CPU load:

```
CL 56%  CX 100%  AG 87%  CPU 84%
```

Click it for every limit with a bar, a reset countdown and, when a limit is on
course to run out before it resets, when that will be at the current pace.

A number turns orange at 75%, or sooner when it is projected to run out
before it resets; red at 90%; and grey when it may be out of date (its last
refresh failed, or it hasn't refreshed for 15 minutes).

Notifications tell you when a limit passes 90%, when a full limit resets, and
when Codex credits will run out within the hour.

The panel also shows your Mac's CPU load (refreshed every 3 seconds, split
between agents and everything else, with the top non-agent apps underneath,
load average per core, a **Saturated** indicator when the machine is maxed out,
and a plain-English speedup suggestion based on the last 10 minutes whenever
load stays high) and which agents are running, along with the share of your
Mac's CPU each agent and its child processes are using: Claude Code sessions by
name, busy or idle, with their unfinished sub-agents; Codex threads active in
the last few minutes, with theirs; and Antigravity CLI workers by the folder
they work in. Hover over the menu bar item for the full breakdown.

Tick **Compact** in the panel for numbers only (`56 100 87 · 84`, plan limits
followed by CPU), at ~40% of the width; macOS hides menu bar items that don't
fit beside the notch. Hover over either form for the names.

Use the gear in the panel to choose where each tool appears. **Menu Bar**
is the default. **Panel Only** keeps the limits and agents a click away,
without a menu bar number or notifications. **Off** stops checking that
tool and counts its processes with other apps. Menu bar tools come first
in the panel. For example, keep Codex in the menu bar, put Claude in the
panel and turn off Antigravity to see `CX 42%  CPU 18%`. You can also leave
just CPU in the menu bar.

Turn on **Tool Colors** in the same menu to tell tools apart at a glance,
even in Compact mode. Claude is copper, Codex blue and Antigravity purple.
The usual warning, critical and stale colors still take priority on the numbers.

## Install

```sh
git clone https://github.com/jamestamplin/optician.git
cd optician
./scripts/install.sh     # build, install ~/Applications/Optician.app, start it
./scripts/uninstall.sh   # stop it, stop it starting at login, delete the app
```

The first launch asks to send notifications.

`install.sh` runs Optician as a launchd agent (`~/Library/LaunchAgents/local.optician.plist`):
it starts at login and restarts after a crash, but **Quit** in the panel
keeps it closed until you open it again or log in. Opening the app by hand
hands over to the agent, so there is only ever one copy.

It needs macOS 14 or later and Swift 6, which comes with Xcode 16 or later or
its Command Line Tools (`xcode-select --install`).

Tools you don't use are left out of the menu bar: without `agy`, say, it shows
just `CL 56%  CX 100%  CPU 84%`, and the panel notes what's missing.

## Where the numbers come from

Optician never touches your logins. It asks each tool's own command-line
program for its usage, the way you would in a terminal, so it reads no tokens,
keeps none, and needs no Keychain access. Each tool signs in and renews its
own login wherever it keeps it, file or Keychain.

| Tool | Asks |
| --- | --- |
| Claude | `claude auth status --json` for the plan, then `claude -p /usage`: a local command that sends no prompt and costs nothing. It runs without saving a session, loading your settings or hooks, or starting MCP servers. |
| Codex | `codex app-server`, the interface the Codex app uses, for `account/rateLimits/read` |
| Antigravity | `agy usage --json` |

Running agents come from `claude agents --json` and the records Claude Code
keeps for each sub-agent, from `thread/list` on `codex app-server`, and from
the process table for `agy`. Optician asks Codex for the 50 most recently
updated threads, including background jobs (`exec`) and sub-agents. Older
versions that reject the filter fall back to the interactive list.

Codex usually can't see live status for a thread running in another app.
In that case Optician counts updates in the last three minutes. A quiet
task can disappear and a finished one can linger. Sub-agents appear under
their parent, or on their own when the parent has gone quiet.

Local CPU load and per-agent CPU attribution are read directly from macOS Mach
(`HOST_CPU_LOAD_INFO`, `getloadavg`) and `libproc` (`proc_pid_rusage`) with no
subprocesses spawned. Each agent's percentage is its process tree's share of
your whole Mac's CPU (0–100%), including test runners, compilers and browsers
it spawns.

Claude's `/usage` prints text meant for people, so a change in its wording can
break the Claude section until Optician catches up; the other tools answer in
JSON. Either way, the panel shows the error for that tool alone.

An app started at login doesn't see your shell's setup, so on launch Optician
asks your login shell once for its `PATH`, plus `CODEX_HOME` and
`CLAUDE_CONFIG_DIR` if you set them, and finds the tools there. If a tool
lives somewhere your shell doesn't know, point Optician at it:
`defaults write local.optician codexPath /path/to/codex` (or `claudePath`, `agyPath`).

The menu bar number for a tool is its fullest limit that blocks the whole tool.
A cap on one model, such as Claude's weekly Fable limit, shows in the panel but
not in the menu bar, since the other models stay usable. Antigravity limits
each model group on its own, so its number is the fullest group window.

### CPU and agents on a second Mac (optional)

If you run agents on another Mac, you can see its CPU load alongside this
Mac's, for example `CX 42%  CPU 18%  SSH 63%`. In Compact mode the remote
reading comes last. Hover or open the panel to see the host name.

Use a trusted SSH host or alias that already works without a prompt.
Put any user, port or identity settings in `~/.ssh/config`. Quit Optician,
set the host, then reopen the app.

```sh
defaults write local.optician remoteCPUHost -string build-mac
open ~/Applications/Optician.app
```

Optician makes no SSH connections by default. With a host set, it uses
the system SSH client with strict host key checking to run macOS `top`
about every 30 seconds. It reads the one-second CPU sample and discards
the initial average. A failed check or a reading over a minute old shows a dash.
Retries back off independently of the other readings.

Setting a host only enables CPU. To see its agents too, open the gear
menu and turn on **Show Agents on build-mac**. The panel groups agents
by Mac and `--print` does the same. Turn it off in the same menu. The
choice applies to that host or alias only.

Every minute Optician asks the other Mac for Codex threads and Claude
Code sessions, skipping tools set to **Off**. The other Mac needs `jq`
and the corresponding CLIs available over SSH. It doesn't need Optician.
Session names can be sensitive. The remote commands filter the output to
names, IDs, activity and parent links before sending it back. Prompt
previews, transcripts, paths and process IDs stay on the other Mac.
Per-agent CPU, Claude sub-agent records, Antigravity, plan limits and
notifications still come from this Mac alone.

To stop all SSH checks, quit Optician, run
`defaults delete local.optician remoteCPUHost` and reopen it.

## Refreshing and projections

Each tool refreshes on its own every 5 minutes, so one that fails or hangs
doesn't hold up the others. A failure that may clear by itself (network, rate
limit, timeout) retries after 1, 2 then 4 minutes; one that needs you (expired
login, missing tool) waits the full 5. It also refreshes 10 seconds after the
Mac wakes, and when you open the panel on data more than a minute old.

Projections fit a straight line through the last hour of readings, so they
appear 15 minutes after launch and follow your recent pace: a burst of work
makes them pessimistic, a quiet hour removes them. A reset or a credit top-up
starts the history afresh.

## Develop

```sh
./scripts/test.sh                                          # tests
swift build && .build/debug/Optician --print               # fetch once and print, no UI
.build/debug/Optician --snapshot /tmp/optician [--demo]    # render the panel to PNGs; --demo shows projections
.build/debug/Optician --promo docs/optician.png            # re-render the image at the top of this README
~/Applications/Optician.app/Contents/MacOS/Optician --test-notification   # post a sample alert
/usr/bin/log show --predicate 'subsystem == "local.optician" AND process == "Optician"' --last 1h   # refreshes, errors, alerts
```

In zsh, plain `log` is a shell builtin, hence `/usr/bin/log`.

`scripts/test.sh` points SwiftPM at the Swift Testing framework, which it
can't find on its own when only the Command Line Tools are installed.

## License

MIT. See [LICENSE](LICENSE).
