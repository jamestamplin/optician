# UsageBar

A macOS menu bar item showing how much of your Claude, Codex and Antigravity
plan limits you have used:

```
CL 56%  CX 100%  AG 87%
```

A number turns orange at 75% and red at 90%. Click it for every limit with a
bar and a reset countdown, plus plan and credit notes.

## Install

```sh
./scripts/install.sh   # builds, installs ~/Applications/UsageBar.app and starts it
```

Tick **Open at login** in the panel to start it with the Mac. It needs macOS 14
or later and the Swift toolchain (the Command Line Tools are enough).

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

It refreshes every 5 minutes, after the Mac wakes, and when you open the panel
on data more than a minute old.

## Develop

```sh
./scripts/test.sh                                          # tests
swift build && .build/debug/UsageBar --print               # fetch once and print, no UI
.build/debug/UsageBar --snapshot /tmp/usagebar             # render the panel to PNGs, light and dark
/usr/bin/log show --predicate 'subsystem == "local.usagebar"' --info --last 1h   # refresh results and errors
```

In zsh, plain `log` is a shell builtin, hence `/usr/bin/log`.

`scripts/test.sh` points SwiftPM at the Swift Testing framework, which it
can't find on its own when only the Command Line Tools are installed.
