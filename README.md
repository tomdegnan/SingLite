# SingLite

**A lightweight, ultra-low-latency native macOS vocal monitor, 2-track karaoke studio, smart key finder, and synced lyrics teleprompter — built with Swift 6, SwiftUI & direct CoreAudio HAL.**

**轻量级 macOS 原生超低延迟人声监听与贴唱录歌工作室** —— 无需打开庞大的 Logic Pro，戴上有线耳机即可获得录音室级混响与双轨微宽、硬电音修音（`brat` 风格）、智能测调、Rubber Band R3 高保真伴奏变调与同步歌词提词体验。

---

## What's New in v3.7.0 / 新版亮点

- **Studio-Grade Backing Pitch Shifter (`Rubber Band R3 Finer Engine`) / 专业级多分辨率伴奏变调**
  - Replaced Apple's legacy `AVAudioUnitTimePitch` with an embedded multi-core **Rubber Band R3 (Finer)** engine powered by Apple `Accelerate (vDSP)`, Mid-Side stereo phase locking, and `>11.5 kHz` cymbal/air transient restoration — crisp drums and clean stereo imaging across `±6` semitones.
- **Smart Key Finder (`🪄 找调`) / 智能找调助手**
  - Automatic musical key & chorus peak detection on import (`C`, `G`, `Em`, etc.).
  - **5-Second A-Cappella Voice Matcher**: Sing 2 lines of the chorus comfortably without music — YIN pitch tracking + micro-tuning auto-calibration recommends the exact semitone shift for your vocal range.
  - **Instant 14s Chorus Loop Try-Out**: Loops the detected chorus section and switches keys mid-beat in milliseconds while monitoring your live voice.
- **7 Studio & Hyperpop Vocal Chains (incl. Charli XCX `brat` Club) / 7 套录音室与电音人声链**
  - **Modern Pop（现代流行）**, **Airy Doubler（空气双轨）**, **Warm Tape（温暖磁带）**, **`brat` Club（`brat` 电音 — 0-ms Hard Auto-Pitch quantizer + club saturation + wide synth doubler）**, **Vocal Booth（贴耳录音间）**, **Live Session（现场录音室）**, and **Pure Dry（纯净干声）** + unlimited **Custom Presets**.
  - Specifically voiced with `185 Hz` chest warmth, `380 Hz` desk de-box, `2.25 kHz` headset harshness softening, `8 kHz` condenser air, 2-stage `1176 + LA-2A` leveling, and modulated **Stereo Micro-Doubler** so even EarPods and MacBook Pro built-in mics sound full and dimensional.
- **Smart Vocal Pocket & Auto Loudness Mastering / 伴奏智能让位与自动响度母带**
  - Phase-coherent midrange ducker (`320 Hz – 3.8 kHz`) gently carves `~1.5 dB` of space in crowded instrumentals only while you sing, leaving kick/bass untouched.
  - Exported M4A / 24-bit WAV mixes are automatically loudness-optimized with a `-0.8 dBTP` true-peak ceiling.
- **Refined Fluid Timeline & Safety Protections / 自适应时间线与贴心保护**
  - Top-anchored fluid timeline stage with hover timestamp preview, dual-tone played/upcoming waveforms, **trackpad pinch-to-zoom (`1× – 10×`) & two-finger horizontal pan**, and optional **3-second pre-record countdown (`3s`)**.
  - **Anti-Feedback Unplug Guard**: Automatically pauses live monitoring the instant wired headphones disconnect before MacBook speakers can howl.
  - **Take Recovery (`⌘Z`) & Quit Guard**: Restores accidentally deleted or overwritten vocal takes with `⌘Z` and warns before closing with an unexported recording.

---

## Core Features / 核心功能

- **Ultra-Low-Latency Direct CoreAudio HAL Engine / 超低延迟直通音频引擎**
  - Runs directly inside `AudioDeviceCreateIOProcID` with selectable `32 / 64 / 128`-frame I/O buffers and automatic same-clock-domain zero-drift aggregate routing (`~5–7 ms` round-trip on wired headphones).
