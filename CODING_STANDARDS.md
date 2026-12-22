# Coding Standards

These are the standards a change to this repository is checked against, whether a person or a coding assistant reviews it. They describe how the code already works, so the files named here are also the examples to follow.

[CONTRIBUTING.md](CONTRIBUTING.md) says how a change comes in and which checks it must pass. [AGENTS.md](AGENTS.md) says how a coding assistant works in this repository.

## Where code goes

- **Engine rules go in `WERCore` or `WERStrip`, with a test.** The app target draws what the payload says and decides nothing about the Day.
- **No UI framework in the engine or the screen models.** `WERCore` and `WERStrip` import neither AppKit nor SwiftUI. That is what lets their rules be tested without a window. The app target has no tests, so a rule placed there can't be tested at all.
- **Only the collector opens the store.** The app and the CLI ask for everything over the collector's socket. A new action is a command in `DayRunner.command`, so both of them can use it.
- **No outside dependencies.** The Swift package uses what ships with macOS, and the Python code uses the standard library.

## How screens look

- **Colors and fonts come from the design tokens.** They are in `Design.swift` (`WER`), `Paper.swift` (`Paper`), and `Theme.swift`. A new color value goes in one of those files, and a screen uses the token's name. Text uses `WER.words` or `WER.figure`.
- **The system's own places keep the system's look.** That covers standard windows and dialogs, text in the menu bar beside the notch, and SF Symbols.
- **Pictures come from the sample day only.** A picture of the app is drawn with `--render`, never taken from a real screen.

## Time

- **Pass the moment in.** An engine function takes the moment as a parameter (`at:` or `now:`), with the present as its default, and computes from that value. It doesn't read the clock again in its body, except to name a file.
- **Store moments in UTC.** Every stored moment is an ISO 8601 string written by `Clock.iso`.
- **Read a typed time in the Day's zone.** A time such as 14:30 goes through `DayRunner.typedInstant`, which uses the time zone the open Day keeps. The Mac's own zone can differ after travel.

## Days already recorded

- **A new rule leaves earlier Days as they were.** A rule that changes what a Day counts is a field of `DayPolicy`, which a Day freezes when it opens. A stored Day without the field decodes to the old rule, and a test covers that.
- **The app can meet a collector from an older build.** A new field in the payload is optional or decodes with a default, and its comment says what it means when the field is missing.

## The store

- **The schema only moves forward.** A change to it needs a migration, and `Store` backs the file up before it runs one.
- **Add, never remove.** A migration adds tables and columns. It doesn't drop or rename them, so an earlier build can still run on the store.
- **Say what older rows mean.** The step in `Store.migrate` has a comment with the new version's number, what it adds, and how a row from before it is read.
- **Test the step from the version before.** The test writes a store at the earlier `user_version`, opens it, and checks the rows and the backup. `SchemaSevenMigration` in `HeadlessMarkTests.swift` is a short example.
- **Writes that belong together share a transaction.** Use `store.transaction`, so a failure halfway leaves nothing behind.

## What may be recorded

- **Never the text of the work.** The store holds ids, times, kinds, folders, and session titles. The text of a prompt, a reply, or a tool call is never stored, logged, or sent to the collector.
- **The hook copies named fields only.** `capture.py` checks the scope first, then copies the fields in its `COPY` list. A session outside the scope leaves at most a marker with the time, the reason, and its id.
- **The usage log holds no words.** An event carries only the keys listed for it in `UsageEvent`, and its values are ids, numbers, and switches.

## Errors

- **No `try!` in `Sources/`.** Use `try?` where a missing value is a normal answer, such as a file that isn't there yet.
- **A failed write is never silent.** Throw it, or use `Store.tryRun` when the collector must keep running. That call reports the failure on standard error.
- **A refusal says what would work.** For example: "group action is add, remove, join or rename".

## Comments

- **Explain the rule and its reason.** A `///` comment says what the code can't show: why the rule exists, what it replaced, and which older data still depends on it.
- **No TODO or FIXME.** Work that is still open is an issue.
- **Cite the issue by its number.** "Item 113" or "backlog 063" in a comment is the issue with that number in this repository. Keep those references, and add one when a change answers an issue.
- **Point only to what a reader can open.** A new comment names no person, and it cites an issue or a file in this repository, never a private plan. Some older comments still do both.

## Tests

- **Swift Testing for Swift, `unittest` for Python.**
- **The name is a sentence about behavior.** `aSoftStopAsksAndMoreTimeMovesTheFinish` tells a reader what broke when it fails. Python tests do the same after `test_`.
- **Fixed times.** A test passes its own moments and sets its own time zone. It reads the real clock only where the system does too, as with a file's modification date.
- **A throwaway home.** A test that needs a store or files uses `TestEnv`, or a temporary folder it removes afterward.
- **Invented names.** Tests and samples hold no real session titles, people, companies, or paths from a real home folder.
- **Test what the user gets.** An engine test records samples and commands, then checks the payload or the Day's numbers. A screen's rule is tested on its model in `WERStrip`, without a store.

## Scripts and the plugin

- **The docstring comes first.** It says how to run the script and what the script reads, writes, starts, and stops.
- **A check only reads the live store.** It opens the store read-only (`mode=ro`). A check that has to write works on a copy made with SQLite's backup.
- **The build setting has public defaults.** `scripts/buildsetting.py` holds the app's name, bundle identifier, and signing identity. Don't write another value into a script.
- **Stop only what you can identify.** Before a script stops a process it knows only by its number, it compares the start time and the executable with the ones it recorded, because macOS reuses process numbers.
- **The hook stays out of the way.** `capture.py` runs inside every Claude Code session, so it prints nothing, always exits 0, and runs on the Python 3.9 that comes with macOS.

## Commit messages

- **The first line says what is true now:** `fix(island): the open view no longer stays drawn over the closed island`. It starts with a type (`feat`, `fix`, `docs`, or `test`) and the area it touches, and ends with the issue's number in parentheses when there is one.
- **The body gives the cause.** Say in plain sentences what went wrong or was missing, and why this change settles it.
