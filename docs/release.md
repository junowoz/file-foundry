# Release Process

1. Update `CHANGELOG.md` and `AppMetadata.version`.
2. Run tests.
3. Run `./scripts/check_secure_entitlements.sh`.
4. Run `./scripts/build_release.sh`.
5. Run `./scripts/package_dmg.sh` to create the guided drag-to-Applications DMG.
6. Create and push a SemVer tag:

```bash
git tag v0.1.0
git push origin v0.1.0
```

7. Run `./scripts/publish_release.sh v0.1.0` on the Mac that holds the signing certificate, then `./scripts/publish_android.sh v0.1.0`.

`publish_release.sh` builds the app, embeds the updater helper, creates a guided DMG, writes `SHA256SUMS`, and publishes the GitHub Release. DMG packaging uses `npx` to run the pinned `appdmg@0.6.6` layout tool. CI only builds and tests.

Release artifacts are Apple Silicon only. macOS ties Screen Recording, Camera and Microphone access to the app's signature, so every release must be signed with the same certificate (`scripts/signing_identity.sh`). An ad-hoc signature changes with every build: System Settings keeps showing the permission as on, but it no longer applies. `publish_release.sh` refuses to publish an ad-hoc build, and the updater refuses an update signed with a different certificate than the installed app. The certificate is self-signed; Gatekeeper-friendly releases would require Developer ID signing and notarization.

The app requests no signing entitlements and is intentionally not App Sandboxed and ships its own FFmpeg and ffprobe in `Contents/Helpers`. `scripts/build_ffmpeg.sh` builds them from pinned sources . When FFmpeg versions change, upload `vendor/ffmpeg/sources/*` to a new `ffmpeg-sources-<version>` prerelease and update `THIRD_PARTY_NOTICES.md`.

A release has exactly three assets:

- `FileFoundry.dmg`: the Mac app, used for manual downloads and by the in-app updater.
- `FileFoundry-Android.apk`: the Second Screen Android app, uploaded with `scripts/publish_android.sh <tag>`.
- `SHA256SUMS`: one `shasum -a 256` line per asset. `publish_android.sh` adds the APK line.

The Mac updater downloads the DMG from the latest stable GitHub Release, checks it against `SHA256SUMS`, mounts it read-only, validates the `FileFoundry.app` bundle and installs through the embedded `FileFoundryUpdater.app` helper. The Android app checks the same release and installs `FileFoundry-Android.apk` through the system installer, which requires the same signing key.

Every tag needs its own section in `CHANGELOG.md`; the release notes are that section only.
