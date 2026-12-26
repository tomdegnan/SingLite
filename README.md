<p align="center">
  <img src="Resources/AppIconPreview.png" width="108" alt="SingLite App Icon" />
</p>

<h1 align="center">SingLite</h1>

<p align="center">
  <strong>Ultra-low-latency native macOS vocal monitor, 2-track karaoke recorder, smart key finder & synced lyrics studio.</strong><br/>
  轻量级 macOS 原生超低延迟人声耳返、智能找调与双轨贴唱录歌工作室。
</p>

<p align="center">
  <a href="https://github.com/tomdegnan/SingLite/releases/latest"><img src="https://img.shields.io/badge/Download-v3.7.0%20(2.7%20MB)-10b981?style=flat-square" alt="Download v3.7.0" /></a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20(Apple%20Silicon)-blue?style=flat-square" alt="macOS 26+" />
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?style=flat-square" alt="Swift 6.2" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPLv2%2B-lightgrey?style=flat-square" alt="GPLv2+" /></a>
</p>

<p align="center">
  <img src="Resources/screenshots/studio-hero.png" width="100%" alt="SingLite Studio — ~6.5 ms Live Vocal Monitoring, 2-Track Waveform Recording & Synced Lyrics" />
</p>

<table>
  <tr>
    <td width="55%" valign="top">
      <img src="Resources/screenshots/smart-key-finder.png" width="100%" alt="Smart Key Finder — 5s A Cappella Matcher & Instant Chorus Loop" />
      <p align="center"><sub><strong>Smart Key Finder</strong> · 5s a cappella voice matcher + instant chorus loop</sub></p>
    </td>
    <td width="45%" valign="top">
      <img src="Resources/screenshots/vocal-chains.png" width="100%" alt="7 Studio & brat Club Vocal Chains" />
      <p align="center"><sub><strong>7 Vocal Chains</strong> · Modern Pop, Airy Doubler, Warm Tape, <code>brat</code> Club & Smart Vocal Pocket</sub></p>
    </td>
  </tr>
</table>

---

## Why SingLite?

Opening a 70 GB DAW like Logic Pro just to put on headphones, add a bit of vocal reverb/compression, and sing along to an instrumental track for 15 minutes is overkill.

**SingLite** is a tiny (~2.7 MB), single-window native SwiftUI utility built directly on **CoreAudio HAL (`AudioDeviceCreateIOProcID`)** for ~5–7 ms headphone monitoring, high-fidelity **Rubber Band R3** backing track pitch-shifting, automatic voice-to-song key matching, and 2-track vocal cover recording.

