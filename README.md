# File Foundry

All-in-one Mac toolkit: find duplicates, organize media, compress and convert files, transcribe meetings and turn an Android tablet into a second screen. Everything runs on your Mac except transcription, which uses your AssemblyAI account.

## Download

**[Download for Mac](https://github.com/junowoz/file-foundry/releases/latest/download/FileFoundry.dmg)** needs macOS 14 or later on Apple Silicon.

**[Download for Android](https://github.com/junowoz/file-foundry/releases/latest/download/FileFoundry-Android.apk)** needs Android 8 or later.

Both apps update themselves. All releases and checksums are on the [Releases page](https://github.com/junowoz/file-foundry/releases).

## Modules

- **Duplicate Finder** safely finds exact duplicates, double-checks them, and moves selected copies to Trash without permanently deleting files.
- **Media Organizer** scans selected media folders, plans a dated library, and creates verified copies while preserving originals.
- **Convert & Compress** takes one or many files. Video, audio and images can be compressed to a size you choose (for example 25 MB, with two-pass FFmpeg encoding) or a quality preset, or converted to another format. Photos (including iPhone HEIC, RAW and AVIF) convert to JPEG, PNG, HEIC, TIFF, GIF, BMP or WebP; FFmpeg ships inside the app, so nothing needs to be installed. Several audio files can also be converted into a single joined one. Other files and folders become a lossless ZIP.
- **Downloader** saves videos and posts from YouTube (including Shorts), Instagram, TikTok, X and other sites as MP4 or MP3, using yt-dlp.
- **Transcribe** records meetings (computer audio, microphone and optionally the screen), saves them in `Downloads/File Foundry Recordings` and transcribes audio, video and video links with AssemblyAI, with search, summaries and TXT/Markdown/PDF/SRT/VTT export. Several files can be transcribed one by one or joined into a single transcript. It can import an existing Meeting Scribe library.
- **Second Screen** turns an Android tablet or phone into an extra display over USB or Wi-Fi, using a virtual display, hardware HEVC/H.264 encoding and an encrypted, paired connection. Install the Android app from the release on the tablet.
- **App Cleaner** removes apps together with everything they installed (support files, caches, preferences, containers), finds leftovers of apps that are already gone, clears developer caches, lists app updates (Homebrew, built-in updaters, App Store) and shows free space. Everything goes to the Trash and can be put back from the Removed tab. Apple apps are protected.
- **Floating Camera** shows your camera in a bubble that floats above every window, so you can record the screen with QuickTime or another app. Choose its shape, size and image adjustments, add text, light your face with a ring light around the screen edge, and control it from the menu bar or with global shortcuts. The video is only displayed, never recorded or sent anywhere.
- **Dev Servers** lists development servers (node, wrangler, vite, pocketbase and similar) left running for over 24 hours and closes them on request. An optional daily cleanup closes only the ones started by Claude Code that nothing is connected to. It also lists unused Docker containers, volumes, images and build cache, and deletes the ones you pick after a confirmation.

## Privacy and safety

File Foundry has no login, analytics, telemetry, tracking, or external SDKs. It only accesses folders and files selected by the user. Network use is limited to: the updater (checks GitHub Releases at launch and once a day; you can turn this off in the update window), Downloader (contacts the site of a link you paste, and fetches yt-dlp and Deno from GitHub), Transcribe (uploads the media you choose to AssemblyAI with your own API key, kept in the Keychain), and Second Screen (listens on TCP 47321 only while you have started it; every connection must pair with a one-time code and is encrypted with AES-256-GCM).

Duplicate Finder never permanently deletes files. Media Organizer only creates verified copies and validates source/destination scope. Convert & Compress invokes FFmpeg and `/usr/bin/sips` directly with `Process`, uses `-n` to refuse overwrites, and never runs a shell command.

File Foundry is distributed outside App Sandbox. FFmpeg and ffprobe are bundled in `Contents/Helpers` (built by `scripts/build_ffmpeg.sh`, see `THIRD_PARTY_NOTICES.md`). The app requests no signing entitlements and its own interface and services remain limited to paths the user explicitly chooses. Second Screen needs Screen Recording and Accessibility permission; transcription recordings need Microphone and Screen Recording.

The Media Organizer threat model and residual symlink/staging risks are documented in [Media Organizer Safety](docs/media-organizer-safety.md).

## Development

```bash
swift test
swift build --arch arm64 --product FileFoundry
swift build --arch arm64 --product FileFoundryUpdater
./script/build_and_run.sh --verify
```

The release scripts build the app and updater, sign the bundles, package the DMG and `SHA256SUMS` under `dist/`; `scripts/publish_release.sh <tag>` publishes them (see `docs/release.md`). `scripts/publish_android.sh <tag>` adds the Android APK to a release.
