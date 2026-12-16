# AGENTS.local

Project rules for Picnic.
This file supplements [AGENTS.md](AGENTS.md); read that file first.
Adjust or extend this file for the project.
Where the two conflict, this file wins.

## Scope

Picnic is a native macOS app for reading printed Japanese manga.

## Project documentation

- [README.md](README.md) is for users: installation, usage, commands, and limits.
- [DESIGN.md](DESIGN.md) is the product design entry point.
  Read it before changing product behavior.
  It explains the user problem, intended experience, and scope.
- Keep implementation contracts in [IMPLEMENTATION.md](IMPLEMENTATION.md)
  and acceptance criteria in [TODO.md](TODO.md).
- Describe the current design directly. Replace superseded descriptions rather than keeping a changelog,
  dated milestones, or a log of test runs.
  Before closing a task, update the product design with approved decisions and link back to it.

## Language

- Prefer Chinese for the README, designs, and documentation.
- Use English for code identifiers and keep established technical terms in English when helpful
  for precision or searchability.

## Structure

- Use Swift 6 and Swift Package Manager. Keep the app compatible with macOS 14 and later.
- Put app code in `Sources/Picnic/`, core logic in `Sources/PicnicCore/`, and tests in `Tests/PicnicCoreTests/`.
  Git ignores generated files in `.build/`.

## Reusing native UI

- Prefer native SwiftUI and AppKit components and platform conventions.
- Preserve existing good user experience over code simplicity: do not force a native replacement
  that degrades interaction details or visual quality merely to shrink code.

## Implementation

- Use supported APIs and keep installed tools intact.
  If the available interfaces are insufficient, report the limitation and keep the implementation
  within the supported scope.
- Preserve types across interfaces, configuration, and events. Validate and narrow unknown inputs.
- Prefer recognizable icons for common action buttons, and use visible text only
  when an icon alone would leave the action unclear.

## Release

- Set the release version in `Info.plist` (`CFBundleShortVersionString`).
  Use `CFBundleVersion` for the build number.
- Before pushing `main`, verify a clean working tree, branch `main`, upstream tracking, and any leftover stashes.

## Verification

- Run `swift test` with `PICNIC_TEST_SAMPLE` unset for offline tests. Build the app with `./build.sh`.
  Verify the bundle with `codesign --verify --verbose .build/Picnic.app`.
- Distinguish fixture results from observations in the UI.
  Use the packaged app for camera checks, not `swift run`.
  Get explicit user approval before using a real camera or making live `agy` calls.
