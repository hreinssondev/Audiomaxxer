//  dsp_core.c — Audiomaxxer realtime engine. See dsp_core.h for the signal path.
//
//  Rules for everything reachable from amx_render / amx_process:
//  no malloc/free, no locks, no Objective-C, no logging.

#include "dsp_core.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

static inline float f_max(float a, float b) { return a > b ? a : b; }

// ---------------------------------------------------------------------------
// Atomic float helpers (meters)
// ---------------------------------------------------------------------------

typedef _Atomic uint32_t atomic_f32;

static inline uint32_t f2u(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static inline float u2f(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }

static inline void af_store(atomic_f32 *a, float v) {
    atomic_store_explicit(a, f2u(v), memory_order_relaxed);
}
static inline float af_load(atomic_f32 *a) {
    return u2f(atomic_load_explicit(a, memory_order_relaxed));
}
static inline float af_exchange(atomic_f32 *a, float v) {
    return u2f(atomic_exchange_explicit(a, f2u(v), memory_order_relaxed));
}
static inline void af_max(atomic_f32 *a, float v) {
    uint32_t cur = atomic_load_explicit(a, memory_order_relaxed);
    while (u2f(cur) < v &&
           !atomic_compare_exchange_weak_explicit(a, &cur, f2u(v), memory_order_relaxed,
                                                  memory_order_relaxed)) {}
}

// ---------------------------------------------------------------------------
// Resampler: windowed-sinc (Kaiser) with a fractional-phase table and linear
// interpolation between phases. Variable ratio, so it also absorbs clock drift.
// ---------------------------------------------------------------------------

#define RS_TAPS   64
#define RS_HALF   (RS_TAPS / 2)
#define RS_PHASES 512
#define RS_BETA   8.6

struct amx_resampler {
    float *table;      // (RS_PHASES + 1) * RS_TAPS
    float *hist[2];    // planar history
    uint32_t cap;      // capacity of hist, frames
    uint32_t len;      // valid frames in hist
    double pos;        // position of the next output frame in hist
};

static double bessel_i0(double x) {
    double sum = 1.0, term = 1.0, q = x * x / 4.0;
    for (int k = 1; k < 64; k++) {
        term *= q / ((double)k * (double)k);
        sum += term;
        if (term < sum * 1e-17) break;
    }
    return sum;
}

static void rs_build_table(amx_resampler *rs, double cutoff) {
    const double i0b = bessel_i0(RS_BETA);
    for (int p = 0; p <= RS_PHASES; p++) {
        const double frac = (double)p / RS_PHASES;
        float *row = rs->table + (size_t)p * RS_TAPS;
        double sum = 0;
        for (int j = 0; j < RS_TAPS; j++) {
            const double t = (double)(j - (RS_HALF - 1)) - frac;
            double h;
            const double x = cutoff * t;
            h = (fabs(x) < 1e-12) ? cutoff : cutoff * sin(M_PI * x) / (M_PI * x);
            const double u = t / (double)RS_HALF;
            const double w = (fabs(u) >= 1.0) ? 0.0 : bessel_i0(RS_BETA * sqrt(1.0 - u * u)) / i0b;
            h *= w;
            row[j] = (float)h;
            sum += h;
        }
        if (sum != 0) for (int j = 0; j < RS_TAPS; j++) row[j] = (float)(row[j] / sum);
    }
}

amx_resampler *amx_resampler_create(double inRate, double outRate, uint32_t maxIn) {
    amx_resampler *rs = calloc(1, sizeof(*rs));
    if (!rs) return NULL;
    rs->cap = maxIn + 2 * RS_TAPS + 16;
    rs->table = calloc((size_t)(RS_PHASES + 1) * RS_TAPS, sizeof(float));
    rs->hist[0] = calloc(rs->cap, sizeof(float));
    rs->hist[1] = calloc(rs->cap, sizeof(float));
    if (!rs->table || !rs->hist[0] || !rs->hist[1]) { amx_resampler_destroy(rs); return NULL; }
    double cutoff = outRate / inRate;
    if (cutoff > 1.0) cutoff = 1.0;
    rs_build_table(rs, cutoff * 0.94);
    amx_resampler_reset(rs);
    return rs;
}

void amx_resampler_destroy(amx_resampler *rs) {
    if (!rs) return;
    free(rs->table);
    free(rs->hist[0]);
    free(rs->hist[1]);
    free(rs);
}

void amx_resampler_reset(amx_resampler *rs) {
    memset(rs->hist[0], 0, rs->cap * sizeof(float));
    memset(rs->hist[1], 0, rs->cap * sizeof(float));
    rs->len = RS_HALF - 1;
    rs->pos = RS_HALF - 1;
}

uint32_t amx_resampler_latency(const amx_resampler *rs) { (void)rs; return RS_HALF; }

uint32_t amx_resampler_needed(const amx_resampler *rs, uint32_t outFrames, double ratio) {
    if (outFrames == 0) return 0;
    const double last = rs->pos + (double)(outFrames - 1) * ratio;
    const uint32_t needLen = (uint32_t)floor(last) + RS_HALF + 2;
    return needLen > rs->len ? needLen - rs->len : 0;
}

void amx_resampler_push(amx_resampler *rs, const float *in, uint32_t frames) {
    if (rs->len + frames > rs->cap) frames = rs->cap - rs->len;
    float *l = rs->hist[0] + rs->len, *r = rs->hist[1] + rs->len;
    for (uint32_t i = 0; i < frames; i++) {
        l[i] = in[2 * i];
        r[i] = in[2 * i + 1];
    }
    rs->len += frames;
}

void amx_resampler_pull(amx_resampler *rs, float *outL, float *outR, uint32_t outFrames,
                         double ratio) {
    const double pos0 = rs->pos;
    const float *hl = rs->hist[0], *hr = rs->hist[1];
    for (uint32_t n = 0; n < outFrames; n++) {
        const double pos = pos0 + (double)n * ratio;
        const uint32_t i = (uint32_t)pos;
        const double fp = (pos - (double)i) * RS_PHASES;
        uint32_t p = (uint32_t)fp;
        if (p >= RS_PHASES) p = RS_PHASES - 1;
        const float a = (float)(fp - (double)p);
        const float *k0 = rs->table + (size_t)p * RS_TAPS;
        const float *k1 = k0 + RS_TAPS;
        const uint32_t start = i - (RS_HALF - 1);
        if (i + RS_HALF >= rs->len) { outL[n] = 0; outR[n] = 0; continue; }  // not enough input
        float sl = 0, sr = 0;
        for (int j = 0; j < RS_TAPS; j++) {
            const float k = k0[j] + (k1[j] - k0[j]) * a;
            sl += hl[start + j] * k;
            sr += hr[start + j] * k;
        }
        outL[n] = sl;
        outR[n] = sr;
    }
    double pos = pos0 + (double)outFrames * ratio;
    int64_t drop = (int64_t)floor(pos) - (RS_HALF - 1);
    if (drop > (int64_t)rs->len) drop = rs->len;
    if (drop > 0) {
        const uint32_t keep = rs->len - (uint32_t)drop;
        memmove(rs->hist[0], rs->hist[0] + drop, keep * sizeof(float));
        memmove(rs->hist[1], rs->hist[1] + drop, keep * sizeof(float));
        rs->len = keep;
        pos -= (double)drop;
    }
    rs->pos = pos;
}

// ---------------------------------------------------------------------------
// BS2B crossfeed (Bauer stereophonic-to-binaural, after libbs2b by Boris Mikhaylov, MIT).
// Each ear gets its own channel through a gentle high-boost plus the other channel through
// a first-order lowpass, `level` dB lower in the bass; then the whole is scaled so a mono
// signal keeps its bass level.
// ---------------------------------------------------------------------------

typedef struct {
    int32_t on;
    double a0_lo, b1_lo;          // lowpass: crossfeed path
    double a0_hi, a1_hi, b1_hi;   // high-boost: direct path
    double gain;
    double lo[2], hi[2], asis[2]; // state per channel
} crossfeed_t;

static void crossfeed_setup(crossfeed_t *x, int on, double sr, double fcut, double level) {
    x->on = on;
    if (!on) return;
    if (!(fcut >= 300 && fcut <= 2000)) fcut = 700;
    if (!(level >= 1 && level <= 15)) level = 4.5;
    const double GB_lo = level * -5.0 / 6.0 - 3.0;  // lowpass gain, dB
    const double GB_hi = level / 6.0 - 3.0;         // high-boost gain, dB (0 dB is the highs)
    const double G_lo = pow(10, GB_lo / 20.0);
    const double G_hi = 1.0 - pow(10, GB_hi / 20.0);
    const double Fc_hi = fcut * pow(2.0, (GB_lo - 20.0 * log10(G_hi)) / 12.0);

    double k = exp(-2.0 * M_PI * fcut / sr);
    x->b1_lo = k;
    x->a0_lo = G_lo * (1.0 - k);
    k = exp(-2.0 * M_PI * Fc_hi / sr);
    x->b1_hi = k;
    x->a0_hi = 1.0 - G_hi * (1.0 - k);
    x->a1_hi = -k;
    x->gain = 1.0 / (1.0 - G_hi + G_lo);
}

static void crossfeed_reset(crossfeed_t *x) {
    memset(x->lo, 0, sizeof(x->lo));
    memset(x->hi, 0, sizeof(x->hi));
    memset(x->asis, 0, sizeof(x->asis));
}

static void crossfeed_run(crossfeed_t *x, float *l, float *r, uint32_t n) {
    if (!x->on) return;
    double lo0 = x->lo[0], lo1 = x->lo[1], hi0 = x->hi[0], hi1 = x->hi[1];
    double as0 = x->asis[0], as1 = x->asis[1];
    for (uint32_t i = 0; i < n; i++) {
        const double s0 = l[i], s1 = r[i];
        lo0 = x->a0_lo * s0 + x->b1_lo * lo0;
        lo1 = x->a0_lo * s1 + x->b1_lo * lo1;
        hi0 = x->a0_hi * s0 + x->a1_hi * as0 + x->b1_hi * hi0;
        hi1 = x->a0_hi * s1 + x->a1_hi * as1 + x->b1_hi * hi1;
        as0 = s0;
        as1 = s1;
        l[i] = (float)((hi0 + lo1) * x->gain);
        r[i] = (float)((hi1 + lo0) * x->gain);
    }
    // Flush denormals / recover from any instability.
    double *st[6] = { &lo0, &lo1, &hi0, &hi1, &as0, &as1 };
    for (int k = 0; k < 6; k++)
        if (!isfinite(*st[k]) || fabs(*st[k]) < 1e-30) *st[k] = 0;
    x->lo[0] = lo0; x->lo[1] = lo1; x->hi[0] = hi0; x->hi[1] = hi1;
    x->asis[0] = as0; x->asis[1] = as1;
}

// ---------------------------------------------------------------------------
// Filter chain
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t count;
    amx_biquad c[AMX_MAX_BIQUADS];
    double z1[AMX_MAX_BIQUADS][2];
    double z2[AMX_MAX_BIQUADS][2];
    float gain;
    crossfeed_t xf;
} chain_t;

