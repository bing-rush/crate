// Copyright (C) 2026 Christian Kierdorf
// SPDX-License-Identifier: GPL-3.0-or-later

// What a track plays more than once: the Swift core's `Repeats`, step
// for step, for the practice sheet. Behind
// de.schliweb.crate.library.NativeRepeats. See Repeats.swift for why it
// is done this way and what was measured.
//
// The sound comes in as one channel of floats at the file's rate and is
// brought to 11025 Hz on the way (each sample is dealt out to the two output
// samples it lies between, a triangle as the low-pass: all the harmony
// under 2 kHz needs). At the end: the strength of the twelve pitch
// classes per quarter second, every quarter second compared with every
// other, the runs that stay alike with a shift, and those about the
// same passage gathered into families.
//
// In C because of the comparison (it grows with the square of the
// length) and the 43 transforms a second; Kotlin would take many times
// as long on a phone.

#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define RATE 11025.0
#define SIZE 4096
#define HOP 256
#define CELL 0.25
#define LONGEST (12 * 60)   // seconds; longer tracks are left alone
#define WINDOW 8            // cells a place must stay alike over (2 s)
#define QUANTILE 0.97
#define BRIDGE 2            // cells a run may miss
#define LEAST 32            // the shortest repeat, in cells (8 s)
#define EDGE 0.3f
#define FLAT 0.1f           // how far a row's best places must beat its middle one
#define QUIET 3.1622777e-5f  // a cell under this share of the loudest one's energy is a pause
#define STILL 0.3f          // passing at this share of the shifts of 2 to 8 s, a passage stands still
#define MOST 5              // families a track gets at most
#define RATIO 0.6
#define SHARE 0.7

typedef struct {
    double step;       // source samples per output sample
    int channels;
    int64_t frames;    // source frames so far
    float *samples;    // the sound at 11025 Hz, the last two still open
    size_t count, cap;
    int failed;        // out of memory, or the track is too long
} repeats;

typedef struct { int start, lag, length; } stripe;
typedef struct { int start, length; } place;

static void release(repeats *r) {
    if (!r) return;
    free(r->samples);
    free(r);
}

static repeats *repeats_open(int rate, int channels) {
    // Not under 11025 Hz: dealing samples out is no way to make more of
    // them (the sums come out uneven). Such files get no repeats.
    if (rate < 11025 || rate > 384000 || channels <= 0 || channels > 64) return NULL;
    repeats *r = calloc(1, sizeof(repeats));
    if (!r) return NULL;
    r->step = rate / RATE;
    r->channels = channels;
    return r;
}

// One source sample, already mixed to one channel.
static inline void deal(repeats *r, float value) {
    double position = (double) r->frames / r->step;
    size_t index = (size_t) position;
    float part = (float) (position - (double) index);
    if (index + 2 > r->cap) {
        size_t cap = r->cap ? r->cap * 2 : 1 << 16;
        if ((double) cap / RATE > LONGEST + 60 && (double) index / RATE > LONGEST) { r->failed = 1; return; }
        float *grown = realloc(r->samples, sizeof(float) * cap);
        if (!grown) { r->failed = 1; return; }
        memset(grown + r->cap, 0, sizeof(float) * (cap - r->cap));
        r->samples = grown;
        r->cap = cap;
    }
    float scaled = value / (float) r->step;
    r->samples[index] += scaled * (1 - part);
    r->samples[index + 1] += scaled * part;
    if (index + 2 > r->count) r->count = index + 2;
    r->frames++;
}

#ifdef CRATE_REPEATS_CLI
static int repeats_add16(repeats *r, const int16_t *data, size_t frames) {
    const int channels = r->channels;
    const float scale = 1.0f / (32768.0f * (float) channels);
    for (size_t i = 0; i < frames && !r->failed; i++) {
        int32_t sum = 0;
        for (int c = 0; c < channels; c++) sum += data[i * (size_t) channels + c];
        deal(r, (float) sum * scale);
    }
    return !r->failed;
}
#endif

