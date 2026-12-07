# Sourced by the build scripts: point DEVELOPER_DIR at the newest installed Xcode.
# An explicit DEVELOPER_DIR, or an xcode-select path that is a full Xcode, wins.
if [[ -z "${DEVELOPER_DIR:-}" ]] && ! xcodebuild -version >/dev/null 2>&1; then
  XCODE_APP=$(mdfind "kMDItemCFBundleIdentifier == 'com.apple.dt.Xcode'" | while IFS= read -r app; do
    version=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null) && printf '%s\t%s\n' "$version" "$app"
  done | sort -V | tail -1 | cut -f2)
  if [[ -z "$XCODE_APP" ]]; then
    echo "❌ Xcode not found. Please install Xcode 26.3" >&2
    exit 1
  fi
  export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
fi
