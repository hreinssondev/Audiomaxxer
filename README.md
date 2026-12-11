# Audiomaxxer

A system-wide equalizer for iPhone and iPad, using the **Media Device Extension**
API in iOS 27.

Audiomaxxer shows up as an audio output in Control Center. Choose it, and the audio
from any app (Apple Music, Spotify, Tidal, podcasts…) runs through Audiomaxxer's EQ
and then plays on your speaker, AirPods or USB DAC.

## Features

- **Parametric EQ up front**: the main screen is a large frequency-response graph with
  five numbered bands. Drag a point to move its band (left/right sets the frequency,
  up/down sets the gain) and pinch to change its Q. Each band can be a peak, low or high
  shelf, or low or high pass filter. Below the graph: the filter type, a Q slider and each band's on/off switch. Up to 16 bands.
- **Three EQs that add up**: the parametric EQ, a graphic EQ (**10 bands**, one octave
  apart, or **32 bands**, a third of an octave from 20 Hz to 20 kHz; switching carries the
  curve over; the 10 | 32 switch is in its panel) and AutoEq. A dropdown chooses which one the graph shows and edits, and has
  an on/off switch for each. The graph shows the selected EQ and, dashed, all of them
  together. A global power button turns everything off for A/B comparison.
- **Save | Load** beside the EQ dropdown: name and keep the selected EQ as it is, then
  switch between saved ones (kept per EQ type, shared by all groups; long-press to rename
  or delete).
- **Gain** under the EQ dropdown: a slider for manual pre-gain (it shows what auto is applying
  until you move it), and a button for the full pre-gain setup.
- **Graphic EQs**: set the bands with the faders (the graph only shows the curve). ±12 dB in
  0.5 dB steps.