static int repeats_addf(repeats *r, const float *data, size_t frames) {
    const int channels = r->channels;
    for (size_t i = 0; i < frames && !r->failed; i++) {
        float sum = 0;
        for (int c = 0; c < channels; c++) {
            float v = data[i * (size_t) channels + c];
            if (v == v && v <= 1e9f && v >= -1e9f) sum += v;   // what is no number counts as silence
        }
        deal(r, sum / (float) channels);
    }
    return !r->failed;
}

// The transform: 4096 points, in place, radix 2.
typedef struct { float *cosines, *sines; int *reversed; } fft;

static int fft_make(fft *f) {
    f->cosines = malloc(sizeof(float) * SIZE / 2);
    f->sines = malloc(sizeof(float) * SIZE / 2);
    f->reversed = malloc(sizeof(int) * SIZE);
    if (!f->cosines || !f->sines || !f->reversed) return 0;
    for (int i = 0; i < SIZE / 2; i++) {
        f->cosines[i] = (float) cos(2 * M_PI * i / SIZE);
        f->sines[i] = (float) -sin(2 * M_PI * i / SIZE);
    }
    int bits = 0;
    while ((1 << bits) < SIZE) bits++;
    for (int i = 0; i < SIZE; i++) {
        int x = 0;
        for (int b = 0; b < bits; b++) if (i & (1 << b)) x |= 1 << (bits - 1 - b);
        f->reversed[i] = x;
    }
    return 1;
}

static void fft_free(fft *f) {
    free(f->cosines);
    free(f->sines);
    free(f->reversed);
}

static void fft_run(const fft *f, float *re, float *im) {
    for (int i = 0; i < SIZE; i++) {
        int j = f->reversed[i];
        if (j > i) { float t = re[i]; re[i] = re[j]; re[j] = t; }
    }
    memset(im, 0, sizeof(float) * SIZE);
    for (int half = 1; half < SIZE; half <<= 1) {
        int stride = SIZE / (half << 1);
        for (int start = 0; start < SIZE; start += half << 1) {
            for (int k = 0; k < half; k++) {
                float wr = f->cosines[k * stride], wi = f->sines[k * stride];
                int a = start + k, b = a + half;
                float xr = re[b] * wr - im[b] * wi, xi = re[b] * wi + im[b] * wr;
                re[b] = re[a] - xr; im[b] = im[a] - xi;
                re[a] += xr; im[a] += xi;
            }
        }
    }
}

