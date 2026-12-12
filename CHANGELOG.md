# Changelog

All notable changes to Doggy Bag are documented here. Every released version has a matching `v*` git tag.

Write a version's entry before releasing it, and put the same prose in `release-notes/v<version>.md`: `release.sh` publishes that file as the release's notes, and stops before building anything when it is absent.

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
