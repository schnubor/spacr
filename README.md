# Spacr

A small Mac app that finds what is filling up your disk and clears it out.

- **Clean Up**: app caches, developer caches, the pnpm store, simulators and their system versions, logs, old downloads, iPhone backups and the Trash
- **Projects**: `node_modules`, `.next`, `target`, `.build` and other folders your tools can generate again
- **Worktrees**: old Git worktrees, such as the ones coding agents leave behind
- **Large Files**: files over 100 MB in your own folders
- **Apps**: uninstalls apps together with the files they leave behind
- **What Grew**: remembers how big your folders are at each scan and shows which ones grew since
- **Menu bar** (off by default): shows free space, warns you when it runs low and scans for What Grew once a day

Projects and Worktrees only show up if Spacr finds code projects or worktrees in common code folders, such as `~/Code` and `~/Developer`. If your code is somewhere else, turn on **View → Show Developer Sections** and add your folder there.

## Install

Download [Spacr.dmg](https://github.com/schnubor/spacr/releases/latest/download/Spacr.dmg), open it and drag Spacr into Applications. It needs macOS 26 or later.

Spacr is not registered with Apple, so macOS blocks it the first time. Open it, click **Done** in the warning (not **Move to Trash**), then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Or install it from Terminal, which skips the warning:

```sh
curl -fsSL https://raw.githubusercontent.com/schnubor/spacr/main/install.sh | sh
```

From then on Spacr updates itself. To turn that off, use **Spacr → Update Automatically**.

## Build

Needs macOS 26 and Xcode 26 or later.

```sh
Scripts/build-app.sh            # builds build/Spacr.app
Scripts/build-app.sh --install  # also copies it to /Applications
swift test
```

Without a signing key the app is signed for your Mac only. macOS ties Full Disk Access to that signature, so you have to grant it again after each build. `Scripts/setup-signing.sh` creates a key that avoids this, or set `SPACR_IDENTITY` to a signing identity you already have.

## Release

1. Raise both version numbers in `Resources/Info.plist` and describe the changes in `Releases/<version>.md`.
2. Merge that into `main` and push it.
3. Run `Scripts/release.sh --publish`. Without `--publish` it only builds the DMG and the update feed into `build/release`. When macOS asks whether `generate_appcast` may use the Sparkle key, choose Always Allow.

Installed copies look for updates once a day. They only accept ones signed with the Sparkle key that `Scripts/setup-signing.sh` created in your keychain. **If you lose that key, they can never be updated again**, so keep a copy: `Scripts/setup-signing.sh --backup FOLDER`.

## What Spacr will and won't remove

- Only things that come back by themselves, or logs, are preselected. Caches of open apps are not.
- Personal files (downloads, large files, backups, apps) only ever go to the Trash.
- Every removal goes through `PathGuard`, which refuses anything outside your home folder and `/Applications`, whole top-level folders, and a list of protected places such as `.ssh`, keychains, Mail, iCloud Drive and photo libraries.
- Spacr never deletes from the pnpm store itself, because projects can link straight into it. It runs `pnpm store prune` instead, with an installed pnpm version that belongs to that store. Without one, the store is not listed. The size shown is the least you get back.
- Simulator system versions are removed through Xcode's `simctl`, and only while none of their simulators is running.
- A worktree is only removed if nothing is lost with it. Spacr checks again right before removing, and keeps it if it has uncommitted changes, commits on no branch, another worktree or repository inside, a merge or rebase in progress, submodules, a lock, or a program running in it. Branches always stay. Files that Git ignores, such as `.env`, are listed first, because deleting the worktree deletes them too.
- Sizes are what you get back. Data shared with other copies (hard links and APFS clones, as pnpm, bun and uv create) is left out.

## How What Grew works

- A scan covers your whole home folder, plus places like `/Applications`, `/Library` and temporary files, and can take a few minutes. It only reads, and a scan you stop is not saved.
- Snapshots stay on your Mac, in `~/Library/Application Support/Spacr/Snapshots`. They hold folder names and sizes. Spacr keeps the last one of each day, and all from the latest day.
- Space shared between copies is split between them, so a new `node_modules` cloned from the pnpm store does not look like growth.
- A folder that only one of two scans could look into is left out of the comparison.

## In the menu bar

Turn it on in **Spacr → Settings**. Spacr then opens at login and keeps running when you close its window.

- It checks free space once a minute and warns you once when there is less than 20 GB, or another limit you choose. It warns again only after there was clearly more in between.
- The daily scan runs while your Mac is plugged in, on two threads and at low priority. It starts after your first scan in What Grew, or once Spacr has Full Disk Access, so macOS never asks for permission out of nowhere.
- Nothing is ever removed from there. Clean Up opens the app.
- Updates restart Spacr by themselves while none of its windows is open.

## Try it without risk

Point Spacr at a made-up home folder. It then scans and removes only inside that folder:

```sh
open --env SPACR_HOME=/path/to/fake-home build/Spacr.app
```

## Code

`Sources/SpacrKit` does the scanning, sizing and removal and has the tests. `Sources/Spacr` is the SwiftUI app.
