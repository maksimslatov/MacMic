# MacMic Network Protocol

MacMic uses UDP only, on the local network, with no internet dependency. The phone discovers the Mac via Bonjour (`_macmic2._udp`, service name `MacMic`, port **45828**); the receiver binds `0.0.0.0:45828`. Local IPv4 broadcast and subnet-directed broadcast are also used as discovery fallbacks.

All multi-byte integers are big-endian. `HMAC(K, M)` is HMAC-SHA256 with a 32-byte output. `master` is the 32-byte pre-shared key decoded from base64 in `macmic.key`.

## 1. Handshake

### Hello (phone → Mac)

```
offset  size  field
0       4     "HI02"
4       16    client_nonce (random)
20      32    HMAC(master, bytes[0..20])
```

Total: **52 bytes**. The receiver ignores packets that are not exactly 52 bytes, not valid HMAC, or received while a stream is already active.

### Answer (Mac → phone)

```
offset  size  field
0       4     "OK02"
4       16    client_nonce (echoed)
20      16    server_nonce (random salt)
36      32    HMAC(master, bytes[0..36])
```

Total: **68 bytes**. The phone validates the echoed nonce, source port 45828, and HMAC before proceeding.

### Session key derivation (both sides)

```
challenge = client_nonce || server_nonce          (32 bytes)
session_key = HMAC(master, "KEY2" || challenge)   (32 bytes)
```

`session_key` is used as an AES-256 key for audio and as the HMAC key for acknowledgements. A fresh `server_nonce` gives every connection a new session key.

Repeated identical hellos are answered with the cached answer to tolerate UDP retransmission. Pending handshakes expire after 4 seconds.

## 2. Audio packets (phone → Mac)

```
offset  size  field
0       4     "MIC2"
4       8     sequence number (unsigned, big-endian)
12      var   AES-GCM ciphertext
```

- **Nonce:** the first 12 bytes of the packet, i.e. `"MIC2" || sequence_number`. Each sequence number is used once with the session key.
- **Tag:** 16 bytes appended by AES-GCM, so the full packet is `12 + len(pcm) + 16` bytes.
- **Payload:** sequence + 1 encrypted frames of 960 bytes (480 samples × 16-bit signed little-endian PCM, 48 kHz mono, 10 ms), giving **988-byte** audio packets.
- **End of stream:** a 28-byte packet encrypting an empty payload (`12 + 0 + 16`). If its sequence number is at or beyond the next expected packet, the receiver ends the session.

Receiver validation order: prefix `"MIC2"`, length 988 or 28, matching active connection (or pending handshake), sequence number within signed 32-bit range, successful AES-GCM open. Invalid packets are dropped silently.

## 3. Acknowledgements (Mac → phone)

Every 20th received packet, the receiver sends:

```
offset  size  field
0       4     "ACK2"
4       8     sequence number being acknowledged (big-endian)
12      32    HMAC(session_key, bytes[0..12])
```

Total: **44 bytes**. The phone accepts an ACK only when the HMAC matches and the acknowledged sequence number is greater than the last one seen. Receipt of a valid ACK refreshes the phone's liveness timer; the phone stops transmitting after 1.6 seconds without a new ACK. The receiver closes a connection after 1.5 seconds without audio.

## 4. Playout and timing

The receiver's `Playout` queue starts playback once at least 100 ms of audio (and 3 packets) is buffered, or advances the target by 10 ms per stall up to 130 ms. Packets arriving late (below the next expected sequence) are dropped and counted; out-of-order future packets are stored and played in sequence. Missing packets are filled by `Continuity.h`, which repeats a pitch estimate from the previous frame and decays it over roughly 30–40 ms; long gaps produce silence.

The Mac render path resamples the phone stream with a small drift correction (up to ±2500 ppm) driven by the smoothed queue depth, so independent phone and BlackHole clocks do not slowly drain or overflow the buffer.

## 5. Security properties and limits

- The master key is static and shared out-of-band (embedded in the APK and stored in `macmic.key`). Anyone holding it can complete the handshake. The key bundled in the public repository and prebuilt `MacMic.apk` is a public default for trusted LANs; rotate it for private use.
- Each session gets an independent AES-GCM key from the handshake; nonces are unique per sequence number within a session, and the 64-bit sequence space is bounded to `Int32.max` by the receiver.
- The Mac never sends audio back to the phone. The echo reference is captured locally from the default output device and stays in memory.
- UDP has no congestion control or reliability; the protocol is designed for a trusted local Wi-Fi/LAN link. Do not expose port 45828 to the internet.
