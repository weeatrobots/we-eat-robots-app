# Contributing

We Eat Robots is open source, and issues and pull requests are welcome on anything: a bug, a feature, a design, the user guide. I build the app with Claude and Codex, and the backlog I work from is this repository's issue list.

## Pick up an issue

1. **Find one.** Every item of the backlog is an issue, numbered as the code's comments cite it ("item 113" is issue 113). The labels say what kind it is: `bug`, `feature`, `design`, or `question`. An issue labeled `parked` is waiting on a decision, so ask before you start on it.
2. **Say you're on it.** Leave a comment on the issue, so two people don't build the same thing.
3. **Ask when the issue is thin.** Many issues were written from my own notes. If the wanted outcome isn't clear, ask in the issue before you write code.

A change that has no issue yet is fine for something small. For anything that changes how the app behaves, open an issue first and describe the situation you were in. A description of the problem is worth more than a design for the fix.

A bug report needs your macOS version, the commit you built (`wer version` prints the build), and what you saw.

## What a pull request must pass

Run these from the repository's root before you open a pull request. All four must pass.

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

A change to packaging, the collector's start, or the install scripts also needs the check of a packaged app, which shows the island on your screen for a few seconds:

```bash
scripts/package-app --allow-dirty && scripts/app-check
```

The code follows [CODING_STANDARDS.md](CODING_STANDARDS.md), and a review checks your change against it.

Keep a pull request to one change, so it can be read and merged by itself. In the pull request, say which issue it closes, what you changed, and how you checked it. A change you can see needs a still: `.build/debug/WeEatRobots --render <name> <out.png>` draws any screen from the app's sample day, with no window and no permission.

## Keep private things out

- **Pictures:** every picture in this repository is drawn from the app's sample day. Never add a screenshot of your real screen, because it shows the titles of your sessions.
- **Your store and logs:** read them before you paste any part into an issue or a pull request. They hold the titles of your sessions.
- **Tests and samples:** use invented names for sessions, folders, people, and companies.

## License and name

- **Your contribution comes in under the [MIT license](LICENSE),** the same license as the rest of the code. By opening a pull request you agree to that. There is no contributor agreement to sign.
- **A fork is welcome.** [TRADEMARKS.md](TRADEMARKS.md) says how a changed version is named.

## Security problems

Report those in private, as [SECURITY.md](SECURITY.md) describes, and not in an issue.
