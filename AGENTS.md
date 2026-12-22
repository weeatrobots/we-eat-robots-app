# We Eat Robots App

Instructions for a coding assistant that works in this repository. The [README](README.md) says what the app is and how to install it. [CONTRIBUTING.md](CONTRIBUTING.md) says how changes come in.

## What this is

A Mac app that lives in the notch, with a collector that captures Claude Code session activity and a CLI. One Swift package, standard library only, no outside dependencies. It needs an Apple silicon Mac on macOS 26 and Swift 6.2 or later.

| Path | Holds |
|---|---|
| `Sources/WERCore/` | The engine: capture, the store (SQLite), the Day, presence, rest due, intervals, breaks, the finish, and the payload (`Flow.swift`) |
| `Sources/wer-capture/` | The collector, which serves the store on a Unix socket |
| `Sources/wer/` | The CLI, a client of that socket |
| `Sources/WERStrip/` | Pure models of the island's screens, with no UI framework |
| `Sources/WeEatRobots/` | The app: the island, the covers, Settings, and the sample day its stills draw |
| `plugin/` | The Claude Code plugin that sends hook events to the collector |
| `scripts/` | Packaging, install, checks, and dev runs, in Python; each says at the top of the file what it does and touches |
| `docs/help/` | The user guide |

## Build and test

Run all four before you call a change done:

```bash
swift build
```

```bash
swift test
```

```bash
python3 -m unittest discover -s plugin/tests
```

```bash
python3 -m unittest discover -s scripts/tests
```

A change to packaging, the collector's start, or the install scripts also needs `scripts/package-app --allow-dirty` followed by `scripts/app-check`. The check starts the packaged app in a throwaway home and shows its island on screen for a few seconds.

## Rules

Read [CODING_STANDARDS.md](CODING_STANDARDS.md) before you write or review code, and update it when a change adds or retires a standard. The rules below are part of it.

- **Never touch the live data.** The user's data is in `~/Library/Application Support/WeEatRobots/`. Tests and dev runs use a throwaway home through `WER_HOME`. `scripts/strip-dev` runs the app and a collector of its own that way.
- **Never stop or replace the running app or collector** unless the user asks. Installing a build quits the app the user is working with.
- **Engine rules go in `WERCore` or `WERStrip` with a test.** The app target draws what the payload says and decides nothing about the Day.
- **A visible change gets a still.** `.build/debug/WeEatRobots --render <name> <out.png>` draws a screen from the sample day in `Sources/WeEatRobots/FlowSamples.swift`. Run it with no valid name to list the samples. Look at the picture before you report the change as done.
- **Pictures come from the sample day only.** Never commit a screenshot of a real screen.
- **Invented names in tests and samples.** No real session titles, people, companies, or paths from a real home folder.
- **The build setting has public defaults.** `scripts/buildsetting.py` holds the app's name, bundle identifier, and signing identity. Don't write another value into a script.
- **Comments cite issues by number.** "Item 113" or "backlog 063" in a comment is the issue with that number in this repository. Keep those references, and add one when a change answers an issue.
- **The store's schema only moves forward.** A schema change needs a migration, a backup before it, and a test that an older store still opens.

## Where things are decided

The issue list is the backlog. A change in behavior starts from an issue, and the pull request names it.