// Twelve numbers per cell, each cell of length one. NULL when there is
// too little sound or no memory.
static float *chroma(const float *samples, size_t total, int *cells_out) {
    if (total < SIZE) return NULL;
    fft f = {0};
    float *window = malloc(sizeof(float) * SIZE);
    float *re = malloc(sizeof(float) * SIZE), *im = malloc(sizeof(float) * SIZE);
    int *pitch_class = malloc(sizeof(int) * SIZE / 2);
    size_t frames = (total - SIZE) / HOP + 1;
    int count = (int) ((double) ((frames - 1) * HOP + SIZE / 2) / RATE / CELL) + 1;
    float *cells = calloc((size_t) count * 12, sizeof(float));
    float *energy = calloc((size_t) count, sizeof(float));
    if (!fft_make(&f) || !window || !re || !im || !pitch_class || !cells || !energy) {
        fft_free(&f); free(window); free(re); free(im); free(pitch_class); free(cells); free(energy);
        return NULL;
    }
    // The window and the transform's scale are Accelerate's, so that
    // the compression below sees the numbers the Mac sees.
    for (int i = 0; i < SIZE; i++) window[i] = (float) (0.816496580927726 * (1 - cos(2 * M_PI * i / SIZE)));
    for (int k = 0; k < SIZE / 2; k++) {
        double frequency = k * RATE / SIZE;
        pitch_class[k] = -1;
        if (k >= 1 && frequency >= 80 && frequency <= 2000) {
            int note = (int) lround(12 * log2(frequency / 440));
            pitch_class[k] = ((note % 12) + 12) % 12;
        }
    }
    for (size_t frame = 0; frame < frames; frame++) {
        const float *from = samples + frame * HOP;
        for (int i = 0; i < SIZE; i++) re[i] = from[i] * window[i];
        fft_run(&f, re, im);
        // A frame belongs to the cell its middle lies in.
        size_t index = (size_t) ((double) (frame * HOP + SIZE / 2) / RATE / CELL);
        float *row = cells + index * 12;
        for (int k = 1; k < SIZE / 2; k++) {
            if (pitch_class[k] < 0) continue;
            // Compressed: a loud bass note must not drown the chord.
            float power = 4 * (re[k] * re[k] + im[k] * im[k]);
            row[pitch_class[k]] += logf(1 + 100 * sqrtf(power));
            energy[index] += power;
        }
    }
    // A cell far under the loudest one is a pause, whatever hiss or hum
    // fills it, and stays all zero: made of length one like the others,
    // the noise floor of two pauses was the best repeat of the track.
    float loudest = 0;
    for (int c = 0; c < count; c++) if (energy[c] > loudest) loudest = energy[c];
    float quiet = loudest * QUIET;
    for (int c = 0; c < count; c++) {
        float norm = 0;
        for (int k = 0; k < 12; k++) norm += cells[c * 12 + k] * cells[c * 12 + k];
        norm = sqrtf(norm);
        if (norm > 1e-6f && energy[c] > quiet) {
            for (int k = 0; k < 12; k++) cells[c * 12 + k] /= norm;
        } else {
            for (int k = 0; k < 12; k++) cells[c * 12 + k] = 0;
        }
    }
    fft_free(&f); free(window); free(re); free(im); free(pitch_class); free(energy);
    *cells_out = count;
    return cells;
}

static int by_value(const void *a, const void *b) {
    float x = *(const float *) a, y = *(const float *) b;
    return x < y ? -1 : x > y;
}

// Longest first, then by shift and start: the order every later step
// relies on.
static int by_length(const void *a, const void *b) {
    const stripe *x = a, *y = b;
    if (x->length != y->length) return y->length - x->length;
    if (x->lag != y->lag) return x->lag - y->lag;
    return x->start - y->start;
}

typedef struct { stripe *items; int count, cap; } stripes;

static int push(stripes *s, stripe item) {
    if (s->count == s->cap) {
        int cap = s->cap ? s->cap * 2 : 64;
        stripe *grown = realloc(s->items, sizeof(stripe) * (size_t) cap);
        if (!grown) return 0;
        s->items = grown;
        s->cap = cap;
    }
    s->items[s->count++] = item;
    return 1;
}

static inline float maxf(float a, float b) { return a > b ? a : b; }

// A passage that stands still (a held tone, a chord left ringing) is
// like itself at whatever shift, and so its halves were each other's
// repeat. What moves is like itself at the shifts of its beat and at
// few others.
static int stands(const float *along, const float *bar, int side, int from, int to) {
    const int last = side - 1;
    int passing = 0, tried = 0;
    for (int shift = WINDOW; shift <= 4 * WINDOW; shift++) {
        int hits = 0, m = 0;
        for (int i = from; i <= to && i + shift <= last; i++) {
            m++;
            if (along[(size_t) i * side + i + shift] >= maxf(bar[i], bar[i + shift])) hits++;
        }
        if (m == 0) continue;
        tried++;
        if (hits * 2 >= m) passing++;
    }
    return tried > 0 && (float) passing >= STILL * (float) tried;
}

