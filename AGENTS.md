# Working on Achroma

Achroma is a macOS app that controls Philips Hue bulbs over Bluetooth, with no Hue Bridge. [README.md](README.md) covers using it. [docs/architecture.md](docs/architecture.md) covers the design and the bulb measurements behind it. This file covers how to change it.

## Setup

Run `scripts/setup.sh` once per clone. It turns on the git hooks in `.githooks/` and checks the toolchain.

- Toolchain: the Xcode version in `.xcode-version`. `scripts/check.sh` fails with any other.
- CI runs on a self-hosted Apple silicon Mac under a dedicated account. Keep the runner's default Xcode in sync with `.xcode-version`. If jobs stay queued, check that the Mac is awake and the runner labeled `achroma` is online.
- Deployment target: `Package.swift` only. `scripts/bundle.sh` copies it into `Info.plist`.

## Commands

| command | what it does |
|---|---|
| `scripts/check.sh` | checks the toolchain, formatting, and commit messages, runs the tests, and builds the release bundle |
| `scripts/check.sh lint`, `test`, or `bundle` | runs one CI job locally |
| `scripts/format.sh` | rewrites every Swift file with `swift format` |
| `scripts/run.sh` | builds `dist/Achroma.app` and opens it |
| `scripts/bundle.sh` | builds `dist/Achroma.app` only |
| `scripts/install.sh` | builds and installs to `~/Applications` |
| `dist/Achroma.app/Contents/MacOS/Achroma --simulate [n]` | the real interface on `n` simulated bulbs (default 3), with its own settings |
| `dist/Achroma.app/Contents/MacOS/Achroma --snapshot <dir>` | renders the window and the panel to PNG files offscreen |
| `swift run achroma-cli scan` | lists bulbs advertising the Hue service for five seconds |

Run the app from a bundle. macOS gives Bluetooth only to a bundle whose `Info.plist` says why, so `swift run Achroma` cannot reach a bulb.

## Layout

```
Sources/BulbKit/        everything that talks to a bulb; no SwiftUI or AppKit
  Model/                LightState, Light, LightTarget, Scenes
  Codec/                HueCodec, ColorMath
  Link/                 BulbLink and its CoreBluetooth and simulated implementations
  Store/                LightStore
Sources/AchromaUI/      the app's views and the presentation they draw from
  App/                  app entry, launch modes, login item, window bridge, intents
  Window/               the main window and its stage
  Panel/                the menu bar panel
  Controls/             reusable controls: orb, drag tracks, pickers, lists, buttons
  Presentation/         pure values the views draw: looks, descriptions, layout
  Theme.swift           shared colors, layout dimensions, and animation timing
Sources/Achroma/        the @main entry point only
Sources/achroma-cli/    the terminal client
Tests/                  mirrors Sources/, one test target per library
```

A new file goes in the folder its main type belongs to. Make a new folder only when no existing one fits, and say so in the PR.

## Code rules

- **One owner per piece of state.** A `Light` owns its bulb's state and write queue. `LightStore` owns the list of lights and the selection. The app creates the store with a real or simulated link at launch. Views send intents through the store or light target.
- **`HueCodec` stays pure.** Bytes in, values out, no I/O and no state. Unknown tags are skipped, never fatal.
- **Units convert in one place.** Percent only in `Brightness`, kelvin only in `Mireds`.
- **Presentation is plain values.** Put decisions a view makes in `Presentation/` as values with tests, and keep the view a thin drawing of them.
- **Access.** BulbKit's library API is `public`. Use `package` for `AchromaUI` declarations the executable calls. UI tests use `@testable import AchromaUI`.
- **Swift 6 strict concurrency.** Don't silence it. Any `@unchecked Sendable` or `nonisolated(unsafe)` needs a comment saying why it is safe.
- **Comments say why.** Say what the code can't: a measurement, a platform quirk, a rejected alternative. Don't narrate what the next line does.

## Tests

- Swift Testing (`import Testing`), not XCTest.
- A bug fix starts with a failing test in its own commit, `test(scope): reproduce …`, then the fix, `fix(scope): …`.
- Bluetooth behavior is tested through the fake link in `Tests/BulbKitTests`, and UI decisions through `Presentation` values. Use `--snapshot` to look at the result and `--simulate` to drive it.
- Say what proved a hardware claim. Write the bulb model and firmware next to anything measured on a real bulb. Anything proven only on `SimulatedLink` goes under "What was never run on real hardware" in `docs/architecture.md`.

## Commits

Conventional Commits, checked by the `commit-msg` hook and by CI:

```
type(scope): subject in lowercase, imperative, at most 72 characters

The body says why, wrapped at 72 columns.
```

- Types: `feat fix test docs refactor perf style build ci chore`.
- Scopes, optional: `app`, `BulbKit`, `cli`, `scripts`.
- Keep each commit buildable. A regression test may be red in its own commit; the fix and PR head must be green. Keep a move and an edit in separate commits.
- Sign every commit. `main` rejects unsigned commits.
- Before a push, the hook runs the full check in a clean checkout of each outgoing branch tip. Unstaged changes cannot repair a broken commit there.

## Branches and pull requests

- `main` is the only long-lived branch. Branch from it as `type/short-name`, for example `fix/power-fade-brightness`.
- Keep the branch current by rebasing onto `origin/main`. Never merge `main` into it; the commit lint rejects merge commits.
- Force-push only your own PR branch, with `--force-with-lease`.
- The PR title follows the commit format. The body follows `.github/pull_request_template.md`.
- PR screenshots and recordings go on a `pr-assets/<branch>` branch, linked by commit SHA, never in the PR's own commits.

### Merging

`main` takes fast-forwards only, so the signed commits land unchanged. Merge a PR this way, not with GitHub's merge buttons:

1. Rebase onto the current `origin/main` and push. Every commit must be signed.
2. Wait for `lint`, `test`, and `bundle` to pass on that head.
3. `git push origin <head-sha>:main`. GitHub marks the PR merged.

If `main` moved in between, go back to step 1. The ruleset on `main` enforces signatures, linear history, and the three checks, and blocks force-pushes and deletion.

## Docs

Update `README.md` and `docs/architecture.md` in the same PR as the change they describe. The README is for someone running the app. The architecture doc is for someone changing it.

## Not done yet

- A project verification skill that drives `--simulate` and `--snapshot`, so a UI change can be proven without a bulb.
- Testing on macOS versions older than 27 before lowering the deployment target.
- Releases: a Developer ID, notarization, version tags, and a changelog.
