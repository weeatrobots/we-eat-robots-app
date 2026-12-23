# We Eat Robots

We Eat Robots is a Mac app that lives in the notch. It sees which AI sessions you work in, times the intervals you choose to work in, counts the rest you owe yourself, and holds you to taking it. At the end of the day it asks you to stop, or locks the screens if you told it to.

By Tim Metz, built with Claude and Codex. The app belongs to the publication [We Eat Robots](https://weeatrobots.com).

This is an early release for people who build from source. There is no installer yet, and the app is made for one setup: Claude Code on an Apple silicon Mac.

## How the app works

- **The island:** a black panel that hangs from the notch on every display. Collapsed, it shows a small robot and, during an interval, one progress line. Open, it shows one screen at a time: Home with the open sessions and the next interval's setup, the running interval, a meeting, a break, or a question.
- **Capture:** a collector (`wer-capture`) runs beside the app. A Claude Code plugin sends it each session's hook events. It also samples keyboard, pointer, and microphone activity, which app is in front, and the calendar when you turn that on. It records names and times, never the text of a prompt or a reply. Everything stays on the Mac.
- **The Day:** a Day counts in sessions, and linked sessions count once. A session joins the Day's list on your first prompt in it that day.
- **Rest due:** every 5 minutes at the screen add 1 minute of rest due. Breaks, a locked screen, display sleep, and time away pay it back minute for minute.

The [user guide](docs/help/index.html) walks through every screen.

## Requirements

- An Apple silicon Mac on macOS 26 or later.
- Xcode with Swift 6.2 or later.
- `python3` for the scripts and their tests, standard library only.
- [Claude Code](https://claude.com/claude-code), since capture runs on its hooks.

## Build and test

```bash
swift build
```

```bash
swift test
```

The Python parts have their own tests:

```bash
python3 -m unittest discover -s plugin/tests
```

```bash
python3 -m unittest discover -s scripts/tests
```

## Install

1. **Build the app.** The script writes `dist/We Eat Robots.app` with the collector and the CLI inside. It refuses a working tree with uncommitted changes unless you pass `--allow-dirty`.

   ```bash
   scripts/package-app
   ```

2. **Copy the app to an Applications folder and open it.**

   ```bash
   mkdir -p ~/Applications && cp -R "dist/We Eat Robots.app" ~/Applications/ && open ~/Applications/"We Eat Robots.app"
   ```

3. **Go through the first run.** It asks which Claude Code folder capture may read, starts the collector the app carries, and says what is still missing. It hands you the commands of the next step to copy, and it sees when they have worked.

4. **Add the capture plugin to Claude Code,** from this repository's folder.

   ```bash
   claude plugin marketplace add ./plugin
   ```

   ```bash
   claude plugin install we-eat-robots@we-eat-robots-local
   ```

A session that was already open picks the plugin up after `/reload-plugins`.

To keep capture out of a project folder, write the collector's scope yourself, before the first run or later. `--deny DIR` names a folder to skip, and you can repeat it. The collector doesn't start without this file, and the first run never replaces one.

```bash
scripts/cutover scope --config-dir ~/.claude --deny ~/Private
```

### Signing and a build of your own

`scripts/package-app` signs ad hoc by default. macOS treats every ad hoc build as a new app, so a permission you granted to one build (the calendar) is asked again for the next. To keep one identity across builds, name a certificate from your keychain:

```bash
WER_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" scripts/package-app
```

The app's name and bundle identifier can be set the same way, with `WER_APP_NAME` and `WER_BUNDLE_ID`, for a build you want to tell apart from the public one. The three values can also live in a file named `build.local.env` at the repository's root, which git ignores. `scripts/buildsetting.py` describes the setting, and the check scripts read it too.

## What to know before you rely on it

- **The older name:** the app was called Focus Sprinter until November 2026. A few scripts and comments still mention that name where they deal with data or builds from before the rename.
- **One data folder:** every build keeps its data in `~/Library/Application Support/WeEatRobots/`, whatever its name or identifier. Never run two builds side by side.
- **Skydive:** the app tells your own hand from Skydive's, an agent that drives the Mac's pointer. Other agents that drive the pointer are not recognized yet, so their clicks count as yours.
- **The time-block import:** the setting `time_blocks.ledger` names a JSON file of meetings and other blocks that the collector imports. Another tool writes the file; the app only reads it. It does nothing unless you set it.
- **Comments:** the code's comments are working notes. They name the author and plans that are not in this repository. A number such as "item 113" or "backlog 063" is the issue with that number in this repository.

## What is in the repository

| Path | Holds |
|---|---|
| `Sources/WERCore/` | The engine: capture, the store, the Day, presence, rest due, intervals, breaks, the finish, sessions and groups, the commands, and the payload (`Flow.swift`) |
| `Sources/wer-capture/` | The collector, which serves the store on a Unix socket |
| `Sources/wer/` | The CLI, a client of that socket |
| `Sources/WERStrip/` | Pure models of the island's screens, with no UI framework |
| `Sources/WeEatRobots/` | The app: the island, the covers, Settings, the first run, and the samples its stills draw |
| `Tests/` | `WERCoreTests` and `WERStripTests` |
| `plugin/` | The Claude Code plugin `we-eat-robots`, which sends each session's hook events to the collector, and its local marketplace |
| `scripts/` | Packaging, install, checks, and dev runs; each prints its own usage at the top of the file |
| `Resources/` | The fonts (IBM Plex, with their license files), the icon, the logo artwork, and the design tokens |
| `docs/help/` | The user guide |
| `docs/brand/` | The brand guidelines and the icons. The name and the robot are outside the MIT license; see [TRADEMARKS.md](TRADEMARKS.md) |

## Dev runs and checks

- `scripts/strip-dev start [--settings FILE] [--no-app]` runs the app and its own collector in a throwaway home (`STRIP_DEV_HOME`, default `/tmp/fs46-dev`). `strip-dev cli <args>` runs the CLI against it, and `strip-dev stop` stops what it started. It never touches the live collector.
- `scripts/smoke` tests the built binaries in a throwaway home.
- `scripts/app-check [--app PATH]` checks a packaged app in throwaway homes: the app starts its collector, capture outlives the app, a relaunch reuses it, and a second collector is refused.
- `.build/debug/WeEatRobots --render <name> <out.png>` draws a screen to a PNG with the app's own views, with no window and no permission. Run it with no valid name to list the samples.
- `WER_HOME=<empty folder> .build/debug/WeEatRobots --onboarding-check` goes through the first run against a collector of its own and the plugin's hook, from nothing set up to a running interval. Its window shows for some ten seconds. In a throwaway home the first run stays away unless `WER_SHOW_FIRST=1` asks for it.

The other scripts (`cutover`, `migration-check`, `way-back-check`, `isolated-run`, `shadow-feed`, `scenario`, `day-check`) were written for the author's own installs and say at the top of each file what they touch.

## The CLI

`wer` talks to the running collector. The installed copy is `~/Applications/We Eat Robots.app/Contents/Resources/bin/wer`, and `wer --help` lists every command. The ones used most:

| Command | Does |
|---|---|
| `wer status`, `wer flow` | The Day's lines; the moment, rest due, and the running interval |
| `wer version` | The running collector's build, executable, pid, and home |
| `wer interval start <minutes> [--timebox] [--from <HH:MM or ISO>]` | Starts an interval, on a line, a session, or a name |
| `wer interval done`, `end` | Done and End |
| `wer rest take [--commit]` | A recovery break, or a committed one |
| `wer stop set [soft\|hard\|none] [HH:MM]` | Sets today's finish |
| `wer settings get`, `set <key> <value>` | The settings the Settings page shows |
| `wer day [<day id>] [--json]` | A Day's record |
| `wer shutdown` | Stops the collector; hooks spool until the next one starts |

## Data and logs

The collector keeps everything in `~/Library/Application Support/WeEatRobots/`. `WER_HOME` moves it, for tests and dev runs.

| File | Holds |
|---|---|
| `store.sqlite` | The store: sessions, prompts, presence, the Days, intervals, breaks, and the finish |
| `scope.json` | Which Claude Code profiles capture reads, and any folders it skips |
| `settings.json` | The settings; a Day freezes its rules when it opens |
| `capture.log` | The collector's log |
| `usage/YYYY-MM-DD.jsonl` | The app's own usage log: which screens open and which controls are used, as ids only, kept 90 days and never sent anywhere. Settings turns it off |
| `backups/` | A copy of the store before each schema change |
| `exports/` | Each released Day as JSON |
| `spool/` | Hook events waiting for a collector |

## License, name, and contributions

- **License:** [MIT](LICENSE).
- **The name and the robot:** not part of the license. [TRADEMARKS.md](TRADEMARKS.md) says what you may call a copy or a fork.
- **Contributions:** issues and pull requests are welcome on anything. [CONTRIBUTING.md](CONTRIBUTING.md) says how to pick up an issue and what a pull request must pass.
- **Security:** [SECURITY.md](SECURITY.md) says how to report a problem in private.