// A run of places from `start` to `previous` at one shift, its ends cut
// back to where the likeness comes near what it is inside the run.
static int close_run(stripes *found, const float *along, const float *bar, int side, int lag,
                     int start, int previous, float *values) {
    if (start < 0 || previous - start + WINDOW < LEAST) return 1;
    int n = previous - start + 1;
    for (int i = 0; i < n; i++) values[i] = along[(size_t) (start + i) * side + start + i + lag];
    qsort(values, (size_t) n, sizeof(float), by_value);
    float inside = values[n / 2];
    int from = start, to = previous;
    while (from < to && along[(size_t) from * side + from + lag]
                        < inside - EDGE * (inside - maxf(bar[from], bar[from + lag]))) from++;
    while (to > from && along[(size_t) to * side + to + lag]
                        < inside - EDGE * (inside - maxf(bar[to], bar[to + lag]))) to--;
    if (to - from + WINDOW >= LEAST && !stands(along, bar, side, from, to)) {
        return push(found, (stripe) {from, lag, to - from + WINDOW});
    }
    return 1;
}

// The runs along which the track is like itself with a shift.
static int find_stripes(const float *cells, int n, stripes *kept) {
    const int w = WINDOW, last = n - w;
    if (last <= 3 * w) return 1;
    const int side = last + 1;
    float *likeness = malloc(sizeof(float) * (size_t) n * (size_t) n);
    float *along = malloc(sizeof(float) * (size_t) side * (size_t) side);
    float *bar = malloc(sizeof(float) * (size_t) side);
    float *row = malloc(sizeof(float) * (size_t) (n > side ? n : side));
    int *silent_before = malloc(sizeof(int) * (size_t) (n + 1));
    stripes found = {0};
    int ok = likeness && along && bar && row && silent_before;
    if (ok) {
        // Silence is like nothing, itself included: a place that lies
        // mostly in digital silence is no repeat.
        silent_before[0] = 0;
        for (int c = 0; c < n; c++) {
            int any = 0;
            for (int k = 0; k < 12; k++) if (cells[c * 12 + k] != 0) any = 1;
            silent_before[c + 1] = silent_before[c] + (any ? 0 : 1);
        }
        // How alike any two cells are.
        for (int i = 0; i < n; i++) {
            for (int j = i; j < n; j++) {
                float dot = 0;
                for (int k = 0; k < 12; k++) dot += cells[i * 12 + k] * cells[j * 12 + k];
                likeness[(size_t) i * n + j] = dot;
                likeness[(size_t) j * n + i] = dot;
            }
        }
        // How alike the w cells from i and the w cells from j are: the
        // mean along the diagonal, by a running sum.
        for (int lag = 0; lag <= last; lag++) {
            float sum = 0;
            for (int t = 0; t < w; t++) sum += likeness[(size_t) t * n + t + lag];
            for (int i = 0; ; i++) {
                float value = sum / (float) w;
                along[(size_t) i * side + i + lag] = value;
                along[(size_t) (i + lag) * side + i] = value;
                if (i + lag >= last) break;
                sum += likeness[(size_t) (i + w) * n + i + w + lag] - likeness[(size_t) i * n + i + lag];
            }
        }
        free(likeness);
        likeness = NULL;
        // What a place has to reach: the best 3 % of all the places its
        // row could be laid on, those too near itself left out.
        for (int i = 0; i < side; i++) {
            int m = 0;
            for (int j = 0; j < side; j++) if (abs(j - i) >= w) row[m++] = along[(size_t) i * side + j];
            bar[i] = INFINITY;
            if (m == 0) continue;
            qsort(row, (size_t) m, sizeof(float), by_value);
            int at = (int) ((double) (m - 1) * QUANTILE);
            // Where the best places are hardly better than the usual
            // one (a held chord, a drone) the bar says nothing, and
            // nothing passes it.
            float best = row[at < m - 1 ? at : m - 1], middle = row[m / 2];
            if (best - middle >= FLAT * (1 - middle) && best - middle > 1e-5f) bar[i] = best;
        }
        for (int lag = w; lag <= last && ok; lag++) {
            int start = -1, previous = -1;
            for (int i = 0; i <= last - lag && ok; i++) {
                float value = along[(size_t) i * side + i + lag];
                if (value < bar[i] || value < bar[i + lag]) continue;
                if ((silent_before[i + w] - silent_before[i]) * 2 > w) continue;
                if ((silent_before[i + lag + w] - silent_before[i + lag]) * 2 > w) continue;
                if (start < 0 || i - previous > BRIDGE) {
                    ok = close_run(&found, along, bar, side, lag, start, previous, row);
                    start = i;
                }
                previous = i;
            }
            if (ok) ok = close_run(&found, along, bar, side, lag, start, previous, row);
        }
    }
    if (ok && found.count > 0) {
        // The same run shows at the shifts beside it: the longest stays.
        qsort(found.items, (size_t) found.count, sizeof(stripe), by_length);
        for (int i = 0; i < found.count && ok; i++) {
            stripe s = found.items[i];
            int taken = 0;
            for (int j = 0; j < kept->count && !taken; j++) {
                stripe o = kept->items[j];
                taken = abs(o.lag - s.lag) <= 2 && s.start < o.start + o.length && o.start < s.start + s.length;
            }
            if (!taken) ok = push(kept, s);
        }
    }
    free(likeness); free(along); free(bar); free(row); free(silent_before); free(found.items);
    return ok;
}

