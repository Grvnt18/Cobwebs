# Shipping to TestFlight

Tag a release and it goes up:

```
git tag v0.1.0 && git push origin v0.1.0
```

Or run **release** by hand from the Actions tab.

## What it does

1. Generates the Xcode project from `project.yml` with XcodeGen.
2. Sets `CFBundleShortVersionString` from the tag and `CFBundleVersion` from
   the run number, so the build number always rises without anyone tracking it.
3. Archives with automatic signing, authenticating with an App Store Connect
   API key. No keychain, no provisioning profile, nothing to rotate on the
   runner.
4. Exports with `destination: upload`, which hands the build to App Store
   Connect directly — no altool or Transporter step.
5. Keeps the archive as a build artifact for 14 days, so a crash log from a
   tester can still be symbolicated.

## Repository secrets

| Secret | What it is |
| --- | --- |
| `APP_STORE_CONNECT_KEY_ID` | The key's ID, e.g. `A1B2C3D4E5` |
| `APP_STORE_CONNECT_ISSUER_ID` | The issuer UUID from Users and Access → Integrations |
| `APP_STORE_CONNECT_KEY_P8` | The whole `.p8` file, header and footer included |
| `APPLE_TEAM_ID` | The ten-character team ID |

If your other projects already use these under different names, rename them in
`release.yml` rather than duplicating the secrets.

## Settings that have to match App Store Connect

`project.yml` currently says:

- Bundle identifier `com.grvnt18.cobwebs`
- Deployment target **iOS 16**, which App Intents requires and therefore the
  whole Shortcuts notification path
- Device family iPhone and iPad

Change the bundle identifier there, not in Xcode, or the next `xcodegen
generate` overwrites it.

## Testing

Internal testers only to begin with: up to 100, **no Beta App Review**, and the
build is available within minutes of processing. External testing needs review
and a "what to test" note, which is worth avoiding until the app does something
worth reviewing.

Builds expire after 90 days.

## If you already use fastlane

The games' pipeline may use `fastlane pilot` or `match` instead of raw
`xcodebuild`. Both work here; this workflow is written without fastlane only
because it has fewer moving parts to explain. Swapping in a `Fastfile` means
replacing the archive and export steps and keeping the version-numbering one.

The one thing worth keeping either way: **the build number from
`GITHUB_RUN_NUMBER`.** Uploads are rejected for a duplicate build number, and
that is the most common way a release run fails at the last step.

## Notes specific to this app

- The first successful run is also the **first time `OlleeBluetooth` and
  `CobwebsIntents` are compiled at all** — both sit behind `canImport` guards
  that the Linux test job skips. Expect the first few runs to fail on real
  compile errors in that code.
- `NSBluetoothAlwaysUsageDescription` is in `App/Info.plist`. Without it the
  app crashes the first time it scans, and that is a crash in TestFlight rather
  than a build failure.
- `ITSAppUsesNonExemptEncryption` is already `false`, so uploads skip the export
  compliance prompt.
- `PrivacyInfo.xcprivacy` declares no data collection and the two
  required-reason APIs actually used.
- CoreBluetooth does nothing in the simulator, so TestFlight on a real phone is
  the only way to test any of this.

## Keeping Actions inside the free allowance

The account's free Actions allowance is shared with the other repositories,
and macOS minutes are billed at ten times Linux. So:

| Workflow | Runner | Runs when |
| --- | --- | --- |
| `test` | Linux | `Sources/`, `Tests/`, `Package.swift`, `Faces/` or `Tools/facetests/` change; or by hand |
| `apple` (iOS build only) | macOS | `Package.swift`, `App/`, `project.yml`, `Sources/OlleeBluetooth/` or `Sources/CobwebsIntents/` change; or by hand |
| `release` | macOS | a `v*` tag is pushed; or by hand |

Docs and the Deck probe trigger nothing. Each workflow cancels its own older
run when a newer push arrives, and every job has a timeout. Commits are
batched locally and pushed once per batch; add `[skip ci]` to a commit
message to skip the run for a push that does not need it.

The app is iOS only. `apple` still needs a macOS runner, because Xcode and
the iOS SDK exist only there, but it does one iOS build and nothing else:
the tests run on Linux.
