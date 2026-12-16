#!/bin/zsh
set -euo pipefail

configuration=${1:-debug}
architecture=${2:-native}
if [[ "$configuration" != "debug" && "$configuration" != "release" ]]; then
  print -u2 "usage: Scripts/build-app.sh <debug|release> [native|universal]"
  exit 64
fi
if [[ "$architecture" != "native" && "$architecture" != "universal" ]]; then
  print -u2 "usage: Scripts/build-app.sh <debug|release> [native|universal]"
  exit 64
fi

discord_application_id=${TOKENBOARD_DISCORD_APPLICATION_ID:-}
if [[ -z "$discord_application_id" && "$configuration" == "release" ]]; then
  print -u2 "TOKENBOARD_DISCORD_APPLICATION_ID is required for release builds"
  exit 78
fi
if [[ -n "$discord_application_id" ]]; then
  if (( ${#discord_application_id} < 17 || ${#discord_application_id} > 20 )) \
      || [[ "$discord_application_id" == *[!0-9]* ]] \
      || [[ -z "${discord_application_id//0/}" ]]; then
    print -u2 "TOKENBOARD_DISCORD_APPLICATION_ID must be a 17-20 digit public application ID"
    exit 78
  fi
fi

script_dir=${0:A:h}
repository_root=${script_dir:h}
cd "$repository_root"

destination="$repository_root/.build/$configuration/Tokenboard.app"
if [[ "$destination" != "$repository_root/.build/"* ]]; then
  print -u2 "refusing unexpected destination: $destination"
  exit 65
fi

staging_root=$(mktemp -d "${TMPDIR:-/tmp}/tokenboard-app.XXXXXX")
trap '/bin/rm -rf -- "$staging_root"' EXIT
staging_app="$staging_root/Tokenboard.app"
mkdir -p "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources"

if [[ "$architecture" == "universal" ]]; then
  binary_paths=()
  for target_architecture in arm64 x86_64; do
    target_triple="$target_architecture-apple-macosx14.0"
    swift build -c "$configuration" --product TokenboardApp --triple "$target_triple"
    binary_dir=$(swift build -c "$configuration" --show-bin-path --triple "$target_triple")
    # The Swift Build backend shares one product directory across triples, so keep each slice before the next
    # build overwrites it.
    slice="$staging_root/TokenboardApp-$target_architecture"
    ditto "$binary_dir/TokenboardApp" "$slice"
    if [[ "$(/usr/bin/lipo -archs "$slice")" != "$target_architecture" ]]; then
      print -u2 "expected a $target_architecture binary, found: $(/usr/bin/lipo -archs "$slice")"
      exit 65
    fi
    binary_paths+=("$slice")
  done
  /usr/bin/lipo -create "${binary_paths[@]}" -output "$staging_app/Contents/MacOS/TokenboardApp"
else
  swift build -c "$configuration" --product TokenboardApp
  binary_dir=$(swift build -c "$configuration" --show-bin-path)
  ditto "$binary_dir/TokenboardApp" "$staging_app/Contents/MacOS/TokenboardApp"
fi

ditto Resources/Info.plist "$staging_app/Contents/Info.plist"
if [[ -z "$discord_application_id" ]]; then
  /usr/libexec/PlistBuddy \
    -c "Delete :TokenboardDiscordApplicationID" \
    "$staging_app/Contents/Info.plist"
else
  /usr/libexec/PlistBuddy \
    -c "Set :TokenboardDiscordApplicationID $discord_application_id" \
    "$staging_app/Contents/Info.plist"
fi
"$repository_root/Scripts/generate-app-icon.sh" \
  "$repository_root/Resources/AppIcon.png" \
  "$staging_app/Contents/Resources/Tokenboard.icns"
if [[ -f Resources/tokenboard-pricing.json ]]; then
  ditto Resources/tokenboard-pricing.json "$staging_app/Contents/Resources/tokenboard-pricing.json"
fi
sign_identity=${TOKENBOARD_SIGN_IDENTITY:--}
sign_arguments=(--force --sign "$sign_identity")
if [[ "$sign_identity" != "-" ]]; then
  sign_arguments+=(--options runtime --timestamp)
fi
codesign "${sign_arguments[@]}" "$staging_app"

/bin/rm -rf -- "$destination"
ditto "$staging_app" "$destination"
print "$destination"
