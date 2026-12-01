#!/usr/bin/env bash
# Linux build; Windows builds use desktop/windows/build.ps1 on Windows.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
dart=${DART:-$HOME/.local/opt/flutter/bin/dart}
output=${1:-$root/build/desktop-linux}
mkdir -p "$output"
output=$(cd "$output" && pwd)
work=$(mktemp -d "$(dirname "$output")/.desktop-build-XXXXXXXX")
bundle=$work/$(basename "$output")
mkdir -p "$bundle/desktop"
trap 'rm -rf -- "$work"' EXIT
(cd "$root/core" && "$dart" pub get && "$dart" compile exe bin/lanlet.dart -o "$bundle/lanlet")
"$dart" "$root/tools/stage-desktop.dart" linux "$root" "$bundle"
tar -C "$work" -czf "$work/desktop-linux.tar.gz" "$(basename "$bundle")"
# Retain the traditional unpacked build without deleting unrelated caller files.
cp -R "$bundle/." "$output/"
# The private stage is on the destination filesystem, so rename publishes atomically.
mv -f -- "$work/desktop-linux.tar.gz" "$output.tar.gz"
