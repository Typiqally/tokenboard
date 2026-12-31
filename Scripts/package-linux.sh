#!/bin/bash
# Builds the Linux app and packs it twice: a .deb, and a .tar.gz to unpack into ~/.local on any other distribution.
# Run on Linux, on the oldest distribution the packages are for: they need its C library or a newer one.
set -euo pipefail

if (( $# < 1 || $# > 2 )); then
  echo "usage: Scripts/package-linux.sh <version> [output-directory]" >&2
  exit 64
fi
version=$1
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version must use numeric semantic versioning, for example 0.1.0" >&2
  exit 64
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
output=${2:-$root/.build/artifacts}
scratch=${TOKENBOARD_BUILD_DIRECTORY:-$root/.build/linux-release}
mkdir -p "$output"
output="$(cd "$output" && pwd)"

# One version for every system, in the Mac app's own list.
app_version=$(grep -A1 '<key>CFBundleShortVersionString</key>' "$root/Resources/Info.plist" \
  | sed -n 's/.*<string>\(.*\)<\/string>.*/\1/p')
if [[ $app_version != "$version" ]]; then
  echo "release version $version does not match app version $app_version" >&2
  exit 65
fi
discord=${TOKENBOARD_DISCORD_APPLICATION_ID:-}
if ! [[ $discord =~ ^[0-9]{17,20}$ && $discord =~ [1-9] ]]; then
  echo "TOKENBOARD_DISCORD_APPLICATION_ID must be a 17-20 digit public application ID" >&2
  exit 78
fi

case $(uname -m) in
  x86_64) architecture=amd64 ;;
  aarch64) architecture=arm64 ;;
  *) echo "no package for $(uname -m)" >&2; exit 69 ;;
esac
package="$output/tokenboard_${version}_$architecture.deb"
archive="$output/tokenboard-$version-linux-$architecture.tar.gz"
for artifact in "$package" "$archive"; do
  if [[ -e $artifact || -e $artifact.sha256 ]]; then
    echo "refusing to overwrite $artifact" >&2
    exit 73
  fi
done

# Swift's own libraries go inside, so nothing but the system's GTK has to be installed. Only the libraries the app
# itself calls are named, not every one GTK's build settings list.
build=(swift build --package-path "$root" --scratch-path "$scratch" -c release --product tokenboard-app
  --static-swift-stdlib -Xlinker --as-needed -Xlinker --gc-sections)
"${build[@]}"

stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
tree="$stage/tree"
share="$tree/usr/share"
install -Dm755 "$("${build[@]}" --show-bin-path)/tokenboard-app" "$tree/usr/bin/tokenboard-app"
strip --strip-all "$tree/usr/bin/tokenboard-app"
install -Dm644 "$root/Resources/tokenboard-pricing.json" "$share/tokenboard-app/tokenboard-pricing.json"
install -Dm644 -t "$share/tokenboard-app/fonts" "$root"/Resources/Fonts/*
printf '{"version": "%s", "discordApplicationID": "%s"}\n' "$version" "$discord" > "$share/tokenboard-app/about.json"
chmod 644 "$share/tokenboard-app/about.json"
install -Dm644 -t "$share/applications" "$root/Resources/Linux/com.tokenboard.Tokenboard.desktop"
for icon in "$root"/Resources/Linux/icons/hicolor/scalable/*/*.svg; do
  install -Dm644 "$icon" "$share/icons/hicolor/${icon#"$root"/Resources/Linux/icons/hicolor/}"
done
find "$tree" -type d -exec chmod 755 {} +

# Files dated by the last commit, so the same source gives the same package.
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git -C "$root" log -1 --format=%ct 2>/dev/null || date +%s)}
find "$tree" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
# Files alone: an entry for a folder would give the user's own ~/.local/share its permissions.
(cd "$tree/usr" && find bin share -type f -print0 | LC_ALL=C sort -z) |
  tar -C "$tree/usr" --owner=0 --group=0 --numeric-owner -czf "$archive" --null --files-from=-
entries=$(tar -tzf "$archive")
if grep -qE '/$|^share/tokenboard/' <<<"$entries"; then
  echo "the archive would change folders of the user" >&2
  exit 70
fi

mkdir "$tree/DEBIAN"
# GTK draws its icons and ours with librsvg. curl reads prices and releases, for people who allow that.
cat > "$tree/DEBIAN/control" <<CONTROL
Package: tokenboard
Version: $version
Architecture: $architecture
Maintainer: Tokenboard contributors <Typiqally@users.noreply.github.com>
Homepage: https://github.com/Typiqally/tokenboard
Section: utils
Priority: optional
Installed-Size: $(du -sk --exclude=DEBIAN "$tree" | cut -f1)
Depends: libgtk-4-1 (>= 4.14), libfontconfig1, libx11-6, libsqlite3-0, libstdc++6, libc6 (>= 2.38), adwaita-icon-theme, hicolor-icon-theme, librsvg2-common, curl, ca-certificates
Description: Your AI coding day, read from the logs on this computer
 Shows today's focus time, tokens and estimated cost of Claude Code, Codex
 and other AI coding tools, from the tray and in a small window. Everything
 is read from the logs these tools keep on this computer.
CONTROL
dpkg-deb --root-owner-group --build "$tree" "$package" >/dev/null

for artifact in "$package" "$archive"; do
  (cd "$output" && sha256sum "$(basename "$artifact")" > "$(basename "$artifact").sha256" && cat "$(basename "$artifact").sha256")
done