static double overlap(place a, place b) {
    int a_end = a.start + a.length, b_end = b.start + b.length;
    int shared = (a_end < b_end ? a_end : b_end) - (a.start > b.start ? a.start : b.start);
    if (shared <= 0) return 0;
    return (double) shared / (double) (a.length < b.length ? a.length : b.length);
}

static int same(place a, place b) {
    int a_end = a.start + a.length, b_end = b.start + b.length;
    int shared = (a_end < b_end ? a_end : b_end) - (a.start > b.start ? a.start : b.start);
    return (double) shared >= 0.6 * (double) (a.length > b.length ? a.length : b.length);
}

static int by_start(const void *a, const void *b) {
    return ((const place *) a)->start - ((const place *) b)->start;
}

typedef struct { place *places; int count, length; } family;

// Most places first, then the longer passage, then the earlier one.
static int by_places(const void *a, const void *b) {
    const family *x = a, *y = b;
    if (x->count != y->count) return y->count - x->count;
    if (x->length != y->length) return y->length - x->length;
    return x->places[0].start - y->places[0].start;
}

// Stripes about the same passage make one family. Writes, into `out`:
// the number of families, then for each its number of places and each
// place's start and end in seconds. Returns how many doubles, 0 on no
// memory.
static int find_families(const stripes *found, int n, double *out, int out_cap) {
    stripes left = {0};
    family *result = NULL;
    int families = 0, ok = 1;
    // A run longer than its shift lies on itself: the track goes round
    // there. Its rounds are the passages, one after the other; a round
    // shorter than the shortest repeat is taken several times over
    // until it is long enough.
    for (int i = 0; i < found->count && ok; i++) {
        stripe s = found->items[i];
        if (s.lag >= s.length) { ok = push(&left, s); continue; }
        int round = s.lag * ((LEAST + s.lag - 1) / s.lag);
        int rounds = (s.lag + s.length) / round;
        for (int index = 0; index < rounds - 1 && ok; index++) {
            ok = push(&left, (stripe) {s.start + index * round, round, round});
        }
    }
    if (ok && left.count > 0) {
        qsort(left.items, (size_t) left.count, sizeof(stripe), by_length);
        result = calloc((size_t) left.count, sizeof(family));
        ok = result != NULL;
    }
    char *used = ok && left.count > 0 ? calloc((size_t) left.count, 1) : NULL;
    if (left.count > 0 && !used) ok = 0;
    for (int first = 0; first < left.count && ok; first++) {
        if (used[first]) continue;
        used[first] = 1;
        stripe seed = left.items[first];
        // At most two places for each stripe.
        place *places = malloc(sizeof(place) * (size_t) (2 * left.count + 2));
        if (!places) { ok = 0; break; }
        int count = 0;
        places[count++] = (place) {seed.start, seed.length};
        places[count++] = (place) {seed.start + seed.lag, seed.length};
        int grew = 1;
        while (grew) {
            grew = 0;
            for (int index = left.count - 1; index > first; index--) {
                if (used[index]) continue;
                stripe other = left.items[index];
                double relative = (double) other.length / (double) seed.length;
                if (relative < RATIO || relative > 1 / RATIO) continue;
                place pair[2] = {{other.start, other.length}, {other.start + other.lag, other.length}};
                int touches = 0;
                for (int p = 0; p < count && !touches; p++) {
                    touches = overlap(places[p], pair[0]) >= SHARE || overlap(places[p], pair[1]) >= SHARE;
                }
                if (!touches) continue;
                for (int q = 0; q < 2; q++) {
                    int known = 0;
                    for (int p = 0; p < count && !known; p++) known = overlap(places[p], pair[q]) >= 0.5;
                    if (known) continue;
                    int length = pair[q].length < seed.length ? pair[q].length : seed.length;
                    places[count++] = (place) {pair[q].start, length};
                    grew = 1;
                }
                used[index] = 1;
            }
        }
        qsort(places, (size_t) count, sizeof(place), by_start);
        // No place of a family lies on another: where two would, the
        // earlier ends where the later begins, and a later one that
        // would leave less than the shortest repeat of it is left out.
        int apart = 0;
        for (int p = 0; p < count; p++) {
            if (apart == 0 || places[apart - 1].start + places[apart - 1].length <= places[p].start) {
                places[apart++] = places[p];
            } else if (places[p].start - places[apart - 1].start >= LEAST) {
                places[apart - 1].length = places[p].start - places[apart - 1].start;
                places[apart++] = places[p];
            }
        }
        count = apart;
        if (count < 2) { free(places); continue; }
        // Not a family that an earlier one already is.
        int known = 0;
        for (int g = 0; g < families && !known; g++) {
            int all = 1;
            for (int p = 0; p < count && all; p++) {
                int any = 0;
                for (int q = 0; q < result[g].count && !any; q++) any = same(result[g].places[q], places[p]);
                all = any;
            }
            known = all;
        }
        if (known) { free(places); continue; }
        result[families++] = (family) {places, count, seed.length};
    }
    int written = 0;
    if (ok) {
        if (families > 1) qsort(result, (size_t) families, sizeof(family), by_places);
        int shown = families < MOST ? families : MOST;
        if (out_cap >= 1) out[written++] = shown;
        for (int g = 0; g < shown; g++) {
            if (written + 1 + 2 * result[g].count > out_cap) { written = 0; break; }
            out[written++] = result[g].count;
            for (int p = 0; p < result[g].count; p++) {
                int end = result[g].places[p].start + result[g].places[p].length;
                out[written++] = result[g].places[p].start * CELL;
                out[written++] = (end < n ? end : n) * CELL;
            }
        }
    }
    for (int g = 0; g < families; g++) free(result[g].places);
    free(result); free(used); free(left.items);
    return written;
}

