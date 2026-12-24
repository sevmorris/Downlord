# Downlord

A small Mac download manager that recovers when a download fails. Paste or drop links, and each one
carries on from its last byte when the connection drops. Large files download over several connections
at once, and a checksum you give is checked before a file counts as done.

It was Dernlerd in 0.2, and Doggy Bag before that, when it downloaded Google Takeout archives and nothing else.
It no longer does those: like any link that needs you to sign in, a Takeout link has to go through a browser.

Needs macOS 15 or later on Apple silicon. Download the DMG from the
[latest release](https://github.com/sevmorris/Downlord/releases/latest) and drag the app to Applications.
From then on it checks for updates at launch, and installs one when you click **Update and Relaunch**.

## Use

- **Add links** with **Add Links…** (⌘N), with **Edit ▸ Add Links from Clipboard** (⇧⌘V), or by dropping
  links, a text file of links, or a `.webloc` onto the list. Only http and https links are taken.
- **To have a file checked**, put its SHA-256, SHA-1, SHA-512 or MD5 after the link, on the same line, or
  right-click a download and choose **Add Checksum…**. A file that doesn't match fails, and isn't filed as finished.
- **Connections per file** (in the footer, 4 at first) splits a file of 16 MB or more between that many
  connections, when its server can send pieces of it. Set it to 1 for servers that object.

## What it does when something goes wrong

| Problem | What happens |
|---|---|
| Connection drops or goes silent for 60 s | Carries on from the last byte, waiting longer between tries (2 s up to 2 min) |
| One of several connections drops | The others stop and keep what they have; all of them carry on together |
| The server says it sends pieces, then doesn't | Starts again from zero on one connection |
| The server can't carry on mid-file | Starts from zero, keeping the bytes it already has, up to 10 times |
| The server sends a web page instead of the file, or wants you to sign in | Fails, and says so. Open the link in a browser to see why |
| The app quits or the Mac restarts | Carries on from the partial files when you open it again |
| The archive is damaged | Every checksum inside a zip, or a gzip's, is checked before it counts as done |
| It doesn't match the checksum you gave | Fails, and keeps the file out of the finished folder |

Finished files go to `Downloads/Downlord`, partial ones to its `Incomplete` folder. The list is saved in
`~/Library/Application Support/Downlord/queue.json`, which only you can read. It holds each
link as you added it.

Coming from Dernlerd or Doggy Bag, the first launch moves the list and settings across, and keeps saving
to the folder the old app used (`Downloads/Dernlerd` or `Downloads/Takeout`, unless you chose another), so
that unfinished files are found.

## Develop

- `swift test` runs every failure above against `tools/fake_server.py`, a file server
  that misbehaves on request. CI runs the same tests on macOS 15, 26 and 27 only when you start it,
  with `gh workflow run ci.yml`.
- `./build.sh` builds the app into `build/` (`--debug` for a build that can talk to the fake server).
- `./release.sh <version>` tests, builds, notarizes and publishes a release. Write `release-notes/v<version>.md` first.
- `python3 tools/icon/make-appicon.py` draws the icon into `assets/AppIcon.icns`.
- To click through it without the internet: run `tools/fake_server.py --port 18080 --size 60000000 --rate 4000000 --faults '{"0":{"drop_after":9000000,"drops":2}}'`,
  then open the debug app with `DOWNLORD_FAKE_ROOT` set to an empty folder,
  and add `http://localhost:18080/files/0/big.dmg`.

## Licence

MIT. See [LICENSE](LICENSE).
