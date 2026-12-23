#!/bin/sh
# Print the section of CHANGELOG.md for a version, which becomes the text of
# its GitHub release: sh ci/release-notes.sh 0.21.0
# Fails if there is no such section, or it is empty.

[ $# -eq 1 ] || { echo "usage: $0 <version>" >&2; exit 2; }
cd "$(dirname "$0")/.." || exit 1

awk -v version="$1" '
    /^## / { inside = ($2 == version); next }
    inside && !started && /^[ \t]*$/ { next }       # leading blank lines
    inside { started = 1; print }
    END { exit !started }
' CHANGELOG.md || {
    echo "CHANGELOG.md has no text for version $1" >&2
    exit 1
}
