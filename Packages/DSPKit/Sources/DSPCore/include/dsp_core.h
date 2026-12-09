//  dsp_core.h — Audiomaxxer realtime engine (C, no allocation or locks on the render path).
//
//  Render path, all at the output device's sample rate:
//
//    link (48 kHz, interleaved) ─► jitter buffer + drift-correcting sinc resampler
//      ─► biquad cascade + BS2B crossfeed (crossfaded on every change) ─► preamp gain
//      ─► bass limiter (120 Hz crossover; the bass band limited slowly on its own)
//      ─► lookahead limiter
//
//  Parameters are handed from one writer thread (the UI) to the render thread through a
//  lock-free triple buffer. Meters go the other way through atomics.

#ifndef AMX_DSP_CORE_H
#define AMX_DSP_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define AMX_MAX_BIQUADS 256  // 8 layers × 32 bands

/// Normalised biquad (a0 == 1), transposed direct form II, double precision.
typedef struct {
    double b0, b1, b2, a1, a2;
} amx_biquad;

typedef struct {
    uint32_t count;                          ///< sections in use; 0 = flat
    amx_biquad sections[AMX_MAX_BIQUADS];
    float gain;                              ///< linear preamp, applied after the filters
    int32_t limiter;                         ///< 1 = lookahead limiter on
    float ceiling;                           ///< limiter ceiling, linear
    int32_t bassLimiter;                     ///< 1 = bass limiter on (independent of `limiter`)
    float bassCeiling;                       ///< bass band ceiling, linear
    int32_t crossfeed;                       ///< 1 = BS2B crossfeed on, after the filters
    float crossfeedHz;                       ///< crossfeed lowpass cut-off, Hz (300–2000)
    float crossfeedDB;                       ///< crossfeed level, dB (1–15)
} amx_params;

typedef struct {
    float inPeak;        ///< max |x| entering the EQ since the last reset
    float eqPeak;        ///< max |y| after the filters, before the preamp
    float eqBassPeak;    ///< the same for the bass alone (low-passed at 120 Hz, metering only)
    float outPeak;       ///< max |y| leaving the engine
    float minGain;       ///< lowest limiter gain (1 = no reduction)
    float bassMinGain;   ///< lowest bass limiter gain (1 = no reduction)
    uint32_t underruns;  ///< times the jitter buffer ran dry (total)
    float bufferedMs;    ///< smoothed jitter-buffer fill
    float targetMs;      ///< current jitter-buffer target
    float driftPPM;      ///< current resampling correction
    int32_t receiving;   ///< 1 while audio is flowing from the link
} amx_meters;

/// Source callbacks (called on the render thread). Frames are stereo interleaved.
typedef uint32_t (*amx_pull_fn)(void *ctx, float *interleaved, uint32_t frames);
typedef uint32_t (*amx_avail_fn)(void *ctx);
typedef void (*amx_discard_fn)(void *ctx, uint32_t frames);

typedef struct amx_engine amx_engine;

/// `inRate` is the link rate (48000), `outRate` the device rate. `maxFrames` is a hint;
/// longer renders are split internally.
amx_engine *amx_create(double inRate, double outRate, uint32_t maxFrames);
void amx_destroy(amx_engine *e);

/// Call before rendering starts.
void amx_set_source(amx_engine *e, amx_pull_fn pull, amx_avail_fn avail,
                     amx_discard_fn discard, void *ctx);

/// Single writer, any thread. The newest set wins; the render thread crossfades to it.
void amx_set_params(amx_engine *e, const amx_params *p);

/// 1 = output silence (used when the app's own output loops back into the virtual device).
void amx_set_muted(amx_engine *e, int32_t muted);

/// Render thread: pull from the source, resample, process, write planar L/R.
void amx_render(amx_engine *e, float *outL, float *outR, uint32_t frames);

/// Render thread or tests: process already-resampled planar audio in place.
void amx_process(amx_engine *e, float *l, float *r, uint32_t frames);

/// Any thread. `reset` = 1 clears the peak maxima after reading them.
void amx_read_meters(amx_engine *e, amx_meters *out, int32_t reset);

/// Lookahead of both limiters (bass and full band) in output frames (reported latency).
uint32_t amx_limiter_latency(const amx_engine *e);

// ---- Resampler (exposed for tests) ----

typedef struct amx_resampler amx_resampler;
amx_resampler *amx_resampler_create(double inRate, double outRate, uint32_t maxIn);
void amx_resampler_destroy(amx_resampler *rs);
void amx_resampler_reset(amx_resampler *rs);
/// Input frames that must be pushed before producing `outFrames` at `ratio`
/// (input frames per output frame).
uint32_t amx_resampler_needed(const amx_resampler *rs, uint32_t outFrames, double ratio);
/// Push interleaved stereo input.
void amx_resampler_push(amx_resampler *rs, const float *interleaved, uint32_t frames);
/// Produce `outFrames` planar frames. Requires amx_resampler_needed() frames pushed first.
void amx_resampler_pull(amx_resampler *rs, float *l, float *r, uint32_t outFrames, double ratio);
/// Group delay in input frames.
uint32_t amx_resampler_latency(const amx_resampler *rs);

#ifdef __cplusplus
}
#endif

#endif
