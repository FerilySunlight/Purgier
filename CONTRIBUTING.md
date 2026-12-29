# Contributing to Purgier

Purgier is an unofficial fork of [Purge](https://github.com/jithin-sabu/purge-app). A bug that is also in Purge is best reported there.

Thanks for taking the time to contribute. Purgier is a solo, free, open-source
project, so outside help genuinely matters. This document covers how to
report bugs, suggest features, and submit changes.

## Before you start

- **Security or data-loss issues** (a path that could be deleted when it
  shouldn't be, a way around the safety allowlist, etc.) should **not** be
  filed as a public issue. See [SECURITY.md](SECURITY.md) for how to report
  those privately.
- For everything else — bugs, crashes, UI glitches, feature ideas — a normal
  issue is the right place to start.

## Reporting a bug

Open a [bug report](../../issues/new?template=bug_report.yml) and include:

- What you did, what you expected, and what happened instead
- Your macOS version and Purgier version (About screen)
- Screenshots or a screen recording if the issue is visual
- Console/crash logs if Purgier crashed

Search [existing issues](../../issues) first to avoid duplicates. If you find
a match, a 👍 or a comment with your details is more useful than a new issue.

## Suggesting a feature

Open a [feature request](../../issues/new?template=feature_request.yml) and
describe the problem you're trying to solve, not just the solution. Purgier is
intentionally scoped: files go to the Trash by default, Purgier never empties
the Trash, and cleanup is allowlist-based. Simulators, simulator runtimes,
Time Machine local snapshots, and the Apple Intelligence models are removed
for good. Features that fit that model are more likely to land.

## Contributing code

1. **Open an issue first** for anything beyond a small fix (typos, docs,
   obvious bugs). For larger changes, discuss the approach before writing
   code so you don't spend time on something that won't be merged.
2. **Fork the repo** and create a branch off `main`.
3. **Build and test locally** — see [Building and testing](#building-and-testing)
   below.
4. **Keep changes focused.** One fix or feature per pull request. Avoid
   bundling unrelated refactors with a bug fix.
5. **Follow the existing style.** Match the surrounding Swift/SwiftUI
   conventions already in the file you're editing rather than introducing a
   new pattern.
6. **Run the test suite** before opening a PR:

   ```bash
   scripts/test.sh
   ```

7. **Open a pull request** against `main`. Describe what changed and why, and
   link the issue it addresses if there is one. For UI changes, add before
   and after screenshots in dark mode by dragging them into the PR
   description. Don't commit them: every file stays in the history, and CI
   refuses images outside the app's own folders.

### A note on the deletion logic

Purgier's core promise is that it never deletes something it shouldn't. Any
change touching the safety allowlist, never-delete protections, or scanning
logic will get extra scrutiny, and may take longer to review. That's by
design — please don't take it personally.

## Building and testing

The [README](README.md#build-from-source) has the short version. Here is the full one.

### Prerequisites

- macOS 15.6 or later to build, because Xcode 26 needs it. The app itself runs on macOS 13 or later
- **Xcode 26 or later** (from the Mac App Store). The project uses Swift 6.2 build settings (default actor isolation and approachable concurrency) and `@concurrent`, which need Xcode 26; earlier versions won't build it
- [Node.js](https://nodejs.org) 18.17 through 18.x, 20.3 through 20.x, or 21 and later, with npm. Only needed if you want to regenerate brand icons, because the `sharp` package needs one of those versions

Dependencies are resolved by Swift Package Manager when you first build. The only one is [Sparkle](https://github.com/sparkle-project/Sparkle), which is switched off until the fork has an update feed of its own.

### Step 1: Clone the repo

```bash
git clone https://github.com/FerilySunlight/Purgier.git
cd Purgier
```

### Step 2: Build and run

Open the project in Xcode and run:

```bash
open purge.xcodeproj
```

Then select the **purge** scheme and press **⌘R**.

The project signs the app to run on your own Mac, so you need no certificate.

Or build straight from the command line:

```bash
# Build a Debug app
xcodebuild -project purge.xcodeproj -scheme purge -configuration Debug build

# Build a Release app
xcodebuild -project purge.xcodeproj -scheme purge -configuration Release build
```

The built `Purgier.app` is written under Xcode's DerivedData folder (the build output ends with its path). macOS treats each such build as a new app, so Full Disk Access has to be granted again after a rebuild.

### Optional: regenerate brand icons

The app cache icons are generated from [simple-icons](https://simpleicons.org). To rebuild them:

```bash
npm install
npm run generate:icons
```

### Running the tests

```bash
scripts/test.sh                      # every test
scripts/test.sh FolderWalkerTests    # one suite
```

## Code of conduct

Be respectful and constructive. Disagreements about code or design are fine;
personal attacks, harassment, or bad-faith arguing are not. Issues or PRs
that don't meet this bar may be closed without further discussion.

## Questions

If something in this guide is unclear, or you're not sure whether an idea
fits, open an issue and ask. That's a valid use of an issue too.
