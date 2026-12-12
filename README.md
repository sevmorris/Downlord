# Doggy Bag

A small Mac app that downloads Google Takeout archives and recovers when a download fails.

Needs macOS 15 or later on Apple silicon. Download the DMG from the
[latest release](https://github.com/sevmorris/DoggyBag/releases/latest) and drag the app to Applications.

## Use

1. Open Doggy Bag. Sign in to Google in the left pane and open your export.
2. When its parts are listed, click **Grab All Links**. If that finds nothing, click one Download button, then use **Add Parts…** to fill in the rest by number.
3. If you have already filed some parts away, add that folder under **Skip parts already in** before you grab the links.

## What it does when something goes wrong

| Problem | What happens |
|---|---|
| Connection drops or goes silent for 60 s | Carries on from the last byte, waiting longer between tries (2 s up to 2 min) |
| Google wants a password again | Keeps what it has, shows Google's page, carries on once you sign in |
| The app quits or the Mac restarts | Carries on from the partial files when you open it again |
| Big Louie (or Chrome/Firefox/Safari) left a partial file in Downloads | Copies it and carries on from there, if it has been untouched for 2 minutes |
| You already have the part | Checks it and skips the download |
| Google won't resume and starts from zero | Stops after 3 of the 5 downloads Google allows, and leaves the rest to you |
| The archive is damaged | Every checksum in the zip is checked before a part counts as done |

Finished parts go to `Downloads/Takeout`, partial ones to its `Incomplete` folder. The list is saved in
`~/Library/Application Support/Doggy Bag/queue.json`, without cookies or password proofs. Your sign-in stays
in the app's own WebKit storage.

## Develop

- `swift test` runs every failure above against `tools/fake_takeout.py`.
- `./build.sh` builds the app into `build/` (`--debug` for a build that can talk to the fake server).
- `./release.sh <version>` tests, builds, notarizes and publishes a release. Write `release-notes/v<version>.md` first.
- To click through it without Google: run `tools/fake_takeout.py --port 18080 --faults '{"0":{"drop_after":500000,"drops":2}}'`,
  then open the debug app with `DOGGYBAG_FAKE_PORT=18080` and `DOGGYBAG_FAKE_ROOT` set to an empty folder.

## Licence

MIT. See [LICENSE](LICENSE). Not affiliated with Google.