- **AutoEq**: search more than 8,000 headphone corrections from
  [AutoEq](https://github.com/jaakkopasanen/AutoEq) (oratory1990, crinacle, Rtings…).
  The catalogue is downloaded on first use and cached. One headphone per group.
- **Crossfeed** (last in the EQ dropdown, off by default): BS2B crossfeed for headphones,
  with the Luxsin X8's three types: BS2B default (700 Hz, 4.5 dB), popular (700 Hz, 6 dB)
  and relax (650 Hz, 9.5 dB). Each ear also gets the other channel's bass, that many dB
  lower and rolled off above the cut-off, so the stereo image sits more in front of you.
  It runs after the EQs, before the pre-gain; mono bass keeps its level.
- **Import** (in the ⋯ menu) Equalizer APO / `ParametricEQ.txt` text into the parametric EQ.
- **Pre-made 1** (in the ⋯ menu): a built-in setup (EQs, gain and crossfeed) that replaces the
  active group's, after a confirmation.
- **Preamp**: set it by hand (−24 to +24 dB), or leave it on Auto (see below). A
  lookahead limiter (−0.3 dBFS) is the safety net.
- **Groups per output**: in ⋯ → Groups, pin a group to your AirPods or DAC, and
  Audiomaxxer switches to it when that output connects.

## Automatic preamp

- **Safe** reserves the full boost of the EQ curve. A +8 dB bass shelf costs 8 dB of
  level on everything. Nothing can clip.
- **Adaptive** measures what your music actually does through this EQ.
  Real music is rarely at full scale exactly where the curve peaks, so it usually
  needs far less headroom than Safe reserves.
  - It starts at the Safe value and remembers the highest level the EQ'd signal has
    reached.
  - It gets louder again only while loud material (input peaks above −6 dBFS) plays
    without hitting that level, and only after a 60-second hold. Then it relaxes by
    1 dB per minute. Quiet tracks never wear the headroom down.
  - When more headroom is needed, it lowers the level immediately; the lookahead
    limiter catches the peaks just before that. It raises the level only at 0.1 dB/s,
    or in a gap between tracks, so you don't hear it pump.
  - When you change the EQ, the learned level shifts by the change in the curve's
    peak. What it learned is kept per group.
- **Loud** (the default) learns the same way with riskier settings: it pushes the
  loudest peaks about 3 dB into the limiter, raises quiet music by up to +12 dB,
  relaxes after a 10-second hold at 6 dB per minute, and rises at 0.3 dB/s. Louder,
  but the limiter can be heard on dense music, and there is some pumping between
  quiet and loud sections. The limiter is always on with Loud.

The limiter works in manual mode too (Limiter switch in the gain setup).

## Bass limiter

On by default, in manual and auto mode, with or without the limiter. It splits
the music at 120 Hz (Linkwitz-Riley crossover, so the two halves add back up flat) and
keeps the bass half under −2 dBFS on its own, before the main limiter. It looks 10 ms
ahead (a whole bass wave) and lets go over 300 ms, so a loud bass note is turned down
smoothly for as long as it lasts, without the fuzz the fast limiter makes on bass. The
vocals, drums and everything above 120 Hz keep their level. It adds 10 ms of latency.

## Distortion guard

On by default, in manual and auto mode. It looks for big distortion, mainly bass, and
ignores small and short overs. Every 0.1 s it checks how far the gain pushes the EQ'd
music past full scale, for the bass alone (below ~120 Hz, metered separately) and for
everything together:

- Bass driving the limiter is what you hear (it turns fuzzy), so the bass may go 6 dB
  into the limiter, or 15 dB with the bass limiter (which turns it down cleanly).
  Short treble and drum peaks may go 12 dB in.
- Without the limiter it clips instead, so only 0.5 dB (bass) and 2 dB (all) are allowed.
- A single 0.1 s spike is ignored: it acts only when two windows within half a second need it.

Then it lowers the gain at once by what is needed (a shield shows on the Gain row), and
after 3 seconds without needing more it gives the gain back at 0.5 dB/s. It only catches
distortion the gain causes, not distortion in the recording or in the headphones.

**Guard vs. limiter.** The limiter is the last step and works on every single peak: it
looks 1.5 ms ahead and turns just that peak down for a few milliseconds, so nothing ever
goes over −0.3 dBFS while the rest of the music stays loud. The harder it has to work
(lots of gain, lots of bass), the more those fast gain changes are heard as fuzz. The
guard is a slow hand on the gain before it: it watches how hard the limiter is working
and, when that is too much, turns the whole gain down for a few seconds. The limiter
stops clipping; the guard stops the limiter from being overworked.

## How it works

```
any app ──► "Audiomaxxer" output (Media Device Extension)
               │  AudioServerPlugIn: system mix at 48 kHz, float32 stereo
               ▼
            TCP 127.0.0.1:47231 (the extension may connect out, but may not listen)
               ▼
Audiomaxxer app ── jitter buffer + drift-correcting windowed-sinc resampler
               ── biquad cascade (all EQ layers, up to 256 sections, crossfaded on change)
               ── preamp ── bass limiter ── lookahead limiter ──► AVAudioEngine ──► speaker / AirPods / DAC
```

- The extension can't play audio itself, so the app does it. The app runs in the
  background with the `audio` background mode and plays silence while idle, so its
  listener is always reachable.
- The virtual device and the real output run on different clocks. The resampler
  follows the buffer level, a few ppm at a time, so there are no periodic dropouts.
  It also converts 48 kHz to the output's rate (44.1, 96 kHz…).
- The realtime path (`Packages/DSPKit/Sources/DSPCore`) is plain C: no allocation, no
  locks. Parameters reach it through a lock-free triple buffer.

## Limitations

- Requires iOS 27 and a real device; the simulator has no media device extensions.
- Audio is resampled to 48 kHz, so playback is not bit-perfect.
- After a reboot, choose Audiomaxxer in the output picker again.
- Apps that show video (YouTube, Spotify Canvas) may refuse the output or drop it.
  Turn Canvas off in Spotify.
- If the app isn't running, iOS returns to the previous output after a few seconds.
- The volume buttons work as usual; they set your headphones' or speaker's volume.

## Building

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
bash Scripts/build.sh          # xcodegen + build + install on the connected iPhone
cd Packages/DSPKit && swift test   # DSP unit tests (run on the Mac)
```

To build under your own team, change `DEVELOPMENT_TEAM` and the bundle IDs in
`project.yml`. Change the protocol identifier `media-device-protocol.com.hreinsson.soundmaxxer`
in three places together: `Sources/Extension/Extension.entitlements`, the
`UTExportedTypeDeclarations` in `Sources/Extension/Info.plist`, and `kProtocolID` in
`AudiomaxxerExtension.swift`. Choose the `UTTypeDescription` once and don't change it:
iOS caches it, and a changed value stops working until the device reboots.

The bundle IDs, the protocol identifier and its `UTTypeDescription` still say SoundMaXXer,
the app's earlier name: the App Store Connect record is tied to the bundle ID, which can't change.

## Credits

- Extension, AudioServerPlugIn driver and local link are adapted from
  [ios27-media-device-passthrough](https://github.com/satomasahiro2005/ios27-media-device-passthrough)
  by satomasahiro2005 (MIT-0). Its device-verified notes (in Japanese) are kept in
  the source.
- Inspired by [EffectDeck](https://github.com/satomasahiro2005/effectdeck).
- Headphone data: [AutoEq](https://github.com/jaakkopasanen/AutoEq) by Jaakko Pasanen
  (MIT), fetched at runtime.
- Crossfeed: the BS2B filters of [libbs2b](https://bs2b.sourceforge.net) by Boris Mikhaylov
  (MIT), rewritten in C for the engine.

## License

MIT
