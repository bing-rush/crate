#!/bin/sh
# Does repeats.c (Android's search for what a track plays more than once)
# find what the Swift core finds? Makes three small tracks of chords in
# a scratch folder (a passage that comes again, a track going round, one
# without repeats), runs both over the very same samples (11025 Hz, one
# channel, 16 bit) and compares the families; the C runs under the
# address and undefined-behaviour sanitizers.
#
#   scripts/repeats-check.sh
#
# Needs what `swift build` needs, a C compiler and python3.
set -eu
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
trap 'rm -rf "$DIR"' EXIT
python3 - "$DIR" <<'PY'
import math, random, struct, sys, wave
rate = 11025
random.seed(19)
def chords(seconds):
    out = []
    while len(out) < seconds * rate:
        tones = [110 * 2 ** (random.randrange(24) / 12) for _ in range(3)]
        for i in range(int(rate * random.uniform(0.4, 1.2))):
            out.append(int(6000 * sum(math.sin(2 * math.pi * f * i / rate) for f in tones)))
    return out[:int(seconds * rate)]
def save(name, samples):
    with wave.open(sys.argv[1] + '/' + name, 'wb') as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(rate)
        w.writeframes(struct.pack('<%dh' % len(samples), *samples))
a = chords(12)
save('again.wav', a + chords(15) + a + chords(20) + a + chords(10))
save('round.wav', chords(10) + chords(9) * 8 + chords(10))
save('none.wav', chords(90))
PY
cc -O1 -g -fsanitize=address,undefined -ffp-contract=off -DCRATE_REPEATS_CLI \
    android/app/src/main/cpp/repeats.c -o "$DIR/repeats" -lm
swift build -c release --product crate-scan >/dev/null
BIN="$(swift build -c release --show-bin-path)/crate-scan"
for name in again round none; do
    # A WAV as python writes it is 44 bytes of header and the samples.
    c="$(tail -c +45 "$DIR/$name.wav" | "$DIR/repeats" 11025 1 || true)"
    swift="$("$BIN" "$DIR/$name.wav" --repeats | cut -f3)"
    if [ "$c" != "$swift" ]; then
        echo "different for $name:"; echo "  C:     $c"; echo "  Swift: $swift"
        exit 1
    fi
    case "$name" in
        none) [ -z "$c" ] || { echo "repeats in a track without: $c"; exit 1; } ;;
        *) [ -n "$c" ] || { echo "no repeats found in $name"; exit 1; } ;;
    esac
    echo "$name: $c"
done
echo "the same"
