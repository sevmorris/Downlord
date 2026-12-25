# Changelog

All notable changes to Downlord, called Dernlerd in 0.2 and Doggy Bag before that, are documented here. Every released version has a matching `v*` git tag.

Write a version's entry before releasing it, and put the same prose in `release-notes/v<version>.md`: `release.sh` publishes that file as the release's notes, and stops before building anything when it is absent.

## [0.6] — 2026-12-24

Downlord is a download manager and nothing else: Google Takeout is gone.

**Before you update:** if you have a Takeout export on the go, finish it with 0.5 first.

**Removed**
- **Google Takeout.** The Takeout window, its Google sign-in, Grab All Links, Add Parts… and the search for parts you already have are gone. Takeout links need a Google sign-in, so download those exports in a browser.

**Changed**
- Unfinished Takeout parts stay in the list after the update, marked as failed. Their partial files stay in the `Incomplete` folder until you remove the parts.
- When a server wants you to sign in first, Downlord now says that's why the download failed.

**If you signed in to Google in Downlord**
- 0.6 never uses that sign-in, but the update doesn't delete it. To end it, sign Downlord's session out under "Your devices" in your Google Account. To delete what's left on your Mac, quit Downlord and move these two items in your `Library` folder to the Trash: `WebKit/io.github.sevmorris.Downlord` and `HTTPStorages/io.github.sevmorris.Downlord.binarycookies`. If you signed in with an older version, the names end in `Dernlerd` or `DoggyBag` instead.

**Developer**
- `tools/fake_takeout.py` is now `tools/fake_server.py`, a file server that misbehaves on request. The recovery tests that used Takeout links use plain ones, with new tests for redirects, sign-in refusals and lists saved by 0.5.
- The fake server gives what it has sent a moment to arrive before it hangs up. When a connection ends, macOS can throw away bytes it hasn't handed over yet, which failed the resume tests on GitHub's Macs. A test of its own covers a drop that loses them.
- Downlord has CI: its tests on macOS 15, 26 and 27, started by hand with `gh workflow run ci.yml`. `release.sh` stops when a commit's CI run has failed, never waits for one, and takes `--allow-red-ci`.
- The fake server starts without looking up the Mac's own name, and CI logs each test as it finishes.
- The shell scripts are checked on every push and pull request.
- The sibling apps' shared-files checks compare against Downlord's copies.

## [0.5] — 2026-12-24

Downlord can update itself when it is kept on another drive. This takes effect from the update after this one, because the version you have now installs this one.

**Fixed**
- **Downlord can update itself when it is kept on another drive.** macOS can report 0 free space there however much is free, and the updater then said there wasn't enough disk space to install the new version. It now goes by the plain free-space figure when that happens.

**Developer**
- `SelfUpdater.swift`, shared verbatim with the sibling apps, falls back to `volumeAvailableCapacity` when `volumeAvailableCapacityForImportantUsage` is 0. All ten copies changed together.

## [0.4] — 2026-12-17

Downlord learns to update itself.

**Added**
- **Downlord updates itself.** It checks GitHub for a newer release at launch and from **Downlord ▸ Check for Updates…**. **Update and Relaunch** downloads the new version, checks that it is signed by the same developer, swaps it in and relaunches; downloads under way carry on from where they were. A Mac whose macOS is older than a release needs isn't offered it.

**Known limits**
- Downlord 0.3 has no update check, so it won't offer this release. Install this one by hand, over 0.3; from here on, updates arrive in the app.
- Passkeys may not work in the Takeout sign-in. Use a password.
- It has been tested against a local stand-in that drops, stalls, fakes byte ranges and signs out on purpose, not yet against real servers or a real Takeout export.

**Requirements**
- A Mac with Apple silicon.

## [0.3] — 2026-12-17

Dernlerd becomes Downlord, and Google Takeout gets a window of its own.

**Changed**
- **Dernlerd is now Downlord.** The app, its bundle identifier (`io.github.sevmorris.Downlord`) and its Application Support folder take the new name; the icon stays. The first launch moves Dernlerd's list and settings across, or Doggy Bag's if Dernlerd never ran, and keeps saving to the folder the old app used, so unfinished files are found. Google's sign-in doesn't come across, so sign in again once.
- **Google Takeout has a window of its own.** The main window is the download list and nothing else, so it no longer gives half its width to a browser. Open the Takeout window with **Google Takeout** in the toolbar or the Window menu (⇧⌘T). It still opens by itself when Google wants you to sign in again, even with the main window closed, and **Window ▸ Downlord** (⌘0) brings the list back.