static void chain_flat(chain_t *c) {
    memset(c, 0, sizeof(*c));
    c->gain = 1.0f;
}

/// Runs `in` through the filters into `out` (pre-gain). In and out may alias.
static void chain_run(chain_t *c, const float *inL, const float *inR, float *outL, float *outR,
                      uint32_t n) {
    if (inL != outL) memcpy(outL, inL, n * sizeof(float));
    if (inR != outR) memcpy(outR, inR, n * sizeof(float));
    for (uint32_t s = 0; s < c->count; s++) {
        const double b0 = c->c[s].b0, b1 = c->c[s].b1, b2 = c->c[s].b2;
        const double a1 = c->c[s].a1, a2 = c->c[s].a2;
        float *bufs[2] = { outL, outR };
        for (int ch = 0; ch < 2; ch++) {
            double z1 = c->z1[s][ch], z2 = c->z2[s][ch];
            float *x = bufs[ch];
            for (uint32_t i = 0; i < n; i++) {
                const double in = x[i];
                const double y = b0 * in + z1;
                z1 = b1 * in - a1 * y + z2;
                z2 = b2 * in - a2 * y;
                x[i] = (float)y;
            }
            // Flush denormals / recover from any instability.
            if (!isfinite(z1) || !isfinite(z2)) { z1 = 0; z2 = 0; }
            if (fabs(z1) < 1e-30) z1 = 0;
            if (fabs(z2) < 1e-30) z2 = 0;
            c->z1[s][ch] = z1;
            c->z2[s][ch] = z2;
        }
    }
    crossfeed_run(&c->xf, outL, outR, n);
}

