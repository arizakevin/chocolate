# Chocolate

A macOS menu bar app that keeps the Mac awake, like Caffeine, and can also keep it awake **with the lid closed** and
no display attached, like Amphetamine with its helper. Built for long jobs such as a photo backup that must not stop
when the MacBook goes in a bag. SwiftUI and AppKit, macOS 14 or later, no dependencies. It follows the
[App patterns](../README.md#app-patterns) of the MacUtilities apps.

## Use

- **Click** the cup to keep the Mac awake until you click again.
- **Right-click** (or Control/Option-click) for the menu: keep awake until turned off, for 1, 4 or 12 hours, until
  a time, or until something finishes (below); **Keep Awake with Lid Closed**; Settings; Quit.
- With a timer, the time left shows next to the cup as h:mm (turn off in Settings).
- When a session ends by itself, Chocolate posts a notification saying why (turn off in Settings).

### Until something finishes

- **Until an App Quits**: pick one of the open apps.
- **Until a Process Exits…**: a process name exactly as Activity Monitor shows it, case included (for example
  `rsync`), or a PID. With
  several processes of that name, Chocolate waits for all of them. Processes are matched by PID and start time, so a
  reused PID does not count.
- **Until the Network Is Quiet**: ends once uploads and downloads together stay under 50 KB/s for 5, 10 or 30
  minutes, for example when a photo backup is done. The quiet time counts from the start, so if nothing is moving yet,
  the session still ends after that long. The menu shows the current rate.

There is no "until the CPU is idle": on a Mac with many cores a busy single-threaded job looks idle, so it would end
sessions too early. Use the process option for jobs.
- Icon (same cup in every state, drawn in `CupIcon.swift`): empty cup = off; full cup with steam = awake (no idle
  sleep); full cup with steam and a dot = awake with the lid closed (system sleep off).

Keeping awake holds an `IOPMAssertion` (PreventUserIdleSystemSleep, plus PreventUserIdleDisplaySleep unless
"Keep the display on too" is off in Settings), as Caffeine does. It shows in `pmset -g assertions` as
"Chocolate keeps the Mac awake".

### Automatic sessions

Settings › Automatic keeps the Mac awake by itself while any of these holds: one of the chosen apps is running, the
Mac is on the power adapter, or an external display is connected. The session ends when none holds any more. These are
standing rules; the menu's Until an App Quits is a one-time session. A session you start yourself always comes first;
when it ends by itself (timer, end condition), a rule that holds takes over. If you turn Chocolate off while a rule
holds, or a battery or heat cut-off ends the session, rules pause until they have all ended, and the menu says so.
Each app in the list shows whether it is open and what Chocolate is doing about it.
Automatic sessions only stop idle sleep, unless "Automatic sessions also keep awake with the lid closed" is on, so
being plugged in never quietly turns off lid-close sleep.

### While Claude Code is working

Turn On Automatically → While Claude Code is working (on by default) keeps the Mac awake from the moment you send a
prompt until Claude Code finishes its turn, for every Claude Code session at once, and not while it waits for you.
Lid-closed mode follows "Automatic sessions also keep awake with the lid closed", so with that on you can close the
lid while an agent works and the Mac sleeps once every agent is done.

It needs these hooks in `~/.claude/settings.json` (each call takes about 0.1 s and never fails or prints):

```json
"UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "~/.local/bin/chocolate agent start", "timeout": 5 }] }],
"Stop":             [{ "hooks": [{ "type": "command", "command": "~/.local/bin/chocolate agent stop",  "timeout": 5 }] }],
"SessionEnd":       [{ "hooks": [{ "type": "command", "command": "~/.local/bin/chocolate agent stop",  "timeout": 5 }] }],
"Notification":     [{ "hooks": [{ "type": "command", "command": "~/.local/bin/chocolate agent idle",  "timeout": 5 }] }]
```

`agent start` also sends the ID of the `claude` process running the hook, so a session that crashes or is closed
without a Stop hook stops counting within seconds (without one, after 6 hours at most). `agent idle` only ends a
session on Claude Code's "waiting for your input" notice, not on a permission prompt. If Chocolate is not running,
the hooks do nothing (they don't start it).

`chocolate run claude` is different: it holds for as long as the `claude` process is open, also while it waits.

### Resume after a restart

With Settings › General › Resume after a restart (and Launch at login) on, a session that is running when the Mac
shuts down, restarts or logs out starts again at the next login: until turned off, until the same time, or until the
network is quiet (counting again from the start). A timer that has run out is not resumed, nor a session waiting for
a process. Quitting Chocolate yourself, or turning the session off, ends it for good. Lid-closed mode comes back after
login, never before: at boot the helper still clears any leftover setting.

### History

Settings › History lists the last sessions: when they started, how long they lasted, how they ran, whether lid-closed
mode was on, and why they ended. The last 100 are kept in `~/Library/Application Support/Chocolate/history.json`.

## Lid-closed mode

Closing the lid sleeps a Mac whatever assertions say, unless system sleep is turned off: `pmset -a disablesleep 1`.
That needs root, so Chocolate has a small privileged helper, `ChocolateHelper`, a launchd daemon registered with
`SMAppService.daemon`. The app turns sleep off and on through it over XPC; the helper does nothing else.

**Install the helper once:** in setup, or Settings › Lid Closed › **Install Helper…**, then turn Chocolate on under
System Settings → General → Login Items & Extensions → Allow in the Background. Settings shows when it is allowed.
**Remove Helper** in Settings unregisters it.

Safety: lid-closed mode never leaves the Mac unable to sleep. Sleep comes back on when

- the battery drops below a threshold (default 20%, set in Settings) while unplugged;
- the Mac's thermal state reaches serious or critical;
- the timer ends;
- you turn it off, or Chocolate quits, crashes or hangs: the helper clears the setting when the app's XPC connection
  closes, and when the app stops renewing its 90-second lease (it renews every 20 seconds);
- the helper stops, and at every helper start (also at boot): a setting left on from before is cleared after
  30 seconds unless the app asserts it again.

- **Screen lock:** with system sleep off, closing the lid only turns the display off and does not lock the Mac. So in
  lid-closed mode Chocolate locks the screen and turns the display off (`pmset displaysleepnow`) within a second of the
  lid closing, unless an external display is in use. (With sleep off, macOS keeps reporting the built-in display as on
  under a closed lid, so Chocolate goes by the lid state.) Work goes on behind the lock screen. Turn it off in Settings → Lock the screen when the lid closes.
  It uses the same private call as Control-Command-Q (`SACLockScreenImmediate` in `login.framework`).

The app and the helper both check battery, temperature and the timer, so either one alone is enough. When lid-closed
mode stops by itself while the lid is closed, the helper puts the Mac to sleep (`pmset sleepnow`). Turning it off
yourself does not.

Note: the helper treats any "sleep disabled" setting it finds at start as stale, also one you set by hand with
`pmset`.

Security: the helper accepts only connections from code signed as `local.chocolate.app` with an Apple certificate of
the same team as the helper itself (`NSXPCConnection.setCodeSigningRequirement`); the app checks the helper the same
way. An ad-hoc signed build cannot use lid-closed mode.

## Terminal

`install.sh` links `~/.local/bin/chocolate` to a script inside the app:

```
chocolate on                 # until turned off
chocolate on 90m --lid       # for 90 minutes, also with the lid closed
chocolate on until 23:30
chocolate on while rsync     # until every rsync process exits (or a PID)
chocolate on quiet 10        # until the network is quiet for 10 minutes
chocolate run make release   # keep awake while the command runs; exits with its status
chocolate off | toggle | status
```

`chocolate run` asks Chocolate to watch its own process and then `exec`s the command, which keeps the same process ID
and start time, so the session ends exactly when the command does.

## Shortcuts

Chocolate adds three actions to Shortcuts: **Keep Mac Awake** (minutes, empty for until turned off; lid closed on,
off or unchanged), **Turn Off Chocolate**, and **Is Chocolate On** (returns true or false). Siri phrases: "Keep my Mac
awake with Chocolate", "Turn off Chocolate", "Is Chocolate on".

## Links

For Shortcuts or scripts (`open "chocolate://on?for=4h&lid=1"`):

| Link | Does |
|---|---|
| `chocolate://on` | keep awake until turned off |
| `chocolate://on?for=90m` (or `4h`) | keep awake for that long |
| `chocolate://on?until=23:30` | keep awake until that time (tomorrow if it has passed) |
| `chocolate://on?while=rsync` (or a PID) | keep awake until every process with that name exits |
| `chocolate://on?quiet=10` | keep awake until the network is quiet for 10 minutes |
| `…&lid=1` / `…&lid=0` | also with the lid closed / not |
| `chocolate://off`, `chocolate://toggle` | turn off, toggle |

## Check it

```bash
pmset -g assertions | grep -i chocolate
```

```bash
pmset -g | grep -i sleepdisabled
```

`SleepDisabled 1` while lid-closed mode is on; the line shows `0` or is absent when it is off.

Logs (app and helper):

```bash
/usr/bin/log show --last 1h --style compact --predicate 'subsystem BEGINSWITH "local.chocolate"'
```

## Build and install

```bash
./install.sh
```

Builds a Release copy with Xcode (project generated from `project.yml` by `xcodegen`), signs it with the first
Apple Development certificate, replaces `/Applications/Chocolate.app`, deletes the build copy and starts it.
`./install.sh --no-open` skips the start (use that when an agent runs it, then open Chocolate from Finder or
Spotlight). Each build gets a new build number; when the app finds the helper still running an older build, it asks
it to restart so launchd runs the new one.

Layout: `Sources/App` (menu bar app), `Sources/Helper` (daemon), `Sources/Shared` (XPC protocol, code-signing
requirement, battery/thermal/lid/pmset readers), `Support/LaunchDaemons/local.chocolate.helper.plist` (copied to
`Contents/Library/LaunchDaemons`), `tools/make_icon.swift` (regenerates `Support/AppIcon.icns`).

## Scope

Chocolate follows the shared [App patterns](../README.md#app-patterns), with Sitekeep as the model:

- **Setup window** (`SetupView.swift`), shown once on the first launch (`setup.completedVersion`): Welcome, the cup's
  three states, lid-closed mode (installs the helper, with its live state), automatic rules (detects the Claude Code
  hooks and offers to copy them; Chocolate never edits `~/.claude/settings.json` itself), a few settings with live
  ticks (launch at login, resume after restart, notifications, whether the cup is visible in the menu bar), and
  "You're set". Settings › General › Run Setup Again… closes Settings and shows it again. Opening the app from Finder
  shows setup until it is finished, then Settings.
- **Settings** in toolbar tabs: General (status now, launch at login, resume, display, time left, notifications,
  Run Setup Again…, Quit), Lid Closed (helper and safety), Automatic (Claude Code, apps, power, display) and History.
- No global shortcut: it is one switch, and the cup is one click away.
- One running copy, windows centered on the screen with the pointer, `.notice` logging, and the install script.

## Support

Chocolate is free. If you like it, you can star this repository, [sponsor me on GitHub](https://github.com/sponsors/arizakevin) or
[support my work on Ko-fi](https://ko-fi.com/kevinariza).
