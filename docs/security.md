# Security Notes

File Foundry's safety model is intentionally conservative.

## Network Boundary

The app has no telemetry, analytics, tracking, or background network calls. The only in-app network path is the manual updater, which contacts official GitHub Releases after the user clicks **Check for Updates**.

File Foundry is intentionally distributed outside App Sandbox because sandboxed macOS apps cannot launch an arbitrary FFmpeg executable installed by the user. The signed app requests no entitlements. Explicit file and folder pickers, validation in each module, direct `Process` invocation without a shell, and FFmpeg's `-n` option enforce the product boundary. `scripts/check_secure_entitlements.sh` verifies that the release does not accidentally acquire sandbox, server-network, or other signing entitlements.

Update downloads use `URLSessionConfiguration.ephemeral`, are staged in a temporary `FileFoundryUpdate-*` directory, and are removed after installation. File Foundry also removes stale update directories on launch.

Before installing an update, File Foundry validates:

1. The app ZIP matches the published SHA-256 checksum.
2. The bundle identifier is `com.junowoz.filefoundry`.
3. The bundle version matches the release tag.
4. The executable is Apple Silicon only based on native Mach-O inspection.
5. The app bundle signature passes native Security.framework validation.

## File Access

The user chooses folders through `NSOpenPanel`. Future persistence should use security-scoped bookmarks.

## File Actions

The app does not permanently delete files. The default action is moving selected files to Trash through native Foundation APIs.

Before a move:

1. The keep file must still exist.
2. Each selected removal file must still exist.
3. Sizes must still match.
4. SHA-256 must still match.
5. Exact mode repeats byte-by-byte comparison.
6. A group cannot move every file.

Metadata matches are intentionally outside this action boundary. They receive no automatic removal plan or savings estimate, and UI and service-level guards reject Trash actions until Exact verification succeeds.

## Dev Servers

The Dev Servers rack can send SIGTERM, then SIGKILL, to processes. It never acts on a process unless all of these hold: it belongs to the current user, its parent is launchd (pid 1), it is at least 24 hours old, its executable is a known development runtime (node, npm, npx, pnpm, yarn, bun, deno, workerd, esbuild, pocketbase, python, ruby, php), and its process tree listens on a TCP port. File Foundry and its ancestors are never included.

- A server with an established local connection from outside its tree is "In use" and is never closed.
- The daily cleanup closes only servers started from a Claude Code folder (`/private/tmp/claude-<uid>/` or `/.claude/worktrees/`). Servers in your own folders are listed and closed only by a click you confirm.
- Before closing, the list is collected again and the same root process (pid and start time) must still qualify. The start time of every process is checked before each signal, so a reused pid is never signalled, and pid 1 and below are never signalled.
- If the socket list cannot be read, nothing is closed.
- The daily cleanup is off by default. Turning on "Close forgotten servers every day" writes a launch agent to `~/Library/LaunchAgents/com.junowoz.filefoundry.close-forgotten-servers.plist`, and turning it off deletes it. Closes are logged in `~/Library/Application Support/File Foundry/Dev Servers/history.json` (last 100). Nothing leaves the Mac.

- Docker: the rack only reads Docker when its engine is already running (OrbStack, Docker Desktop or Colima process alive and the active context's local unix socket accepting a connection). It never starts the engine and never uses a remote host. Every command gets that checked socket explicitly. Stopped containers, unused volumes, unused images and build cache are deleted only one confirmed click at a time, after checking again that each is still unused, with `docker rm`, `docker volume rm`, `docker image rm` (no `-f`) and `docker builder prune -f`. The daily cleanup and the command-line path never touch Docker.

## Floating Camera

The camera bubble only displays the live preview of the selected camera. The video is never recorded, saved or sent anywhere, and the microphone is not used. Image adjustments are applied to the preview on this Mac. The camera is off until you turn it on, and the session is stopped, with its input removed, when you hide the bubble or quit, so the camera light goes off. macOS asks for Camera access the first time you turn it on. Screen recorders capture the bubble because its window uses the default sharing type.

- The text, the ring light and the bubble settings are stored in this app's preferences on the Mac and are not sent anywhere.
- Global shortcuts use Carbon hot keys (`RegisterEventHotKey`). macOS delivers only the key combinations the app registered, so the app needs no Accessibility or Input Monitoring permission and cannot see other key presses. A shortcut that another app or macOS already uses is refused and shown on the Shortcuts tab.
- "Open at login" is off by default. Turning it on writes a launch agent to `~/Library/LaunchAgents/com.junowoz.filefoundry.login.plist` that opens File Foundry at login with the menu bar item only; turning it off deletes it. It can also be switched off in System Settings > Login Items. Nothing leaves the Mac.

## Audit Reports

Audit JSON export is local and does not trigger a network request. Reports include full file and folder paths, hashes, and current Keep or Trash selections. Users should treat those paths as potentially sensitive and review the file before sharing it with any external service or LLM.

## Packages, Symlinks, Hardlinks

macOS packages and symlinks are ignored by default. Hardlinks are marked as same underlying files so users can review them carefully.