// ---------------------------------------------------------------------------
// Bass meter: 2nd-order Butterworth low-pass at 120 Hz on the EQ'd, pre-gain
// signal, per channel. Metering only (the audio is not touched); the distortion
// guard uses it to see when the bass alone would distort.

typedef struct {
    double b0, b1, b2, a1, a2;
    double z1[2], z2[2];
} bassmeter_t;

static void bassmeter_init(bassmeter_t *m, double sr) {
    memset(m, 0, sizeof(*m));
    const double w0 = 2.0 * M_PI * 120.0 / sr;
    const double c = cos(w0), alpha = sin(w0) / (2.0 * 0.7071067811865476);
    const double a0 = 1.0 + alpha;
    m->b0 = (1.0 - c) / 2.0 / a0;
    m->b1 = (1.0 - c) / a0;
    m->b2 = m->b0;
    m->a1 = -2.0 * c / a0;
    m->a2 = (1.0 - alpha) / a0;
}

/// Peak |lowpass(x)| over the block, max of both channels.
static float bassmeter_run(bassmeter_t *m, const float *l, const float *r, uint32_t n) {
    double pk = 0;
    const float *ch[2] = { l, r };
    for (int c = 0; c < 2; c++) {
        double z1 = m->z1[c], z2 = m->z2[c];
        for (uint32_t i = 0; i < n; i++) {
            const double x = ch[c][i];
            const double y = m->b0 * x + z1;
            z1 = m->b1 * x - m->a1 * y + z2;
            z2 = m->b2 * x - m->a2 * y;
            const double a = fabs(y);
            if (a > pk) pk = a;
        }
        // Flush tiny state so silence never runs into denormals.
        m->z1[c] = fabs(z1) < 1e-20 ? 0 : z1;
        m->z2[c] = fabs(z2) < 1e-20 ? 0 : z2;
    }
    return (float)pk;
}

