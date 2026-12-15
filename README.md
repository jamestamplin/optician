# UsageBar

A macOS menu bar item showing how much of your Claude, Codex and Antigravity
plan limits you have used:

```
CL 56%  CX 100%  AG 87%
```

Click it for every limit with a bar, a reset countdown and, when a limit is on
course to run out before it resets, when that will be at the current pace.

A number turns orange at 75%, or sooner when it is projected to run out
before it resets; red at 90%; and grey when it may be out of date (its last
refresh failed, or it hasn't refreshed for 15 minutes).

Notifications tell you when a limit passes 90%, when a full limit resets, and
when Codex credits will run out within the hour.

Tick **Compact** in the panel for numbers only (`56 100 87`, in the order
Claude, Codex, Antigravity), at 40% of the width; macOS hides menu bar items
that don't fit beside the notch. Hover over either form for the names.

## Install

```sh
./scripts/install.sh     # build, install ~/Applications/UsageBar.app, start it
./scripts/uninstall.sh   # stop it, stop it starting at login, delete the app
```

`install.sh` runs UsageBar as a launchd agent (`~/Library/LaunchAgents/local.usagebar.plist`):
it starts at login and restarts after a crash, but **Quit** in the panel
keeps it closed until you open it again or log in. Opening the app by hand
hands over to the agent, so there is only ever one copy.

It needs macOS 14 or later and the Swift toolchain (the Command Line Tools are enough).

## Where the numbers come from

UsageBar borrows each tool's existing login. It never asks you to sign in and
never renews a token: renewing it would spend the tool's refresh token and log
the tool out. When a token expires, the panel tells you which tool to run.

| Tool | Login | Source |
| --- | --- | --- |
| Claude | Claude Code's Keychain item `Claude Code-credentials`, read through `/usr/bin/security` (no Keychain prompt); `~/.claude/.credentials.json` as fallback | `GET api.anthropic.com/api/oauth/usage`, the endpoint behind `/usage` |
| Codex | `~/.codex/auth.json` from a ChatGPT sign-in | `GET chatgpt.com/backend-api/wham/usage` |
| Antigravity | the `agy` CLI's own | `agy usage --json` |

These are the tools' internal endpoints, not public APIs, so a response may
change shape; the panel then shows the error for that tool alone.

The menu bar number for a tool is its fullest limit that blocks the whole tool.
A cap on one model, such as Claude's weekly Fable limit, shows in the panel but
not in the menu bar, since the other models stay usable. Antigravity limits
each model group on its own, so its number is the fullest group window.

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
swift build && .build/debug/UsageBar --print               # fetch once and print, no UI
.build/debug/UsageBar --snapshot /tmp/usagebar [--demo]    # render the panel to PNGs; --demo shows projections
~/Applications/UsageBar.app/Contents/MacOS/UsageBar --test-notification   # post a sample alert
/usr/bin/log show --predicate 'subsystem == "local.usagebar"' --info --last 1h   # refreshes, errors, alerts
```

In zsh, plain `log` is a shell builtin, hence `/usr/bin/log`.

`scripts/test.sh` points SwiftPM at the Swift Testing framework, which it
can't find on its own when only the Command Line Tools are installed.
