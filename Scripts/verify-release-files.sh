#!/bin/bash
# Checks the folder a release is published from: a file for every system, none missing, none extra, and each the same as
# when its checksum was made.
set -euo pipefail

if (( $# != 2 )); then
  echo "usage: Scripts/verify-release-files.sh <version> <folder>" >&2
  exit 64
fi
version=$1
if ! [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "version must use numeric semantic versioning, for example 0.1.0" >&2
  exit 64
fi
cd "$2"

files=(
  "Tokenboard-$version.zip"
  "tokenboard_${version}_amd64.deb"
  "tokenboard_${version}_arm64.deb"
  "tokenboard-$version-linux-amd64.tar.gz"
  "tokenboard-$version-linux-arm64.tar.gz"
  "Tokenboard-$version-windows-x64-setup.exe"
)
expected=$(for file in "${files[@]}"; do printf '%s\n' "$file" "$file.sha256"; done | LC_ALL=C sort)
found=$(find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort)
if [[ $found != "$expected" ]]; then
  echo "the release would not have exactly the files it should (< missing, > extra):" >&2
  diff <(printf '%s\n' "$expected") <(printf '%s\n' "$found") | grep '^[<>]' >&2 || true
  exit 65
fi

for file in "${files[@]}"; do
  # A checksum of another file would pass the check below.
  if [[ $(wc -l < "$file.sha256") -ne 1 || $(cut -c67- "$file.sha256") != "$file" ]]; then
    echo "$file.sha256 is not about $file" >&2
    exit 65
  fi
  shasum -a 256 -c "$file.sha256" || exit 65
done