// ---------------------------------------------------------------------------
// Engine
// ---------------------------------------------------------------------------

#define DIRTY 4

struct amx_engine {
    double inRate, outRate, nominalRatio;
    uint32_t maxFrames, maxIn;

    // parameter triple buffer
    amx_params slots[3];
    _Atomic int middle;
    int back;     // writer
    int front;    // reader

    chain_t a, b;  // active, incoming
    int fading;
    uint32_t fadePos, fadeLen;

    bassmeter_t bass;
    amx_resampler *rs;

    // source
    amx_pull_fn pull;
    amx_avail_fn avail;
    amx_discard_fn discard;
    void *ctx;

    // jitter buffer / drift
    int primed;
    double fillAvg;
    double ppm;
    uint32_t baseTarget, target, maxTarget;
    uint32_t renderTarget;  // floor from the render size; only grows
    uint32_t lastAvail;     // buffered input left after the previous block
    double excess;          // input that came in beyond the steady rate (leaky), frames
    double burstPeak;       // the largest recent `excess`, held and then decaying
    double burstHold;       // seconds left before `burstPeak` decays
    int ranDry;             // silent since running dry (not before the first start)
    double drySeconds;      // for how long

    // declick: fade in after (re)priming, ramp down from the last frame on running dry
    uint32_t rampLen, rampIn, tailLeft;
    float lastL, lastR;

    _Atomic int32_t muted;

    // scratch
    float *in;            // interleaved, maxIn * 2
    float *al, *ar, *bl, *br;

    // meters
    atomic_f32 mIn, mEq, mBass, mOut, mBufMs, mTargetMs, mPPM;
    atomic_f32 mGapMs;
    _Atomic uint32_t mUnderruns, mGaps;
    _Atomic int32_t mReceiving;
};