- **Lightweight 2-Track Backing & Recording Studio / 轻量双轨贴唱与剪辑**
  - Drag & drop `MP3 / M4A / WAV / FLAC / AIFF` backing tracks; automatic silent synced-lyrics matching on import.
  - Clean separation between **Live Sing-Along Mode** (Monitor ON) and **Mix Review Mode** (Monitor OFF) to balance vocal & backing levels post-recording.
  - Interactive In/Out **Audio Trimming（区间裁剪）** + multi-step **Undo (`⌘Z`)**.
  - Export **M4A (256 kbps AAC)** or **Lossless 24-bit WAV**, full mix or **Vocal-Only Stem**, with automatic 15 ms anti-click fades and optional 2-second ending fade-out.
- **Synced Lyrics Teleprompter / 同步歌词提词器**
  - Powered by [LRCLIB](https://lrclib.net) with smart filename cleaning, `lyrics.ovh` fallback, 1-click web search, clipboard paste, `.lrc` import, click-to-seek, `±0.5s` sync nudge, and an **Auto-Scroll toggle**.

---

## Keyboard Shortcuts / 快捷键

| Shortcut | Action / 功能 |
| :--- | :--- |
| `M` | Toggle Live Vocal Monitoring / 开启或停止监听 |
| `R` | Start / Stop Recording (or Cancel 3s Countdown) / 开始或停止录歌 |
| `Space` | Play / Pause Backing Track or Mix Review / 播放或暂停 |
| `Return` | Rewind to Start (or Trim In) / 回到开头 |
| `←` / `→` | Seek Backward / Forward 5s / 快退或快进 5 秒 |
| `C` | Toggle Trim Edit Mode / 开启或关闭剪辑模式 |
| `I` / `O` | Set Trim In / Out at Playhead / 设为裁剪起点或终点 |
| `Trackpad Pinch` | Zoom Timeline Waveform (`1× – 10×`) / 双指捏合缩放波形与左右滑动 |
| `⌘L` | Show / Hide Synced Lyrics / 显示或隐藏歌词 |
| `⌘O` | Import Backing Track / 导入伴奏轨 |
| `⌘E` | Export M4A / WAV / 导出成品 |
| `⌘Z` | Undo Vocal Overwrite, Delete, or Trim / 撤销误删、重录或裁剪 |

---

## Requirements / 系统要求

- **macOS 26.0+** (Apple Silicon Mac)
- **Wired headphones** or a USB audio interface strongly recommended for real-time vocal monitoring (Bluetooth headphones add 100–200 ms hardware codec latency).

---

## Installation / 安装方式

### Download from GitHub Releases / 直接下载安装包

1. Download `SingLite-v3.7.0-macOS-arm64.zip` from the [Releases](../../releases) page and unzip it.
2. Move `SingLite.app` into your `/Applications` folder.
3. Because this app is ad-hoc signed (not Apple Developer notarized), macOS Gatekeeper may warn on first launch. Run once in Terminal to clear quarantine:
   ```bash
   xattr -cr /Applications/SingLite.app
   ```
   Then open `SingLite` normally and grant Microphone permission when prompted.

### Build from Source / 从源码编译

Requires Xcode 26+ / Swift 6.2+ on macOS:

```bash
git clone https://github.com/tomdegnan/SingLite.git
cd SingLite

# Run unit tests
swift test

# Build & package dist/SingLite.app
./scripts/build_app.sh

# Or build a distributable GitHub Release ZIP
./scripts/package_release.sh 3.7.0
```

---

## License & Acknowledgements / 开源协议与致谢

SingLite's original Swift source code is dual-licensed under **MIT / GPL-2.0-or-later**. Compiled application binaries incorporate the [Rubber Band Library](https://breakfastquay.com/rubberband/) (R3 Finer pitch-shifting engine, Copyright Particular Programs Ltd.) and are therefore distributed as a combined work under the **[GNU General Public License v2.0 or later](LICENSE)**.

Synced lyrics search powered by the open [LRCLIB](https://lrclib.net) community database.
