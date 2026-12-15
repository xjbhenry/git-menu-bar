<img src="docs/icon.png" width="96" align="right" alt="GitMenuBar icon">

# GitMenuBar

A macOS menu bar app that shows your GitHub pull requests: the ones waiting on your
review, the ones you have open, and the ones you landed. Works with github.com and
GitHub Enterprise Server, side by side.

- **Needs review** — open PRs where your review is requested; the count shows in the menu bar.
- **My PRs** — your open PRs, grouped by state (changes requested, approved, waiting, drafts).
- **Landed** — your merged PRs, newest first.
- **Actions** (optional, off by default) — GitHub Actions runs you triggered, unfinished ones first.

Each row shows the repository, CI status, review state and diff size; clicking it opens the PR.
There is no Dock icon and no main window, only the menu bar panel.

<p align="center">
  <img src="docs/screenshots/my-prs.png" width="512" alt="My PRs tab">
</p>

<details>
<summary>More screenshots</summary>
<p align="center">
  <img src="docs/screenshots/needs-review.png" width="512" alt="Needs review tab"><br>
  <img src="docs/screenshots/landed.png" width="512" alt="Landed tab"><br>
  <img src="docs/screenshots/actions.png" width="512" alt="Actions tab"><br>
  <img src="docs/screenshots/settings.png" width="512" alt="Settings">
</p>
</details>

<sub>Screenshots use made-up data.</sub>

## Install

Download the latest zip from [Releases](../../releases) — `arm64` for Apple silicon,
`universal` for Intel Macs — unzip it, and move `GitMenuBar.app` to `/Applications`. The app is not notarized, so clear the download
quarantine once before opening it:

```sh
xattr -dr com.apple.quarantine /Applications/GitMenuBar.app
```

Requires macOS 13 or later.

## Sign in

Open the panel, enter a host (`github.com` or your Enterprise host), and click
**Sign in with GitHub**. The app shows a one-time code and opens GitHub's device approval page.

- Sign-in uses the GitHub CLI's public OAuth app, which is pre-registered on github.com and
  on every GitHub Enterprise Server, so it needs no setup. GitHub labels the request
  "GitHub CLI". To use your own OAuth app (with device flow enabled), enter its client ID
  under **Other options**.
- A personal access token with the `repo` and `read:org` scopes also works, as does an
  existing `gh auth login` for that host.

Tokens are stored in `~/Library/Application Support/GitMenuBar/tokens.json`, readable only
by your user. They are not in the Keychain: macOS ties Keychain access to a stable code
signature, which an ad-hoc signed build does not have.

## Settings

- **Launch at login** — on by default; implemented as a per-user LaunchAgent.
- **Show GitHub Actions tab** — off by default. When on, the app also lists workflow runs you
  triggered in the repositories of your own PRs and your own recently pushed repositories (up
  to 10 repositories), and refreshes every minute while a run is unfinished.
- **Look back** — how far back each tab reaches, from last week up to all time. Defaults: last
  month for Needs review and My PRs, last week for Landed and Actions.
- **Refresh every** — 1 to 30 minutes (default: 5).

## Build from source

Only the Xcode Command Line Tools are needed.

```sh
swift test              # unit tests
./build.sh              # builds build/GitMenuBar.app
./build.sh install      # builds, installs to /Applications (or ~/Applications), and launches
```

To try the UI without signing in, or to regenerate the README screenshots, run the app in
demo mode. It shows made-up pull requests and never touches the network or saved accounts:

```sh
GITMENUBAR_DEMO=1 build/GitMenuBar.app/Contents/MacOS/GitMenuBar
GITMENUBAR_DEMO=1 GITMENUBAR_SCREENSHOTS=docs/screenshots build/GitMenuBar.app/Contents/MacOS/GitMenuBar
```

## Releasing

Pushing a tag publishes a GitHub Release with an Apple silicon build and a universal build:

```sh
git tag v1.0.0 && git push origin v1.0.0
```
