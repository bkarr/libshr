#!/bin/sh
# Check that a release tag, the version in each file that states it, and
# CHANGELOG.md agree: sh ci/release-check.sh v0.21.0

[ $# -eq 1 ] || { echo "usage: $0 <tag>" >&2; exit 2; }
cd "$(dirname "$0")/.." || exit 1

version=$(cat VERSION)
failed=0

wrong() {
    echo "release-check: $*" >&2
    failed=1
}

[ "$1" = "v$version" ] || wrong "the tag is $1, but VERSION says $version"

for f in README.md CLAUDE.md; do
    stated=$(awk '$1 == "Version:" { print $2; exit }' "$f")
    [ "$stated" = "$version" ] ||
        wrong "$f says version '$stated', but VERSION says $version"
done

sh ci/release-notes.sh "$version" > /dev/null || failed=1

[ $failed -eq 0 ] && echo "release-check: $1 is ready"
exit $failed