// How long a burst is remembered. Opening apps holds the link up for ~100 ms, minutes apart: a
// buffer that forgets in between runs dry at every one of them. What would make the buffer longer
// than MAX seconds is only kept for a moment, for the sake of video.
#define AMX_BURST_MARGIN    1.25
#define AMX_HOLD_SECONDS    600.0
#define AMX_HOLD_MAX_BUFFER 0.150
#define AMX_DECAY_SECONDS   20.0
#define AMX_GAP_SECONDS     2.0

amx_engine *amx_create(double inRate, double outRate, uint32_t maxFrames) {
    amx_engine *e = calloc(1, sizeof(*e));
    if (!e) return NULL;
    if (maxFrames < 4096) maxFrames = 4096;
    e->inRate = inRate;
    e->outRate = outRate;
    e->nominalRatio = inRate / outRate;
    e->maxFrames = maxFrames;
    e->maxIn = (uint32_t)ceil(maxFrames * e->nominalRatio * 1.01) + 2 * RS_TAPS + 16;

    chain_flat(&e->a);
    chain_flat(&e->b);
    for (int i = 0; i < 3; i++) {
        memset(&e->slots[i], 0, sizeof(amx_params));
        e->slots[i].gain = 1.0f;
    }
    e->front = 0;
    atomic_init(&e->middle, 1);
    e->back = 2;
    e->fadeLen = (uint32_t)lround(0.020 * outRate);
    bassmeter_init(&e->bass, outRate);

    e->rs = amx_resampler_create(inRate, outRate, e->maxIn);
    e->in = calloc((size_t)e->maxIn * 2, sizeof(float));
    e->al = calloc(maxFrames, sizeof(float));
    e->ar = calloc(maxFrames, sizeof(float));
    e->bl = calloc(maxFrames, sizeof(float));
    e->br = calloc(maxFrames, sizeof(float));
    if (!e->rs || !e->in || !e->al || !e->ar || !e->bl || !e->br) {
        amx_destroy(e);
        return NULL;
    }

    e->baseTarget = (uint32_t)lround(0.050 * inRate);  // 50 ms
    e->target = e->baseTarget;
    e->renderTarget = e->baseTarget;
    e->maxTarget = (uint32_t)lround(0.300 * inRate);   // 300 ms
    e->rampLen = (uint32_t)lround(0.005 * outRate);    // 5 ms
    if (e->rampLen < 1) e->rampLen = 1;
    return e;
}

void amx_destroy(amx_engine *e) {
    if (!e) return;
    amx_resampler_destroy(e->rs);
    free(e->in); free(e->al); free(e->ar); free(e->bl); free(e->br);
    free(e);
}

void amx_set_source(amx_engine *e, amx_pull_fn pull, amx_avail_fn avail,
                     amx_discard_fn discard, void *ctx) {
    e->pull = pull;
    e->avail = avail;
    e->discard = discard;
    e->ctx = ctx;
}

void amx_set_params(amx_engine *e, const amx_params *p) {
    amx_params *dst = &e->slots[e->back];
    *dst = *p;
    if (dst->count > AMX_MAX_BIQUADS) dst->count = AMX_MAX_BIQUADS;
    if (!(dst->gain >= 0.0f) || !isfinite(dst->gain)) dst->gain = 1.0f;
    e->back = atomic_exchange_explicit(&e->middle, e->back | DIRTY, memory_order_acq_rel) & 3;
}

void amx_set_muted(amx_engine *e, int32_t muted) {
    atomic_store_explicit(&e->muted, muted, memory_order_relaxed);
}

void amx_inherit_buffer(amx_engine *e, const amx_engine *from) {
    const double k = e->inRate / from->inRate;
    const uint32_t rt = (uint32_t)(from->renderTarget * k);
    if (rt > e->renderTarget) e->renderTarget = rt < e->maxTarget ? rt : e->maxTarget;
    e->burstPeak = from->burstPeak * k;
    e->burstHold = from->burstHold;
}


