#!/bin/sh
# Do the Swift core and the Kotlin core make the same of a collection?
# Both get the same tracks (read once, by the Mac's tag readers) and
# write the albums in grid order with their sort keys, discs and track
# order, the tracks with jump buttons, Recently Added, the gains and the
# results of a list of searches; the two texts are compared with cmp.
#
#   scripts/parity.sh <folder>        # scans the folder
#   scripts/parity.sh <library.json>  # a saved index, no scan
#   scripts/parity.sh <...> <dir>     # keep the files in <dir>
#
# Needs what `swift build` and `./gradlew :core:test` need.
set -eu
cd "$(dirname "$0")/.."
SOURCE="$1"
DIR="${2:-$(mktemp -d)}"
mkdir -p "$DIR"
DIR="$(cd "$DIR" && pwd)"
rm -f "$DIR/swift.txt" "$DIR/kotlin.txt"
swift run -c release crate-scan "$SOURCE" --parity "$DIR"
(cd android && CRATE_PARITY="$DIR" ./gradlew -q :core:test --tests '*ParityCheck*' --rerun)
if cmp -s "$DIR/swift.txt" "$DIR/kotlin.txt"; then
    echo "the same: $(wc -l < "$DIR/swift.txt" | tr -d ' ') lines ($DIR)"
else
    echo "different ($DIR/swift.txt, $DIR/kotlin.txt):"
    diff "$DIR/swift.txt" "$DIR/kotlin.txt" | head -40
    exit 1
fi
