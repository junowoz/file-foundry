#!/usr/bin/env bash
# Builds, signs and publishes the Mac release from this Mac, because the signing certificate never leaves its keychain.
# Usage: scripts/publish_release.sh <tag>   (for example v1.8.0; the tag must already be pushed)
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: $0 <tag>" >&2; exit 1; }
TAG="$1"
export VERSION="${TAG#v}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
source scripts/signing_identity.sh
if [[ "$CODESIGN_IDENTITY" == "-" ]]; then
  echo "No signing certificate found. An ad-hoc release would drop every user's permissions." >&2
  exit 1
fi
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$(git rev-parse "$TAG^{commit}")" ]] || { echo "Check out a clean $TAG first." >&2; exit 1; }

NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT
awk -v v="$VERSION" '/^## \[/ { if (found) exit; if (index($0, "## [" v "]") == 1) found = 1 } found { print }' CHANGELOG.md > "$NOTES"
[[ -s "$NOTES" ]] || { echo "No CHANGELOG.md section for $VERSION" >&2; exit 1; }

export CODESIGN_IDENTITY
./scripts/check_secure_entitlements.sh
./scripts/build_release.sh
./scripts/package_dmg.sh
gh release create "$TAG" dist/FileFoundry.dmg dist/SHA256SUMS --title "$TAG" --notes-file "$NOTES"
