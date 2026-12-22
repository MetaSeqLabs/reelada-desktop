#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-run}
name=ReeladaCommunity
case "$mode" in run|--verify|--build-only|--release) ;; *) exit 2 ;; esac
if pgrep -x "$name" >/dev/null; then
  echo "Quit the community build first to protect active downloads." >&2
  exit 1
fi
/usr/bin/ruby script/check-release.rb
config=debug
if [[ "$mode" == --release ]]; then config=release; fi
swift build -c "$config" --product "$name"
bin="$(swift build -c "$config" --show-bin-path)/$name"
mkdir -p dist
stage=$(mktemp -d "$PWD/dist/stage.XXXXXXXX")
app="$stage/$name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
locale_dir="$app/Contents/Resources/locales"
mkdir "$locale_dir"
source_dir=Sources/ClipRayDesktop/locales
for file in "$source_dir"/*.json; do
  install -m 644 "$file" "$locale_dir/"
done
/usr/bin/ruby script/check-release.rb "$locale_dir"
install -m 755 "$bin" "$app/Contents/MacOS/$name"
install -m 644 script/Info.plist "$app/Contents/Info.plist"
install -m 644 LICENSE "$app/Contents/Resources/GPL.txt"
install -m 644 Shared/LICENSE "$app/Contents/Resources/Apache.txt"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e "dist/$name.app" ]]; then
  [[ ! -L "dist/$name.app" && "$(plutil -extract CFBundleIdentifier raw "dist/$name.app/Contents/Info.plist")" == org.reelada.community.desktop ]] || exit 1
  swift -e 'import Foundation
    let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
    _ = try FileManager.default.replaceItemAt(paths[1], withItemAt: paths[0])' "$app" "$PWD/dist/$name.app"
else
  mv "$app" "dist/$name.app"
fi
rmdir "$stage"
app="$PWD/dist/$name.app"
if [[ "$mode" == --build-only || "$mode" == --release ]]; then exit 0; fi
/usr/bin/open -n "$app"
if [[ "$mode" == --verify ]]; then
  sleep 2
  pgrep -x "$name"
fi
