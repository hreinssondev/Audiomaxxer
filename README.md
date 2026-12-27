# Audiomaxxer

A system-wide equalizer for iPhone, using the **Media Device Extension**
API in iOS 27.

**[Download on the App Store](https://apps.apple.com/app/id6844774503)** · one-time purchase · [privacy policy](PRIVACY.md) (no data collected)

Audiomaxxer shows up as an audio output in Control Center. Choose it (there, or by tapping
the status line in the app), and the audio from any app (Apple Music, Spotify, Tidal,
podcasts…) runs through Audiomaxxer's EQ and then plays on your speaker, AirPods, USB DAC
or an **AirPlay receiver**.

## Features

- **Parametric EQ up front**: the main screen is a large frequency-response graph with
  five numbered bands. Drag a point to move its band (left/right sets the frequency,
  up/down sets the gain) and pinch to change its Q. Each band can be a peak, low or high
  shelf, or low or high pass filter. Below the graph: the filter type, a Q slider and each band's
  on/off switch. Tapping the arrow beside Q opens frequency and gain sliders too. Up to 16 bands.
- **On its side**: turn the iPhone and the graph takes the whole width, with the gain and the EQ
  dropdown above it and the selected band's Q, frequency and gain sliders below.
- **Three EQs that add up**: the parametric EQ, a graphic EQ (**10 bands**, one octave
  apart, or **32 bands**, a third of an octave from 20 Hz to 20 kHz; switching carries the
  curve over; the 10 | 32 switch is in its panel) and AutoEq. A dropdown chooses which one the graph shows and edits, and has
  an on/off switch for each. The graph shows the selected EQ and, dashed, all of them
  together. A global power button turns everything off for A/B comparison.
- **Gain** above the graph: one gain for all EQs together, −12 to +12 dB in 0.1 dB
  steps, set by hand. Nothing limits it: past full scale the music clips. The shield
  button beside it switches the distortion guard (see below).
- **Graphic EQs**: set the bands with the faders (the graph only shows the curve). ±12 dB in
  0.5 dB steps.
- **AutoEq**: search more than 8,000 headphone corrections from
  [AutoEq](https://github.com/jaakkopasanen/AutoEq) (oratory1990, crinacle, Rtings…).
  The catalogue is downloaded on first use and cached. One headphone per config.
- **Crossfeed** (last in the EQ dropdown, off by default): BS2B crossfeed for headphones,
  with the Luxsin X8's three types: BS2B default (700 Hz, 4.5 dB), popular (700 Hz, 6 dB)
  and relax (650 Hz, 9.5 dB). Each ear also gets the other channel's bass, that many dB
  lower and rolled off above the cut-off, so the stereo image sits more in front of you.
  It runs after the EQs, before the gain; mono bass keeps its level.
- **Import** (in the ⋯ menu) Equalizer APO / `ParametricEQ.txt` text into the parametric EQ.
- **How to use** (in the ⋯ menu): choose Audiomaxxer once, every output keeps its own setup, and
  lower the gain to avoid clipping (with a clipped vs. clean wave sketch).
- **Configs per output**: the first time you choose an output (AirPods, a DAC, an AirPlay
  receiver…), Audiomaxxer gives it a flat setup **1** (only the parametric EQ on), without
  asking.
  From then on it
  switches to that output's config whenever the output is chosen. Changes aren't saved until
  you save them. Setups are the only way to save. At the top, **Save setup for <output>** keeps
  the settings in use as a new setup for the output (named in a popover, a number by default)
  and **Setups** lists the output's setups (tap to load one as saved, long-press to make it the
  **Auto-load** one, rename or delete). Each output loads its Auto-load setup whenever it is
  chosen or Audiomaxxer starts processing it: the last one picked, unless another was set.
  While Audiomaxxer isn't the output both buttons have no outline and can't be tapped. The save
  button (left of the power button) overwrites the checked setup or saves the settings as a new
  one. It opens the same page as ⋯ → Setups, which lists every output with saved setups: keep several per output and
  pick which one each output uses (tap the checked one to go back to its saved version; swipe to
  rename, duplicate or delete).
- **Start Audiomaxxer** button for Control Center, the Lock Screen, the Action button and
  Shortcuts: gets the app and its audio running again without opening the app. (If iOS has gone
  back to the speaker, choose Audiomaxxer in the output list afterwards: apps can't do that.)
- **AirPlay**: tap the status line → AirPlay and pick a receiver (an AV receiver, AirPlay
  speaker…). Audiomaxxer streams the EQ'd sound to it itself, because iOS's own AirPlay would
  bypass the EQ. On Denon and Marantz receivers the iPhone's volume buttons set the
  receiver's volume (1 dB a press, from the receiver's actual level). See the limitations.

## Distortion guard

On by default; the shield button on the Gain row switches it (teal: on, orange: turning
the bass down now, slashed: off). It keeps the gain as set and instead turns the bass down
a little when a bass-heavy passage would distort badly. Every 0.1 s it checks how far the
gain pushes the EQ'd bass (below ~120 Hz, metered separately) past full scale:

- Some clipping is allowed: the bass may go 5 dB over full scale.
- A single 0.1 s spike is ignored: it acts only when two windows within half a second need it.

What goes beyond is taken off with a low shelf at 120 Hz after the EQ, at once, by at most
4 dB (past that it is allowed to distort). After 3 seconds without needing more it gives
the bass back at 0.5 dB/s. Mid and treble peaks are left alone. It only catches distortion
the gain causes, not distortion in the recording or in the headphones.

## How it works

```
any app ──► "Audiomaxxer" output (Media Device Extension)
               │  AudioServerPlugIn: system mix at 48 kHz, float32 stereo
               ▼
            TCP 127.0.0.1:47231 (the extension may connect out, but may not listen)
               ▼
Audiomaxxer app ── jitter buffer + drift-correcting windowed-sinc resampler
               ── biquad cascade (all EQ layers, up to 256 sections, crossfaded on change)
               ── BS2B crossfeed ── gain ──► AVAudioEngine ──► speaker / AirPods / DAC
                                          └──► AirPlay 1 sender (44.1 kHz) ──► receiver
```

- The extension can't play audio itself, so the app does it. The app runs in the
  background with the `audio` background mode and plays silence while idle, so its
  listener is always reachable. If the audio is interrupted (a call, Siri…) it is retried
  until it runs again, and a listening socket that iOS broke is opened again.
- `Library/Caches/connection.log` in the app's container notes when the audio stopped and
  came back and how the last run ended (`Sources/App/ConnectionLog.swift` says how to read it).
- The virtual device and the real output run on different clocks. The resampler
  follows the buffer level, a few ppm at a time, so there are no periodic dropouts.
  It also converts 48 kHz to the output's rate (44.1, 96 kHz…).
- The realtime path (`Packages/DSPKit/Sources/DSPCore`) is plain C: no allocation, no
  locks. Parameters reach it through a lock-free triple buffer.
- AirPlay (`Sources/App/AirPlay`): a second engine at 44.1 kHz feeds an AirPlay 1 (RAOP)
  sender, RTSP plus RTP over UDP with uncompressed Apple Lossless, paced by the iPhone's
  clock, while the local output plays silence. iOS's own AirPlay can't be used: Audiomaxxer
  holds the system's one output, and picking a receiver there moves the music straight to it.

## Limitations

- Requires iOS 27 and a real device; the simulator has no media device extensions.
- CarPlay isn't supported: iOS sends Audiomaxxer no sound while its own output is CarPlay, so the
  music goes silent (tested with Apple's CarPlay Simulator on iOS 27.2.1). The app says so. Choose
  Play without Audiomaxxer to hear music in the car.
- While it runs, the app still has to stay off the car's phone-call channel (mono, narrowband),
  which a session that can record would switch to. On CarPlay it therefore uses the video recording
  mode, or another setup if that doesn't work.
- Audio is resampled to 48 kHz, so playback is not bit-perfect.
- After a reboot, choose Audiomaxxer in the output picker again.
- Apps that show video (YouTube, Spotify Canvas) may refuse the output or drop it.
  Turn Canvas off in Spotify.
- If the app isn't running, iOS returns to the previous output after a few seconds. If you
  force quit it (or it crashes) while Audiomaxxer is the output, the output goes back to the
  previous one (speaker, headphones…) after about a second.
- The volume buttons work as usual; they set your headphones' or speaker's volume. While
  AirPlaying to a Denon or Marantz receiver they set the receiver's volume instead (up to
  −10 dB on its relative scale); other receivers keep their own volume.
- AirPlay: only receivers that take the original AirPlay unencrypted and without a password
  (most AV receivers and older AirPlay speakers; tested with a Denon AVR-2113). Apple TV and
  HomePod need pairing and are not supported yet. The sound is about 2 seconds behind, so it
  suits music, not video. iOS asks for Local Network access the first time.

## Building

Needs Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
bash Scripts/build.sh          # xcodegen + build + install on the connected iPhone
cd Packages/DSPKit && swift test   # DSP unit tests (run on the Mac)
bash Scripts/test-carplay.sh       # CarPlay session logic (on the Mac)
bash Scripts/test-link.sh          # extension-to-app link: force quit, reconnects, repair (Mac)
bash Scripts/test-store.sh         # the purchase, against StoreKit's local test server (Mac)
```

Until it is unlocked, the paywall covers the app and it plays nothing, apart from one 10-minute
trial per iPhone. To buy without an
account or a charge, run the scheme **Audiomaxxer (test store)** from Xcode: it uses
`StoreKit/Unlock.storekit` instead of the App Store, and every run gives a new trial.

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
