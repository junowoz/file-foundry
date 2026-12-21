# Sourced by the build scripts. macOS ties Screen Recording, Camera and Microphone access to the app's signature.
# An ad-hoc signature changes with every build, so each update would silently lose those permissions.
# Order: CODESIGN_IDENTITY, then the self-signed certificate in this Mac's keychain, then ad hoc (contributors, CI).
LOCAL_IDENTITY="Stats Local Signing"
if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$LOCAL_IDENTITY\""; then
    CODESIGN_IDENTITY="$LOCAL_IDENTITY"
  else
    CODESIGN_IDENTITY="-"
  fi
fi
