# Changelog

All notable changes to MacMic are documented here. Measurements were produced offline with synthetic speech, modelled room acoustics, and simulated network timing; they are not guarantees for live calls.

## 2.3 — Audio continuity

**Receiver updated.** The Android app and pairing key format are unchanged. Use `macmic` for daily use and `macmic --stats` for dropout diagnostics.

- `Playout.swift` keeps packets ordered by sequence number, renders according to BlackHole consumption, and compensates for clock-rate differences between phone and Mac. Initial target buffer is 100 ms with a 130 ms upper bound, trading some latency for continuity.
- `Continuity.h` estimates the pitch of short gaps from the last voiced packet, decays the estimate over time, and crossfades when real audio returns. Long gaps end in silence.
- `Audio.m` and `Echo.cpp` reduce the tendency to treat sustained tones as noise and suppress them. Part of the echo-cancelled signal is blended with the RNNoise output in a time-aligned way. In normal mode, refreshing the system-audio reference no longer mutes the microphone for half a second.
- `Receiver.swift` requests low-latency scheduling on active connections and reports packet, filter, and output-buffer statistics.

### Reproducible offline tests

- `./tests/playout.sh` simulates a timing run with eight missing packets and 38 reorderings. Across 1,481 output blocks it reported zero buffer underruns and zero low-level blocks, both with and without filters. Recovered audio in the test is predicted audio.
- `./tests/echo.sh` discards the first second and counts 10 ms segments below 0.012 RMS among the remaining 900. Results for synthetic signals:

| Signal | 2.2 | 2.3 |
| --- | ---: | ---: |
| Harmonic voice at 186 Hz fundamental, no music | 0 | 0 |
| Same voice over music | 893 | 0 |
| 440 Hz sine, no music | 900 | 0 |
| 440 Hz sine over music | 900 | 155 |

Sine tones matching notes in the music can still be attenuated. In the two-talker medium-level test, the number of noticeably attenuated local-speech segments dropped from 22 to 14 out of 237. A separate 80 ms echo test measured 72.6 dB reduction. These are laboratory measurements and do not guarantee live Discord call quality.

## 2.2 — Speech quality during overlapping music and conversation

**Receiver updated.** Use the standard `macmic` command; the same Android APK still works. `--strict` mutes your microphone while speaker audio is playing.

- WebRTC AEC3 detects near-end speech earlier and maintains protection across short syllable pauses for about 300 ms. While local speech dominates, the echo filter attenuates high frequencies less aggressively. RNNoise and phone recording behavior are unchanged.
- Diagnostics wording changed for browsers that open BlackHole as both input and output alongside the Mac's physical output. Seeing a device in both lists does not by itself prove acoustic loopback.
- `tests/echo.sh` now also runs `tests/overlap.m`. Tests do not record audio; they use synthetic speech, synthesized music, clock drift, and irregular packet arrivals.

### Local-speech attenuation

The same synthetic speech was processed in a quiet room and then with speaker audio, across 237 active speech intervals of 20 ms each. The table reports how many intervals dropped by at least 10 dB relative to the quiet baseline. This does not measure subjective quality or lost words.

| Scenario | 2.1 | 2.2 |
| --- | ---: | ---: |
| Medium music leakage | 36 | 10 |
| Music plus a second voice | 40 | 8 |
| Louder music and second voice | 84 | 13 |
| Both parties speaking at once | 157 | 22 |
| Far end very loud | 185 | 73 |

In the two-talker medium-level test, correlation of the local voice with the quiet baseline rose from 0.586 to 0.931. In a separate 80 ms echo test where the user is silent, both versions reduced echo by 72.7 dB. Very loud audio and different room conditions can still cause distortion or echo. Live Discord calls were not verified end-to-end.

## 2.1 — Discord echo fix

**Receiver updated.** Android app, pairing key, network protocol, and Discord settings were unchanged. Release archives contained the Mac receiver, its sources, and tests; keys and APKs were never included.

- **Echo filter** — the previous SpeexDSP code reset its learned echo path whenever the reference queue reached 50 ms. The new code feeds 10 ms Mac audio blocks sequentially to WebRTC AEC3, which aligns phone and speaker signals using its own delay estimate. RNNoise reduces residual noise.
- **Audio path** — single-buffer and split-channel stereo outputs are handled. The receiver reopens the reference when the output device or sample rate changes, warns if the default output includes BlackHole, and reports routing problems detected at runtime.
- **Silence and protection** — short startup protection applies while the reference opens. Digital silence is not transmitted as filter noise. `--strict` keeps the microphone closed while audio is active and for about 450 ms afterwards; it prevents simultaneous speech.
- **Diagnostics** — `--check` inspects the audio stream and active output routes. `--stats` shows Mac reference, phone input, and BlackHole output levels. Audio is never written to a file.

### Measurements

Reduction values were computed from average signal power over the last 5.5 seconds of each test.

| Condition | Measured result |
| --- | --- |
| 80 ms delay, packet bursts, and clock drift | 0.6 dB in the previous version; 72.7 dB echo reduction in the new version |
| Delay growing from 160 ms to 225 ms | 72.7 dB echo reduction |
| 44.1 kHz output, 65 ms delay | 72.8 dB echo reduction |
| Speaker distortion and microphone noise, 25 and 320 ms | 55.3 dB and 59.9 dB total unwanted-sound reduction |
| Local speech while speaker is silent | 0.8 dB level loss |
| Both parties speaking at once | Output level 3.4 dB below local speech; local speech correlation 0.58 |

On the reference machine, a 48 kHz speaker reference was verified. Two out-of-order packets were processed correctly and a deliberately skipped packet was counted accurately. A 1 kHz test signal was measured at the BlackHole input. With real system audio playing and digitally silent phone data, receiver output stayed at the display floor. Strict-mode gating, reference interruption, and two separate stereo buffers were tested offline.

Live phone and Discord calls were not verified end-to-end. Audio from an app writing directly to BlackHole, screen-share audio, or another participant on a second device may bypass MacMic's filter. See the troubleshooting section in `README.md`.
