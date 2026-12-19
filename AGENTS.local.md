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
- For macOS releases, use the existing `Developer ID Application` certificate and the `notarytool-profile`
  Keychain profile without asking for confirmation. Pass `--keychain-profile notarytool-profile` to `xcrun notarytool`
  when submitting a build or checking its notarization status.
- Keep signing and notarization credentials in the local macOS Keychain only;
  never commit Apple IDs, app-specific passwords, or API keys to the repository.
  Only set up the profile if it is missing.

  ```sh
  xcrun notarytool store-credentials notarytool-profile --apple-id <apple-id> --team-id <team-id>
  ```

- Standard publish flow for version `<version>` (e.g. `0.0.8`):

  1. Run `swift test` with `PICNIC_TEST_SAMPLE` unset and ensure `main` is clean and committed.
  2. Build, Developer ID sign, notarize, staple, and package the universal archive:

     ```sh
     NOTARY_PROFILE=notarytool-profile ./scripts/release.sh
     ```

  3. Push `main`, create the annotated tag, and publish the GitHub Release with the archive and SHA-256 checksum:

     ```sh
     git push origin main
     git tag -a v<version> -m "Picnic <version>"
     git push origin v<version>
     gh release create v<version> \
       .build/Picnic-<version>.zip \
       .build/Picnic-<version>.zip.sha256 \
       --repo LighghtEeloo/picnic \
       --title "Picnic v<version>" \
       --generate-notes
     ```

  4. Update `version` and `sha256` (from `.build/Picnic-<version>.zip.sha256`) in `Casks/picnic.rb`
     of `LighghtEeloo/homebrew-tap`, push to `main`, and verify the cask:

     ```sh
     brew audit --cask --strict --online lighghteeloo/tap/picnic
     brew livecheck lighghteeloo/tap/picnic
     ```

  5. Sync `flake.nix` from the packaged archive and push `main` after the GitHub Release is live:

     ```sh
     ./scripts/release.sh --update-flake
     git add flake.nix
     git commit -m "repo: update flake.nix for v<version>"
     git push origin main
     ```

## Verification

- Run `swift test` with `PICNIC_TEST_SAMPLE` unset for offline tests. Build the app with `./build.sh`.
  Verify the bundle with `codesign --verify --verbose .build/Picnic.app`.
- Distinguish fixture results from observations in the UI.
  Use the packaged app for camera checks, not `swift run`.
  Get explicit user approval before using a real camera or making live `agy` calls.