**Known limits**
- Dernlerd 0.2 has no update check, so it won't offer this release. Downlord installs beside it under its new name; once Downlord has opened and moved the list across, Dernlerd can go in the Bin.
- There is still no update check. Passkeys may not work in the Takeout sign-in. Use a password.
- It has been tested against a local stand-in that drops, stalls, fakes byte ranges and signs out on purpose, not yet against real servers or a real Takeout export.

**Requirements**
- A Mac with Apple silicon.

## [0.2] — 2026-12-17

Doggy Bag becomes Dernlerd, a download manager for any link. Takeout keeps the rules it had.

**Added**
- **Any http or https link.** Add links with **Add Links…** (⌘N) or **Add Links from Clipboard** (⇧⌘V), or drop links, a text file of them, or a `.webloc` on the list. A link already waiting in the list isn't added twice.
- **Several connections per file.** A file of 16 MB or more, from a server that can send it in pieces, downloads over up to 4 connections at once (1 to 8, in the footer). When one drops, all of them carry on from where they were. A server that says it sends pieces and then doesn't gets one connection from zero instead.
- **Checksums.** Put a SHA-256, SHA-1, SHA-512 or MD5 after a link, or right-click a download and choose **Add Checksum…**. A file that doesn't match fails instead of being filed as finished.

**Changed**
- **The name and icon.** The app, its bundle identifier (`io.github.sevmorris.Dernlerd`), its Application Support folder and its icon, now a download arrow, are new. The first launch moves Doggy Bag's list and folder settings across. Google's sign-in doesn't come across, so sign in again once.
- **The Takeout pane is hidden until you want it.** The toolbar's sidebar button shows it, and it opens by itself when Google wants you to sign in again. It is shown from the start when the list has Takeout parts.
- **Files are saved to `Downloads/Dernlerd`**. Anyone coming from Doggy Bag keeps the folder they had, `Downloads/Takeout` unless they chose another, so that unfinished parts are found.
- Other servers get no Google cookies, may start a file from zero up to 10 times rather than Google's 3, and fail with a message when they send a web page or ask for a password, rather than opening the Takeout pane.

**Known limits**
- It has been tested against a local stand-in that drops, stalls, fakes byte ranges and signs out on purpose, not yet against real servers or a real Takeout export.
- Doggy Bag 0.1 has no update check, so it won't offer this release. Dernlerd installs beside it under its new name; once Dernlerd has opened and moved the list across, Doggy Bag can go in the Bin.
- There is still no update check. Passkeys may not work in the Takeout sign-in. Use a password.

**Requirements**
- A Mac with Apple silicon.

## [0.1] — 2026-12-12

The first release.

**Added**
- **Takeout downloads that recover.** Sign in to Google in the app's own window, open your export and click **Grab All Links**. A part that drops, or goes silent for 60 seconds, carries on from its last byte, as many times as it takes. So does one that was unfinished when the app quit.
- **An expired sign-in pauses the queue instead of failing it.** What has arrived is kept, Google's sign-in page opens in the window, and the downloads carry on once you have signed in.
- **Partial files from a browser are used.** When Big Louie, Chrome, Firefox or Safari left part of an archive in Downloads, Doggy Bag copies it and downloads only the rest. The browser's file is not changed.
- **Parts you already have are skipped.** It looks in Downloads, and in any folder you add under **Skip parts already in**.
- **Google's limit of five downloads per archive is respected.** If Google will not resume a part, Doggy Bag stops after three and leaves the other two to you.
- **Every archive is checked.** A part counts as done only when every checksum inside the zip matches.

**Known limits**
- It has been tested against a stand-in for Takeout that drops, stalls and signs out on purpose, not yet against a real export. Google does not say whether Takeout downloads can resume.
- Passkeys may not work in the sign-in window. Use a password.
- There is no update check.

**Requirements**
- A Mac with Apple silicon.