- **Zero telemetry, zero analytics, zero accounts.** The only network call happens when you search song lyrics (queries public [LRCLIB](https://lrclib.net) / `lyrics.ovh`).

---

## Highlights (v3.7.0)

- **~6 ms Direct CoreAudio HAL Monitoring**: Bypasses `AVAudioEngine` live monitoring buffers; supports `32 / 64 / 128`-frame I/O buffers and zero-drift same-clock-domain aggregate routing, plus automatic hardware latency alignment for recorded takes.
- **7 Studio & Electronic Vocal Chains**:
  - **Modern Pop**, **Airy Doubler**, **Warm Tape**, **`brat` Club** *(0-ms hard pitch-quantized hyperpop vocal snap + club grit + wide stereo synth doubler)*, **Vocal Booth**, **Live Session**, and **Pure Dry** + unlimited **Custom Presets**.
  - Voiced with `185 Hz` chest warmth, `380 Hz` desk de-box, `2.25 kHz` headset harshness cut, `8 kHz` condenser air, 2-stage `1176 + LA-2A` optical leveling, phase-coherent `5.5 kHz` split-band De-Esser, Apple's `0.0 ms` `MatrixReverb`, and modulated **Stereo Micro-Doubler** — tuned so even wired EarPods and MacBook Pro mics sound full.
- **Smart Key Finder (`🪄 Find Key`) + Rubber Band R3 Pitch Engine**:
  - Automatically detects the instrumental's musical key (`C`, `G`, `Em`, etc.) and chorus peak on import.
  - **5-Second A-Cappella Matcher**: Sing 2 lines of the chorus comfortably without music; YIN pitch tracking + micro-tuning auto-calibration recommends the exact semitone shift (`-6 ... +6 st`).
  - **Instant 14s Chorus Loop**: Loops the chorus and flips keys mid-beat in milliseconds while monitoring your live voice.
  - **Embedded Multi-Core Rubber Band R3 (Finer)**: Uses Apple `Accelerate (vDSP)`, Mid-Side stereo phase locking, and `>11.5 kHz` cymbal transient air restoration so `-3` or `-4` semitone shifts keep crisp drums and stereo clarity.
- **2-Track Mix Studio, Trackpad Zoom & Auto Mastering**:
  - Drop `MP3 / M4A / WAV / FLAC / AIFF` backing tracks; live vocal stem waveform recording with **Smart Vocal Pocket** (carves `~1.5 dB` of `320 Hz – 3.8 kHz` midrange space in the instrumental only while you sing).
  - Fluid top-anchored timeline with hover scrub timestamps, dual-tone waveforms, **trackpad pinch-to-zoom (`1×–10×`) & two-finger horizontal pan**, non-destructive/apply **Trim** (`I` / `O`), and optional **3-second pre-record countdown (`3s`)**.
  - Export **256 kbps M4A** or **Lossless 24-bit WAV** (full mix or vocal-only stem) with automatic streaming loudness normalization (`-0.8 dBTP` ceiling) and anti-click fades.
- **Synced Lyrics & Safety Guards**:
  - Automatic background [LRCLIB](https://lrclib.net) synced `.lrc` matching on track import, manual `.lrc`/clipboard import, `±0.5s` offset nudge, and Auto-Scroll toggle.
  - **Headphone-Unplug Anti-Feedback Guard** (instantly pauses monitoring before MacBook speakers can howl) + **`⌘Z` Vocal Take Recovery** & unexported-take quit confirmation.

---

## Installation

### Option 1: Prebuilt App (Apple Silicon · macOS 26.0+)

1. Download **[`SingLite-v3.7.0-macOS-arm64.zip`](https://github.com/tomdegnan/SingLite/releases/download/v3.7.0/SingLite-v3.7.0-macOS-arm64.zip)** from [Releases](https://github.com/tomdegnan/SingLite/releases/latest) and unzip it.
2. Drag `SingLite.app` into `/Applications`.
3. Because the binary is ad-hoc signed (not notarized with a paid Apple Developer ID yet), clear macOS Gatekeeper quarantine once in Terminal:
   ```bash
   xattr -cr /Applications/SingLite.app
   ```
4. Launch `SingLite`, grant Microphone access, and plug in **wired headphones** (Bluetooth headphones add ~150 ms hardware codec latency, which makes live vocal monitoring unusable in any audio app).

### Option 2: Build from Source

Requires Xcode 26+ / Swift 6.2+ on macOS:

```bash
git clone https://github.com/tomdegnan/SingLite.git
cd SingLite

swift test                        # Run all 15 DSP & parser unit tests
./scripts/build_app.sh            # Build dist/SingLite.app
./scripts/package_release.sh      # Build release ZIP + SHA-256
```

---

## Keyboard Shortcuts

| Key | Action |
| :--- | :--- |
| `M` | Toggle live vocal monitoring |
| `R` | Start / stop recording (or cancel `3s` countdown) |
| `Space` | Play / pause backing track or 2-track mix review |
| `Return` | Rewind to start (or Trim In point) |
| `←` / `→` | Seek backward / forward 5 seconds |
| `C` | Toggle Trim mode |
| `I` / `O` | Set Trim In / Out at playhead |
| `Trackpad Pinch` | Cursor-anchored waveform zoom (`1×–10×`) & two-finger scroll |
| `⌘L` | Show / hide synced lyrics teleprompter |
| `⌘O` | Import backing track |
| `⌘E` | Export mastered M4A / 24-bit WAV / Vocal stem |
| `⌘Z` | Undo vocal overwrite, delete, or trim |

---

## 中文简介

**SingLite** 是专为 macOS 打造的超轻量（安装包仅 2.7 MB）原生人声耳返与双轨贴唱录歌工具（支持完整中/英文界面切换，可在左上角耳机菜单或欢迎页一键切换）：

- **约 6 ms CoreAudio HAL 硬件直通监听**：搭配有线耳机即可获得近零延迟的混响、双级光电压缩、环境降噪、分频去齿音与立体声微合唱加厚（专门针对 EarPods 与 MacBook 内置麦做了胸腔补厚与去生硬感调校）。
- **7 套风格声学链**：`现代流行`、`空气双轨`、`温暖磁带`、`brat 电音`（零速硬电音修音 + 俱乐部失真双轨）、`贴耳录音间`、`现场录音室`、`纯净干声`，支持保存自定义预设。
- **智能找调（`🪄 找调`）+ Rubber Band R3 变调引擎**：自动识别伴奏原调与副歌高潮；支持 **5 秒无伴奏清唱自动配调** 与 **14 秒副歌循环毫秒级换调试唱**；底层采用多核并行的 **Rubber Band R3 (Finer)** 引擎，降调不糊鼓点。
- **贴心细节**：导入伴奏自动静默匹配同步歌词、开口唱时伴奏中频智能微让位、导出自动响度标准化、拔掉耳机瞬间停监听防啸叫、触控板双指捏合放大波形、误删或误重录按 `⌘Z` 一键找回。

---

## License & Credits

SingLite's original Swift source code is dual-licensed under **MIT / GPL-2.0-or-later**. Compiled binaries incorporate the [Rubber Band Library](https://breakfastquay.com/rubberband/) (R3 Finer engine, Copyright Particular Programs Ltd.) and are distributed under the **[GNU General Public License v2.0 or later](LICENSE)**. Synced lyrics powered by [LRCLIB](https://lrclib.net).
