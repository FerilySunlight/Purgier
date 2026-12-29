<p align="center"><img src="Assets/purgier.png" width="96" alt="Purgier logo"></p>
<h1 align="center">Purgier</h1>
<p align="center"><b>Free up space on your Mac safely, and see every new file the moment it appears.</b><br>English · <a href="README.ru.md">Русский</a></p>

> [!NOTE]
> Purgier is an **unofficial fork of [Purge](https://github.com/jithin-sabu/purge-app) by Jithin Sabu**, with a live file search built in. It is not affiliated with or endorsed by the original author. If you want the original app, get it from its own page.

<p align="center"><img src="Assets/file-search.png" alt="File Search" width="860"></p>

## What the fork adds

**File Search**: every file on the Mac in one live list, newest first, like Everything on Windows.

- A screenshot from a game or an export from an app shows up by itself, usually in under a second, whatever folder it went to.
- Search as you type: words in any order, `*` and `?`, paths, Match Case and regular expressions.
- Sort by name, path, size or date. Open, preview, show in Finder, copy the path or drag a file out.
- It keeps its own index in memory, so no other app is needed. On a Mac with 1.4 million files the first read took about 8 seconds, and most searches take under 10 ms.
- **Keep running in the background** keeps Purgier in the menu bar and opens it at login, so the list is always ready.

## What it has from Purge

| Tab | |
|---|---|
| **Overview** | the whole disk by category, and a map of everything else |
| **App Caches** | caches, logs and old installers, each with a plain explanation |
| **Dev Tools** | Xcode, Homebrew, npm, Docker, simulators, git worktrees and old build folders |
| **Large Files** | big files, duplicates, virtual machines and local AI models |
| **App Uninstaller** | an app with everything it leaves behind, and leftovers of apps already gone |

Every feature is described in [docs/features.md](docs/features.md).

## Safety

- **Looking deletes nothing.** File Search only reads names, sizes and dates. It can't delete or change a file.
- **Trash by default.** What Purgier cleans goes to the Trash. The few things that can't, such as simulators and Time Machine snapshots, are marked where you pick them.
- **Only what it knows.** Purgier cleans only places on its allowlist and checks each one again right before it moves.
- **No telemetry.** Nothing about your files leaves the Mac. Checking for updates opens the releases page in your browser. Only if you turn on pull requests in Dev Tools does the GitHub CLI ask GitHub about your repositories.

## What is different from Purge

- No automatic updates. The original's update feed would replace the fork with Purge.
- No admin helper. It needs an Apple developer signature, so apps locked by an administrator are moved in Finder.
- Its own settings, history and background items, so both apps can be installed side by side.

## Install

Purgier needs macOS 13 or later, on Apple silicon or Intel.

1. Download `Purgier-1.0.0.dmg` from [Releases](https://github.com/FerilySunlight/Purgier/releases), open it and drag Purgier to Applications.
2. Open Purgier. macOS says it can't check the app, because Purgier isn't notarized by Apple. Choose **Done**.
3. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Purgier. This is needed once for each version.

Or build it yourself with Xcode 26 or later:

```bash
git clone https://github.com/FerilySunlight/Purgier.git
cd Purgier
xcodebuild -project purge.xcodeproj -scheme purge -configuration Release -derivedDataPath build build
open build/Build/Products/Release
```

Then drag `Purgier.app` to Applications. macOS asks for Full Disk Access again after each new version or rebuild.

**Full Disk Access is optional.** Without it, File Search leaves out Desktop, Documents, Downloads, media folders and other drives, and Large Files and the App Uninstaller stay locked.

The project, its folders and the code still use the name `purge`, which makes it easier to take in changes from the original.

## License

[MIT](LICENSE) © 2026 Jithin Sabu (Purge) and Ferily (Purgier). Thanks to Jithin Sabu and everyone who [contributed to Purge](https://github.com/jithin-sabu/purge-app/graphs/contributors). Purgier uses [Sparkle](https://github.com/sparkle-project/Sparkle) (MIT).
