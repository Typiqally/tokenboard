#!/bin/bash
# What building and testing on Ubuntu 24.04 or Debian 13 needs besides Swift. Run as root.
set -euo pipefail
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  pkg-config libgtk-4-dev libsqlite3-dev sqlite3 \
  curl ca-certificates git adwaita-icon-theme librsvg2-common fonts-cantarell xvfb xauth dbus
