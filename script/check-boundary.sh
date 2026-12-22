#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")/.."
swift package dump-package | /usr/bin/ruby -rjson -e '
  p = JSON.parse(STDIN.read)
  abort "Unexpected product" unless p["products"].map{|t|t["name"]}.sort == %w[ClipRayCore ReeladaCommunity]
  abort "External dependencies" unless p["dependencies"].empty?
  graph = p["targets"].map { |t| [t["name"], t["dependencies"].map { |d| d.fetch("byName").first }] }.to_h
  abort "Unexpected dependency graph" unless graph == {
    "ClipRayCore" => [], "ClipRayDesktop" => ["ClipRayCore"],
    "ClipRayCoreTests" => ["ClipRayCore"], "ClipRayDesktopTests" => ["ClipRayDesktop","ClipRayCore"]
  }
  core = p["targets"].find{|t|t["name"]=="ClipRayCore"}
  abort "Core must be independent" unless core && core["dependencies"].empty? && core["path"]=="Shared/Sources"
  abort "Unexpected target" unless p["targets"].map{|t|t["name"]}.sort == %w[ClipRayCore ClipRayCoreTests ClipRayDesktop ClipRayDesktopTests]
'
test "$(shasum -a 256 LICENSE | cut -d' ' -f1)" = 3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986
test "$(shasum -a 256 Shared/LICENSE | cut -d' ' -f1)" = cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
test -x script/build_and_run.sh
/usr/bin/ruby script/check-release.rb
echo 'Community package boundaries OK'
