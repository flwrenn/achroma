#!/bin/sh
# Runs the checks CI runs. With no argument, runs all of them.
#   scripts/check.sh lint   toolchain, formatting, commit messages
#   scripts/check.sh test   build and test
#   scripts/check.sh bundle build the release app bundle
# Commit messages are checked over $CHECK_RANGE, default origin/main..HEAD. Set it empty to skip.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
step() { printf '\n==> %s\n' "$*"; }

lint() {
	step "Toolchain"
	want="Xcode $(cat .xcode-version)"
	have=$(xcodebuild -version | sed -n 1p)
	if [ "$have" != "$want" ]; then
		echo "$have is selected, this repository builds with $want (.xcode-version)." >&2
		echo "Select it with xcode-select or DEVELOPER_DIR." >&2
		exit 1
	fi
	echo "$have, $(swift --version 2>/dev/null | sed -n 's/.*\(Swift version [0-9.]*\).*/\1/p')"

	step "Format"
	swift format lint --strict --recursive --parallel Package.swift Sources Tests scripts

	step "Clocks"
	if grep -rniw --include='*.swift' -e 'TimelineView' -e 'phaseAnimator' -e 'keyframeAnimator' -e 'repeatForever' Sources |
		grep -v '^Sources/AchromaUI/Controls/Clock.swift:'; then
		echo "Animate through Clock or Pulse in Sources/AchromaUI/Controls/Clock.swift, which stop while the window is off screen." >&2
		exit 1
	fi
	if grep -rnE --include='*.swift' '\bCA(DisplayLink|Transition|AnimationGroup|[A-Za-z]*Animation)\b' Sources |
		grep -v '^Sources/AchromaUI/Controls/EffectDot.swift:'; then
		echo "Play a precomputed color loop the way EffectDot does, or animate through Clock in Sources/AchromaUI/Controls/Clock.swift." >&2
		exit 1
	fi

	range=${CHECK_RANGE-origin/main..HEAD}
	if [ -n "$range" ]; then
		step "Commit messages ($range)"
		scripts/commit-lint.sh "$range"
	fi
}

test_() {
	step "Build"
	swift build --build-tests
	step "Test"
	swift test --skip-build
}

bundle() {
	step "Release bundle"
	scripts/bundle.sh
}

case ${1-all} in
lint) lint ;;
test) test_ ;;
bundle) bundle ;;
all)
	lint
	test_
	bundle
	;;
*) echo "usage: scripts/check.sh [lint|test|bundle]" >&2 && exit 2 ;;
esac
