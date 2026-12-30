#!/bin/bash
# Compiles swift-crypto alone, for CI to keep between runs: it takes most of a Linux build and hardly ever changes. The
# options that affect compiling must match those of the build that follows, or that build compiles it again.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

case ${1:-} in
  tests)
    swift build --target Crypto
    # For the release command, which the same job builds.
    swift build -c release --target Crypto
    ;;
  packages)
    # As in Scripts/package-linux.sh.
    swift build -c release --target Crypto --scratch-path .build/linux-release --static-swift-stdlib
    ;;
  *)
    echo "usage: Scripts/build-linux-dependencies.sh <tests|packages>" >&2
    exit 64
    ;;
esac
