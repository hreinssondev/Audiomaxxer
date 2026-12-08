//  dsp_core.h — MobileDSP realtime engine (C, no allocation or locks on the render path).
//
//  Render path, all at the output device's sample rate:
//
//    link (48 kHz, interleaved) ─► jitter buffer + drift-correcting sinc resampler
//      ─► biquad cascade (crossfaded on every change) ─► preamp gain ─► lookahead limiter
//
//  Parameters are handed from one writer thread (the UI) to the render thread through a
//  lock-free triple buffer. Meters go the other way through atomics.

#ifndef MDSP_DSP_CORE_H
#define MDSP_DSP_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MDSP_MAX_BIQUADS 256  // 8 layers × 32 bands

/// Normalised biquad (a0 == 1), transposed direct form II, double precision.
typedef struct {
    double b0, b1, b2, a1, a2;
} mdsp_biquad;

typedef struct {
    uint32_t count;                          ///< sections in use; 0 = flat
    mdsp_biquad sections[MDSP_MAX_BIQUADS];
    float gain;                              ///< linear preamp, applied after the filters
    int32_t limiter;                         ///< 1 = lookahead limiter on
    float ceiling;                           ///< limiter ceiling, linear
} mdsp_params;

typedef struct {
    float inPeak;        ///< max |x| entering the EQ since the last reset
    float eqPeak;        ///< max |y| after the filters, before the preamp
    float outPeak;       ///< max |y| leaving the engine
    float minGain;       ///< lowest limiter gain (1 = no reduction)
    uint32_t underruns;  ///< times the jitter buffer ran dry (total)
    float bufferedMs;    ///< smoothed jitter-buffer fill
    float targetMs;      ///< current jitter-buffer target
    float driftPPM;      ///< current resampling correction
    int32_t receiving;   ///< 1 while audio is flowing from the link
} mdsp_meters;

/// Source callbacks (called on the render thread). Frames are stereo interleaved.
typedef uint32_t (*mdsp_pull_fn)(void *ctx, float *interleaved, uint32_t frames);
typedef uint32_t (*mdsp_avail_fn)(void *ctx);
typedef void (*mdsp_discard_fn)(void *ctx, uint32_t frames);

typedef struct mdsp_engine mdsp_engine;

/// `inRate` is the link rate (48000), `outRate` the device rate. `maxFrames` is a hint;
/// longer renders are split internally.
mdsp_engine *mdsp_create(double inRate, double outRate, uint32_t maxFrames);
void mdsp_destroy(mdsp_engine *e);

/// Call before rendering starts.
void mdsp_set_source(mdsp_engine *e, mdsp_pull_fn pull, mdsp_avail_fn avail,
                     mdsp_discard_fn discard, void *ctx);

/// Single writer, any thread. The newest set wins; the render thread crossfades to it.
void mdsp_set_params(mdsp_engine *e, const mdsp_params *p);

/// 1 = output silence (used when the app's own output loops back into the virtual device).
void mdsp_set_muted(mdsp_engine *e, int32_t muted);

/// Render thread: pull from the source, resample, process, write planar L/R.
void mdsp_render(mdsp_engine *e, float *outL, float *outR, uint32_t frames);

/// Render thread or tests: process already-resampled planar audio in place.
void mdsp_process(mdsp_engine *e, float *l, float *r, uint32_t frames);

/// Any thread. `reset` = 1 clears the peak maxima after reading them.
void mdsp_read_meters(mdsp_engine *e, mdsp_meters *out, int32_t reset);

/// Lookahead of the limiter in output frames (reported latency).
uint32_t mdsp_limiter_latency(const mdsp_engine *e);

// ---- Resampler (exposed for tests) ----

typedef struct mdsp_resampler mdsp_resampler;
mdsp_resampler *mdsp_resampler_create(double inRate, double outRate, uint32_t maxIn);
void mdsp_resampler_destroy(mdsp_resampler *rs);
void mdsp_resampler_reset(mdsp_resampler *rs);
/// Input frames that must be pushed before producing `outFrames` at `ratio`
/// (input frames per output frame).
uint32_t mdsp_resampler_needed(const mdsp_resampler *rs, uint32_t outFrames, double ratio);
/// Push interleaved stereo input.
void mdsp_resampler_push(mdsp_resampler *rs, const float *interleaved, uint32_t frames);
/// Produce `outFrames` planar frames. Requires mdsp_resampler_needed() frames pushed first.
void mdsp_resampler_pull(mdsp_resampler *rs, float *l, float *r, uint32_t outFrames, double ratio);
/// Group delay in input frames.
uint32_t mdsp_resampler_latency(const mdsp_resampler *rs);

#ifdef __cplusplus
}
#endif

#endif