static void take_params(amx_engine *e) {
    if (!(atomic_load_explicit(&e->middle, memory_order_acquire) & DIRTY)) return;
    e->front = atomic_exchange_explicit(&e->middle, e->front, memory_order_acq_rel) & 3;
    const amx_params *p = &e->slots[e->front];

    chain_t *b = &e->b;
    const uint32_t keep = p->count < e->a.count ? p->count : e->a.count;
    b->count = p->count;
    memcpy(b->c, p->sections, p->count * sizeof(amx_biquad));
    // Start the incoming chain from the active chain's state: fewer transients.
    memcpy(b->z1, e->a.z1, keep * sizeof(b->z1[0]));
    memcpy(b->z2, e->a.z2, keep * sizeof(b->z2[0]));
    if (p->count > keep) {
        memset(b->z1[keep], 0, (p->count - keep) * sizeof(b->z1[0]));
        memset(b->z2[keep], 0, (p->count - keep) * sizeof(b->z2[0]));
    }
    b->gain = p->gain;
    crossfeed_setup(&b->xf, p->crossfeed, e->outRate, p->crossfeedHz, p->crossfeedDB);
    // Carry the running crossfeed on; one switched on fades in from silence.
    if (e->a.xf.on) {
        memcpy(b->xf.lo, e->a.xf.lo, sizeof(b->xf.lo));
        memcpy(b->xf.hi, e->a.xf.hi, sizeof(b->xf.hi));
        memcpy(b->xf.asis, e->a.xf.asis, sizeof(b->xf.asis));
    } else {
        crossfeed_reset(&b->xf);
    }
    e->fading = 1;
    e->fadePos = 0;
}

static void process_block(amx_engine *e, float *l, float *r, uint32_t n) {
    float inPk = 0;
    for (uint32_t i = 0; i < n; i++) inPk = f_max(inPk, f_max(fabsf(l[i]), fabsf(r[i])));

    if (!e->fading) take_params(e);

    chain_run(&e->a, l, r, e->al, e->ar, n);
    const float *ml = e->al, *mr = e->ar;  // chain whose pre-gain level we meter
    if (e->fading) {
        chain_run(&e->b, l, r, e->bl, e->br, n);
        ml = e->bl; mr = e->br;
    }
    float eqPk = 0;
    for (uint32_t i = 0; i < n; i++) eqPk = f_max(eqPk, f_max(fabsf(ml[i]), fabsf(mr[i])));
    const float bassPk = bassmeter_run(&e->bass, ml, mr, n);

    const float ga = e->a.gain;
    if (!e->fading) {
        for (uint32_t i = 0; i < n; i++) { l[i] = e->al[i] * ga; r[i] = e->ar[i] * ga; }
    } else {
        const float gb = e->b.gain;
        const float inv = 1.0f / (float)e->fadeLen;
        for (uint32_t i = 0; i < n; i++) {
            if (e->fadePos < e->fadeLen) {
                const float w = (float)e->fadePos * inv;
                l[i] = e->al[i] * ga * (1.0f - w) + e->bl[i] * gb * w;
                r[i] = e->ar[i] * ga * (1.0f - w) + e->br[i] * gb * w;
                e->fadePos++;
            } else {
                l[i] = e->bl[i] * gb;
                r[i] = e->br[i] * gb;
            }
        }
        if (e->fadePos >= e->fadeLen) {
            e->a = e->b;   // incoming chain (and its state) becomes active
            e->fading = 0;
        }
    }

    float outPk = 0;
    for (uint32_t i = 0; i < n; i++) outPk = f_max(outPk, f_max(fabsf(l[i]), fabsf(r[i])));

    if (atomic_load_explicit(&e->muted, memory_order_relaxed)) {
        memset(l, 0, n * sizeof(float));
        memset(r, 0, n * sizeof(float));
    }

    af_max(&e->mIn, inPk);
    af_max(&e->mEq, eqPk);
    af_max(&e->mBass, bassPk);
    af_max(&e->mOut, outPk);
}

void amx_process(amx_engine *e, float *l, float *r, uint32_t frames) {
    while (frames > 0) {
        const uint32_t n = frames > e->maxFrames ? e->maxFrames : frames;
        process_block(e, l, r, n);
        l += n; r += n; frames -= n;
    }
}

