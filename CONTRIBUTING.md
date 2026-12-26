# Contributing to Flint


Flint targets iPhone. Android development is archived.

## Before you start

1. Read [`docs/architecture/00-architecture-decisions.md`](docs/architecture/00-architecture-decisions.md) — the *why* behind the stack.
2. Read the platform strategy for your side:
   - iOS → [`docs/research/02-ios-technical-strategy.md`](docs/research/02-ios-technical-strategy.md)
3. The product spec (what to build, free vs. Opal-paid) → [`docs/research/01-opal-feature-inventory.md`](docs/research/01-opal-feature-inventory.md).

## Toolchain

Run `make doctor` to see what you're missing.

- **iOS:** macOS, Xcode 15+, `brew install xcodegen`. The `.xcodeproj` is **generated** from
  [`ios-app/project.yml`](ios-app/project.yml) — edit the YAML, run `make ios-gen`, never hand-edit
  the project file (it's git-ignored).

## Project conventions

- **iOS:** SwiftUI, idiomatic Swift, shared logic in the `FlintCore` Swift package so the app and
  all four extensions can use it. Extensions stay tiny and stateless beyond the App Group.
- Keep design values in sync with [`design/tokens.json`](design/tokens.json).
- No telemetry, no analytics SDKs, no required accounts. This is a hard rule (see brand ethos).

## App Store compliance (do not skip)

- **iOS:** the Screen Time distribution entitlement is granted per Apple developer account, then
  enabled per Bundle ID. See fork notes below.

## Forking & shipping your own build

The source is MIT — fork and ship freely. But the *shipping identity* is not transferable:

- Use your own bundle identifiers.
- **iOS:** request your own `com.apple.developer.family-controls` **distribution** entitlement
  (Apple's form is account-level), then enable it on each App ID (app + 4 Screen Time extensions).
  Free to develop without it; required to ship to the App Store.
  A GitHub repo URL is accepted as the "website."

## Pull requests

- Branch from `main`, keep PRs focused, describe the user-facing change.
- Run `make verify-ios` for app changes and `make selftest` for tooling.
- Be kind. See [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md).

## Cutting a release


```bash
make release-check TAG=v0.2.0
```

It verifies that:

- `ios-app/project.yml` → `MARKETING_VERSION` equals the tag's `X.Y.Z`
- `CHANGELOG.md` has a `## [X.Y.Z]` section