// All of it, on what `repeats_add*` gathered. Returns how many doubles
// were written to `out`; a track without repeats writes one, a 0.
static int repeats_finish(repeats *r, double *out, int out_cap) {
    if (r->failed || !r->samples) return 0;
    double seconds = (double) r->count / RATE;
    if (seconds > LONGEST || seconds < LEAST * CELL * 2) { out[0] = 0; return 1; }
    int n = 0;
    float *cells = chroma(r->samples, r->count, &n);
    free(r->samples);
    r->samples = NULL;
    r->failed = 1;   // nothing more may be added, nor asked a second time
    if (!cells) return 0;
    stripes found = {0};
    int written = 0;
    if (find_stripes(cells, n, &found)) written = find_families(&found, n, out, out_cap);
    // The last cell may reach past the sound's end.
    for (int g = 0, at = 1; written > 0 && g < (int) out[0]; g++) {
        int places = (int) out[at++];
        for (int p = 0; p < places; p++, at += 2) if (out[at + 1] > seconds) out[at + 1] = seconds;
    }
    free(cells);
    free(found.items);
    return written;
}

#ifdef CRATE_REPEATS_CLI
// For checking against the Swift core on the Mac:
//   cc -O3 -DCRATE_REPEATS_CLI repeats.c -o repeats
//   ffmpeg -i file -f s16le -ac 2 -ar 44100 - | ./repeats 44100 2
#include <stdio.h>
int main(int argc, char **argv) {
    int rate = argc > 1 ? atoi(argv[1]) : 44100, channels = argc > 2 ? atoi(argv[2]) : 2;
    repeats *r = repeats_open(rate, channels);
    if (!r) return 2;
    static int16_t buffer[1 << 16];
    size_t got;
    while ((got = fread(buffer, sizeof(int16_t) * (size_t) channels, (1 << 16) / (size_t) channels, stdin)) > 0) {
        repeats_add16(r, buffer, got);
    }
    static double out[4096];
    int count = repeats_finish(r, out, 4096);
    int at = 1;
    for (int g = 0; count > 0 && g < (int) out[0]; g++) {
        int places = (int) out[at++];
        for (int p = 0; p < places; p++, at += 2) printf("%s%.2f-%.2f", p ? "," : "", out[at], out[at + 1]);
        printf(g + 1 < (int) out[0] ? "|" : "");
    }
    printf("\n");
    release(r);
    return count > 0 ? 0 : 1;
}
#else
#include <jni.h>