/// Silence, except just after the sound stopped: then a short ramp from the last frame down to
/// zero, so running dry doesn't click.
static void silence_block(amx_engine *e, float *l, float *r, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        if (e->tailLeft > 0) {
            e->tailLeft--;
            const float g = (float)e->tailLeft / (float)e->rampLen;
            l[i] = e->lastL * g;
            r[i] = e->lastR * g;
        } else {
            l[i] = 0;
            r[i] = 0;
        }
    }
    atomic_store_explicit(&e->mReceiving, 0, memory_order_relaxed);
}

/// Pulls `n` output frames worth of audio from the link into l/r (or silence).
///
/// The link can deliver in bursts: the system's IO cycle on the extension's side may hand over
/// 4096 frames (85 ms) or more at once, especially right after Audiomaxxer is chosen, and a busy
/// moment (another app opening) can hold the link up and then let it all through. A buffer smaller
/// than a burst runs dry before the next one arrives, every time (a crunchy, choppy sound). So the
/// target follows the largest recent burst, measured as input arriving beyond the steady rate, and
/// keeps to it for a while (AMX_HOLD_SECONDS).
static void source_block(amx_engine *e, float *l, float *r, uint32_t n) {
    if (!e->pull || !e->avail) {
        silence_block(e, l, r, n);
        return;
    }

    // Keep at least two renders' worth of input buffered: iOS may switch to large IO
    // buffers (e.g. 4096 frames) when the screen locks.
    const uint32_t renderIn = (uint32_t)ceil(n * e->nominalRatio);
    uint32_t t = 2 * renderIn + 1024;
    if (t > e->renderTarget) e->renderTarget = t;

    uint32_t avail = e->avail(e->ctx);

    // Burst size: what arrived since the last block, less a steady block's worth (counted whether
    // or not we play, so waiting to prime doesn't look like a burst). Leaks over ~2 s so jitter
    // doesn't add up; the peak is held, and decays over ~20 s once the bursts stop.
    const double blockSeconds = (double)n / e->outRate;
    const double arrived = avail > e->lastAvail ? (double)(avail - e->lastAvail) : 0.0;
    e->excess = e->excess * exp(-(double)n / (e->outRate * 2.0)) + arrived - (double)n * e->nominalRatio;
    if (e->excess < 0) e->excess = 0;
    const double heldPeak = AMX_HOLD_MAX_BUFFER * e->inRate / AMX_BURST_MARGIN;
    if (e->burstHold > 0) e->burstHold -= blockSeconds;
    if (e->burstHold <= 0 || e->burstPeak > heldPeak) {
        double p = e->burstPeak * exp(-blockSeconds / AMX_DECAY_SECONDS);
        if (e->burstHold > 0 && p < heldPeak) p = heldPeak;
        e->burstPeak = p;
    }
    // A burst nearly as large counts too: they still come.
    if (e->excess > 0.8 * (e->burstPeak < heldPeak ? e->burstPeak : heldPeak)
        && AMX_BURST_MARGIN * e->excess > (double)e->baseTarget) e->burstHold = AMX_HOLD_SECONDS;
    if (e->excess > e->burstPeak) e->burstPeak = e->excess;
    uint32_t target = e->renderTarget;
    const double bt = AMX_BURST_MARGIN * e->burstPeak;
    if (bt > (double)target) target = (uint32_t)bt;
    if (target > e->maxTarget) target = e->maxTarget;
    e->target = target;

    const double ratio = e->nominalRatio * (1.0 + e->ppm * 1e-6);
    const uint32_t need = amx_resampler_needed(e->rs, n, ratio);

    if (!e->primed) {
        if (avail >= e->target + need) {
            if (e->ranDry && e->drySeconds < AMX_GAP_SECONDS) {
                af_store(&e->mGapMs, (float)(e->drySeconds * 1000.0));
                atomic_fetch_add_explicit(&e->mGaps, 1, memory_order_relaxed);
            }
            e->ranDry = 0;
            e->primed = 1;
            e->fillAvg = avail;
            e->ppm = 0;
            e->rampIn = e->rampLen;
            e->tailLeft = 0;
            // Start at the target, not with whatever piled up while we waited.
            if (e->discard && avail > e->target + need) {
                e->discard(e->ctx, avail - e->target - need);
                avail = e->target + need;
            }
        } else {
            silence_block(e, l, r, n);
            e->drySeconds += blockSeconds;
            e->lastAvail = avail;
            af_store(&e->mBufMs, (float)(avail * 1000.0 / e->inRate));
            return;
        }
    }

    if (avail < need) {
        // Ran dry (source paused, or the link stalled): ramp down, silence and re-prime.
        e->primed = 0;
        e->ranDry = 1;
        e->drySeconds = blockSeconds;
        atomic_fetch_add_explicit(&e->mUnderruns, 1, memory_order_relaxed);
        amx_resampler_reset(e->rs);
        e->tailLeft = e->rampLen;
        silence_block(e, l, r, n);
        e->lastAvail = avail;
        return;
    }

    if (e->discard && avail > 4 * e->target + need) {
        // A big backlog (e.g. after the app was briefly descheduled): trim latency.
        e->discard(e->ctx, avail - e->target - need);
        avail = e->target + need;
        e->fillAvg = avail;
    }
    e->lastAvail = avail - need;

    uint32_t got = 0;
    while (got < need) {
        uint32_t chunk = need - got;
        if (chunk > e->maxIn) chunk = e->maxIn;
        e->pull(e->ctx, e->in, chunk);
        amx_resampler_push(e->rs, e->in, chunk);
        got += chunk;
    }
    amx_resampler_pull(e->rs, l, r, n, ratio);

    for (uint32_t i = 0; i < n && e->rampIn > 0; i++, e->rampIn--) {
        const float g = 1.0f - (float)e->rampIn / (float)e->rampLen;
        l[i] *= g;
        r[i] *= g;
    }
    e->lastL = l[n - 1];
    e->lastR = r[n - 1];

    // Drift control: steer the smoothed fill to the target by nudging the ratio.
    const double alpha = 1.0 - exp(-(double)n / (e->outRate * 1.0));
    e->fillAvg += ((double)avail - e->fillAvg) * alpha;
    double ppm = 1.5 * (e->fillAvg - (double)(e->target + need));
    if (ppm > 1500) ppm = 1500;
    if (ppm < -1500) ppm = -1500;
    e->ppm = ppm;

    atomic_store_explicit(&e->mReceiving, 1, memory_order_relaxed);
    af_store(&e->mBufMs, (float)(e->fillAvg * 1000.0 / e->inRate));
    af_store(&e->mPPM, (float)ppm);
}

