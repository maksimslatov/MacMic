<p align="center">
  <img src="docs/assets/banner.svg" alt="MacMic — low-latency encrypted microphone bridge for macOS and Android" width="100%">
</p>

<p align="center">
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-68edd0?style=flat-square"></a>
  <img alt="Platform: macOS + Android" src="https://img.shields.io/badge/platform-macOS%20%2B%20Android-68edd0?style=flat-square">
  <img alt="Audio: 48 kHz mono" src="https://img.shields.io/badge/audio-48%20kHz%20mono-68edd0?style=flat-square">
  <img alt="Latency: 10 ms frames" src="https://img.shields.io/badge/frames-10%20ms-68edd0?style=flat-square">
</p>

**MacMic** turns an Android phone into a low-latency, encrypted microphone for a Mac. Audio is captured on the phone, sent over your local Wi-Fi network in 10 ms frames, cleaned on the Mac with WebRTC AEC3 echo cancellation and RNNoise, and delivered to any app through the [BlackHole 2ch](https://existential.audio/blackhole/) virtual audio device — ready for Discord, Zoom, or any other call app.

No cloud, no accounts, no audio written to disk. Only two devices on the same LAN are involved.

## Features

- **Phone → Mac microphone bridge** over local UDP with Bonjour discovery — no cables or cloud relay.
- **Encrypted transport** — every session uses an AES-GCM session key derived from a 256-bit pre-shared key; handshake, audio, and acknowledgements are authenticated with HMAC-SHA256.
- **WebRTC AEC3 echo cancellation** on the Mac using an in-memory CoreAudio process tap of the real output device as the reference signal.
- **RNNoise** speech denoising after echo cancellation.
- **Jitter-tolerant playout** — packet reordering, loss, bursts, clock skew, and long stalls are handled by a dedicated `Playout` queue and a `Continuity` predictor that hides short gaps without playback glitches.
- **Half-duplex strict mode** (`--strict`) mutes the microphone while speaker output is active and until it is verified.
- **Diagnostics built in** — live signal levels, AEC3 filter state, packet loss/reorder counters, and an audio-path self-check (`--check`) that works without the phone.
- **Privacy first** — the echo reference never leaves the Mac, and received audio is only held in memory.

## Architecture

<p align="center">
  <img src="docs/assets/architecture.svg" alt="MacMic architecture: Android mic, encrypted UDP transport, macOS receiver with AEC3 and RNNoise, BlackHole output" width="100%">
</p>

1. **Android app** captures 48 kHz mono 16-bit PCM, slices it into 480-sample (10 ms) frames, encrypts each frame with AES-GCM, and sends it over UDP to the Mac discovered via Bonjour (`_macmic2._udp`).
2. **Mac receiver** authenticates the session, decrypts frames, and feeds them through `Playout.swift` (ordering, loss concealment, adaptive target buffering and clock-skew correction).
3. **DSP chain** runs WebRTC AEC3 against the tapped system output and then RNNoise. Digital silence stays bit-exact.
4. **BlackHole 2ch** receives the cleaned microphone stream at 48 kHz, where your call app can pick it up.

<p align="center">
  <img src="docs/assets/android-ui.svg" alt="MacMic Android interface preview" width="280">
</p>

## Requirements

| Side | Requirements |
| --- | --- |
| **Mac receiver** | macOS with CoreAudio Process Tap support (System Audio Recording permission), [BlackHole 2ch](https://existential.audio/blackhole/) configured at 48,000 Hz, Xcode Command Line Tools, Python 3, and internet access for the first build. |
| **Android app** | Android 7.0 (API 24) or newer, JDK 17, Android SDK 35, and OpenSSL (`openssl` CLI) for first-time key generation. |
| **Tests (optional)** | `say`, `ffmpeg`, and a Python virtual environment with `cryptography` for the transport test. |

## Quick start

```bash
git clone https://github.com/maksimslatov/macmic.git
cd macmic
./kurulum.sh
```

### One-command installer

`./kurulum.sh` walks through everything in order:

1. Verifies Xcode Command Line Tools and required tools (`git`, `curl`, `python3`, `clang`, `swiftc`, `openssl`), installing missing Homebrew packages when needed.
2. Checks for **BlackHole 2ch** and offers to install it with Homebrew if missing.
3. Uses the bundled `macmic.key` and prebuilt `MacMic.apk` (or builds a fresh APK with `--rebuild-apk`). If an Android device is connected over ADB, it offers to install the APK.
4. Builds the Mac receiver with `./build-mac.sh`.
5. Sets **BlackHole 2ch** to **48,000 Hz** through CoreAudio.
6. Installs `bin/macmic` into `PATH` and configures `~/.zshrc`, so typing `macmic` in a new Terminal works immediately.

Options: `./kurulum.sh --rebuild-apk`, `./kurulum.sh --yes`, `./kurulum.sh --help`.

> **About the bundled key and APK:** the repository ships a default `macmic.key` and a `MacMic.apk` built with that key so anyone can install and run MacMic quickly. The key is therefore **public** (it is also extractable from the APK), and this default setup is only intended for trusted LAN use. To use your own private key, stop the receiver, delete `macmic.key`, run `./build-android.sh` to build a new APK, reinstall it, and start the receiver again.

### Manual installation

#### 1. Pairing key

Both sides share a 256-bit key stored in `macmic.key` (base64). The repository includes a default public key; `./build-android.sh` generates a fresh one automatically if the file is missing:

```bash
# Optional manual generation (same format as the script):
(umask 077; openssl rand -base64 32 > macmic.key)
```

> **With the default public key, audio is encrypted per session but anyone with the repository/APK can derive the key.** Switch to a private key with the rotation steps above if you need protection from other people on the same LAN. Do not commit a private key and do not share a private-key APK.

#### 2. Android app

```bash
./build-android.sh
```

This generates a key if needed, builds a release APK, verifies its signature when `apksigner` is available, and writes `MacMic.apk` in the project root. You can also set `MACMIC_COPY_TO=~/Downloads` to copy it elsewhere. By default the APK is signed with the local debug keystore so it can be sideloaded immediately; for a proper release key, create `android/keystore.properties`:

```properties
storeFile=/absolute/path/to/release.jks
storePassword=…
keyAlias=…
keyPassword=…
```

A prebuilt `MacMic.apk` built from this source with the bundled default key is included in the repository root. Transfer it to the phone and install it (allow installation from unknown sources).

#### 3. Mac receiver

```bash
./build-mac.sh
```

The first run downloads and builds WebRTC Audio Processing 1.3, Abseil, and RNNoise into `.build/` and `vendor/`; subsequent runs are fast. The result is `bin/macmic`. Launch it with `./MacMic.command`, or add `bin` to your `PATH` and run `macmic`.

#### 4. Configure BlackHole and Discord

1. Open **Audio MIDI Setup** and set **BlackHole 2ch** to **48,000 Hz**.
2. In Discord (or any call app), choose **BlackHole 2ch** as the **input** device and your speakers or headphones as the **output** device.
3. Make your Mac's **default output** the same physical speakers/headphones. Do **not** select BlackHole (or a Multi-Output that includes it) as output, and do not route other apps directly into BlackHole — those streams bypass MacMic's filters.
4. In Terminal, run `macmic` (or `./MacMic.command`). Only one receiver can run at a time.
5. On the phone, open MacMic, tap **Başlat** (Start), and grant microphone permission. On the Mac, grant System Audio Recording permission to Terminal when prompted (you may need to reopen Terminal afterwards).
6. While music or a call is playing on the Mac, look for **Mac çıkış sesi doğrulandı** ("Mac output audio verified") in the Terminal. This confirms MacMic is receiving the system output reference; it does not measure what the other person hears.
7. When finished, tap **Durdur** (Stop) on the phone and press **Ctrl+C** on the Mac. If you only close the Mac side, the phone will reconnect automatically.

## Receiver CLI

```
macmic [--strict | --no-echo | --raw] [--stats] [--check]
```

| Option | Description |
| --- | --- |
| `macmic` | Full pipeline: WebRTC AEC3 echo cancellation followed by RNNoise. Allows double-talk. |
| `macmic --stats` | Every 5 seconds, prints peak levels (Mac reference, phone input, BlackHole output), filter state, estimated AEC delay, packet loss/reorder counters, buffer target, and restart count. |
| `macmic --check` | Five-second audio path check without a phone. Run while audio is playing on the Mac. Can be used while the receiver is running. |
| `macmic --strict` | Mutes the microphone while output audio is present and for about 450 ms afterwards, and stays muted until a reference signal is verified. Half-duplex — prevents simultaneous speech. |
| `macmic --no-echo` | RNNoise only; for headphones or when system audio permission is unavailable. |
| `macmic --raw` | Bypasses all audio filters (useful for comparisons). |
| `macmic --help` | Prints usage. |

`--stats` works with normal, strict, and raw modes. Stop the receiver with **Ctrl+C** to change modes. Strict mode cannot suppress audio that another app writes directly to BlackHole, and continuous music or game audio will keep the microphone muted while it plays.

### Diagnosing dropouts

Watch the **missing**, **late**, **underruns**, and **restarts** counters with `macmic --stats`.

- **Late** counts packets that arrived after their playback time; a packet can be both missing and late.
- **Underruns** indicates the render callback found no ready samples after playback started.
- **Longest interval** is the largest gap between packet arrivals since the connection started.
- The initial playout target is **100 ms**, rising up to **130 ms** when loss repeats. The reported **output buffer** is only the processed portion; total conversational latency is higher.
- If counters are steady but speech still breaks up, try headphones and compare with `macmic --raw`. If the issue only occurs in one app, review that app's voice-activity threshold and noise suppression settings.

### If echo persists

- **Direct acoustic loop** — stop MacMic on the phone while the call and Mac audio continue. If friends still hear themselves after a few seconds, audio is looping outside this stream. Check Discord screen-share audio, a second call window, other microphones, and apps writing directly to BlackHole.
- **Missing output reference** — run `macmic --check` while a friend speaks or audio plays. If only silence is detected, check Discord's output device and the macOS System Audio Recording permission.
- **Microphone loop** — with other apps silent, run `macmic --stats`. If the **Mac** and **phone** levels rise together while you are silent, lower the speaker volume or use headphones. **Output** is what MacMic writes to BlackHole; −120 dBFS is the display floor.
- **Output changes** — the receiver watches the default output device and sample rate and reconnects the reference automatically. Normal mode waits up to about half a second at startup; if no reference can be opened, it continues with noise reduction only, and speaker audio may leak back.

## Network and security notes

- Discovery uses Bonjour `_macmic2._udp` and local IPv4; UDP port **45828** must be reachable between devices. Do not forward this port from the internet. Guest Wi-Fi, client isolation, and VPNs can block pairing.
- Audio is 48 kHz, 16-bit, mono PCM in 10 ms packets. Wi-Fi, the Android recording buffer, the receiver buffer, DSP, and the call app all add latency.
- Handshake, session key derivation, packet format, and ACK details are documented in [`docs/PROTOCOL.md`](docs/PROTOCOL.md).
- The pre-shared key lives in `macmic.key` on the Mac and is compiled into the APK at build time. The bundled default key is public and shared by all users of the repository/APK; rotate it (delete `macmic.key` and rebuild the APK) for private use or on untrusted networks. Session keys are derived per connection; audio packets are encrypted with AES-GCM and authenticated with HMAC-SHA256.

## Building from source

### Mac receiver

`./build-mac.sh` performs:

1. `./build-echo.sh` — downloads WebRTC Audio Processing 1.3 (SHA-256 pinned) and builds it with Meson/Ninja in a local virtual environment under `.build/`, then compiles `Echo.cpp`.
2. Clones RNNoise at a pinned commit (`vendor/rnnoise`), verifies and unpacks its model data, and builds `librnnoise.a`.
3. Compiles `Audio.m` (Objective-C, ARC) and `Receiver.swift` with `Playout.swift`, applies the ad-hoc signature, and writes `bin/macmic`.

Third-party license texts are in [`licenses/`](licenses/).

### Android app

`android/` is a standard Gradle project (AGP 8.7.2, Kotlin 2.0.21, compile/target SDK 35, min SDK 24). `./build-android.sh` runs `:app:assembleRelease`. `BuildConfig.PAIR_KEY` is populated from `macmic.key` at build time; the app requires the key to exist.

### Tests

The tests are deterministic and do not open a physical microphone unless noted:

| Command | What it checks |
| --- | --- |
| `./tests/playout.sh` | Synthetic packet bursts, reordering, drops (8 missing, 38 reordered), long stalls, silence decay and recovery, with and without DSP filters. Requires the receiver components built. |
| `./tests/audio.sh` | Synthetic clicks, speech via macOS `say`, artificial echo, stereo tap gating, and strict-mode startup/mute/resume behavior. |
| `./tests/echo.sh` | Two synthetic talkers, variable delay, clock drift, jitter, noise/distortion, and overlapping speech/tones/music quality metrics; also runs `tests/overlap.m`. |
| `./tests/transport.sh` | End-to-end encrypted UDP transport test against a running receiver with a 1 kHz tone checked at BlackHole. Stop any running `macmic` first. Use `--reference` for the live Mac output check. Requires `ffmpeg`, `say`, and `.build/testenv` with `cryptography` (`python3 -m venv .build/testenv && .build/testenv/bin/pip install cryptography`). |

Historical measurements and release notes are in [`CHANGELOG.md`](CHANGELOG.md).

## Project layout

```
kurulum.sh               One-command installer: prerequisites, APK/key, build, audio setup, PATH
MacMic.apk               Prebuilt Android APK using the bundled default key
macmic.key               Default shared pairing key (public; rotate for private use)
Audio.h / Audio.m        CoreAudio output, system tap, RNNoise/AEC mixing, strict gating
Continuity.h             Pitch-based short-gap concealment (48 kHz mono PCM)
Echo.h / Echo.cpp        WebRTC AEC3 wrapper and tuned echo-control factory
Playout.swift            Packet ordering, jitter buffer, loss handling, clock skew
Receiver.swift           UDP receiver, handshake, crypto, CLI, diagnostics
MacMic.plist             Receiver Info.plist (permissions and Bonjour services)
MacMic.command           Convenience launcher for bin/macmic
android/                 Android app (Kotlin, no Compose dependency)
tests/                   Offline DSP, playout, and encrypted transport tests
docs/                    Architecture images and protocol documentation
licenses/                Third-party license texts
```

## Türkçe hızlı başlangıç

MacMic, Android telefonu Mac için düşük gecikmeli ve şifreli bir mikrofona dönüştürür. Ses yalnızca yerel ağda kalır; bulut veya hesap gerekmez.

1. Depoyu klonlayın: `git clone https://github.com/maksimslatov/macmic.git && cd macmic`.
2. Tek komutla kurun: `./kurulum.sh`. Bu komut araçları ve BlackHole 2ch'yi kontrol eder, gerekirse kurar, Mac alıcısını derler, BlackHole'u 48 kHz yapar ve `macmic` komutunu Terminal'e ekler.
3. `./kurulum.sh` kullanmak istemezseniz: `./build-mac.sh` ile alıcıyı derleyin ve repodaki hazır `MacMic.apk` dosyasını telefona kurun (veya kendi anahtarınızla `./build-android.sh` çalıştırın).
4. Yeni bir Terminal açın ve `macmic` yazın (veya `MacMic.command` dosyasını açın). Aynı anda tek alıcı çalıştırın.
5. Telefonda **Başlat**'a dokunun ve mikrofon iznini verin. Mac'te istenirse Terminal'e sistem sesini yakalama izni verin; izni değiştirdikten sonra Terminal'i yeniden açmanız gerekebilir.
6. Discord'da giriş için **BlackHole 2ch**, çıkış için hoparlörünüzü veya kulaklığınızı seçin. Mac'in varsayılan çıkışı da aynı fiziksel cihaz olsun. Çıkışa BlackHole'u veya onu içeren çoklu çıkış aygıtını seçmeyin. BlackHole 2ch'yi Ses MIDI Ayarları'nda **48.000 Hz** yapın.
7. Mac'te ses çalarken Terminal'de **Mac çıkış sesi doğrulandı** mesajını görün. Bitirince telefonda **Durdur**'a dokunun, Mac'te **Ctrl+C** ile çıkın.

Ayrıntılı komutlar ve sorun giderme adımları için yukarıdaki İngilizce bölümlere bakın:

- Müzik ve konuşma aynı anda: normal `macmic` kullanın. `--strict` hoparlör sesi varken mikrofonu bilerek kapatır.
- Tanılama: `macmic --stats` (seviyeler, paket kaybı, sıra değişimi, tampon) ve `macmic --check` (telefonsuz 5 saniyelik ses yolu denetimi).
- Yankı sürüyorsa: kulaklıkla deneyin, Discord çıkışını ve diğer uygulamaları kontrol edin, doğrudan BlackHole'a yazan uygulamaları kapatın.
- Anahtarı değiştirmek için: alıcıyı durdurun, `macmic.key` dosyasını silin, `./build-android.sh` ile yeni APK üretip yeniden kurun ve alıcıyı yeniden başlatın. Repodaki varsayılan `macmic.key` herkese açık olduğu için özel kullanımda mutlaka kendi anahtarınızı üretin.

## License

MacMic is released under the [MIT License](LICENSE). Third-party components (WebRTC Audio Processing, Abseil, RNNoise, SpeexDSP, FFT/PFFFT) retain their own licenses, included in [`licenses/`](licenses/).

The measurement figures in `CHANGELOG.md` were produced with synthetic signals and simulated network timing; they do not guarantee call quality in every room or application.