// A handle for the other functions, or 0.
JNIEXPORT jlong JNICALL Java_de_schliweb_crate_library_NativeRepeats_open(
        JNIEnv *env, jobject thiz, jint rate, jint channels) {
    return (jlong) (intptr_t) repeats_open(rate, channels);
}

// `frames` samples of one channel, as floats: for audio that came as
// planar arrays and was mixed down in Kotlin.
JNIEXPORT jboolean JNICALL Java_de_schliweb_crate_library_NativeRepeats_addMono(
        JNIEnv *env, jobject thiz, jlong handle, jfloatArray samples, jint frames) {
    repeats *r = (repeats *) (intptr_t) handle;
    if (!r || r->channels != 1 || frames < 0 || (*env)->GetArrayLength(env, samples) < frames) return JNI_FALSE;
    jfloat *data = (*env)->GetPrimitiveArrayCritical(env, samples, NULL);
    if (!data) return JNI_FALSE;
    int ok = repeats_addf(r, data, (size_t) frames);
    (*env)->ReleasePrimitiveArrayCritical(env, samples, data, JNI_ABORT);
    return ok ? JNI_TRUE : JNI_FALSE;
}

// The families: their number, then for each its number of places and
// each place's start and end in seconds. NULL when it could not be done.
JNIEXPORT jdoubleArray JNICALL Java_de_schliweb_crate_library_NativeRepeats_finish(
        JNIEnv *env, jobject thiz, jlong handle) {
    repeats *r = (repeats *) (intptr_t) handle;
    if (!r) return NULL;
    enum { CAP = 8192 };
    double *out = malloc(sizeof(double) * CAP);
    if (!out) return NULL;
    int count = repeats_finish(r, out, CAP);
    jdoubleArray result = NULL;
    if (count > 0) {
        result = (*env)->NewDoubleArray(env, count);
        if (result) (*env)->SetDoubleArrayRegion(env, result, 0, count, out);
    }
    free(out);
    return result;
}

JNIEXPORT void JNICALL Java_de_schliweb_crate_library_NativeRepeats_close(JNIEnv *env, jobject thiz, jlong handle) {
    release((repeats *) (intptr_t) handle);
}
#endif
