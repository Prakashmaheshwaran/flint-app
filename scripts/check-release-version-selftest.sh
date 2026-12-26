#!/usr/bin/env bash
set -eu
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/ios-app"
echo 'MARKETING_VERSION: "1.2.3"' > "$fixture/ios-app/project.yml"
echo '## [1.2.3]' > "$fixture/CHANGELOG.md"
check() { ROOT="$fixture" bash scripts/check-release-version.sh "$1"; }
check v1.2.3
check v1.2.3-rc.1
if check v1.2.4; then exit 1; fi
if check invalid; then exit 1; fi
echo '## [Unreleased]' > "$fixture/CHANGELOG.md"
if check v1.2.3; then exit 1; fi