void amx_render(amx_engine *e, float *outL, float *outR, uint32_t frames) {
    while (frames > 0) {
        const uint32_t n = frames > e->maxFrames ? e->maxFrames : frames;
        source_block(e, outL, outR, n);
        process_block(e, outL, outR, n);
        outL += n; outR += n; frames -= n;
    }
    af_store(&e->mTargetMs, (float)(e->target * 1000.0 / e->inRate));
}

void amx_read_meters(amx_engine *e, amx_meters *out, int32_t reset) {
    if (reset) {
        out->inPeak = af_exchange(&e->mIn, 0);
        out->eqPeak = af_exchange(&e->mEq, 0);
        out->eqBassPeak = af_exchange(&e->mBass, 0);
        out->outPeak = af_exchange(&e->mOut, 0);
    } else {
        out->inPeak = af_load(&e->mIn);
        out->eqPeak = af_load(&e->mEq);
        out->eqBassPeak = af_load(&e->mBass);
        out->outPeak = af_load(&e->mOut);
    }
    out->underruns = atomic_load_explicit(&e->mUnderruns, memory_order_relaxed);
    out->bufferedMs = af_load(&e->mBufMs);
    out->targetMs = af_load(&e->mTargetMs);
    out->driftPPM = af_load(&e->mPPM);
    out->receiving = atomic_load_explicit(&e->mReceiving, memory_order_relaxed);
    out->gaps = atomic_load_explicit(&e->mGaps, memory_order_relaxed);
    out->gapMs = af_load(&e->mGapMs);
}
