# SingLite

**A lightweight, ultra-low-latency native macOS vocal monitor, karaoke recorder, and synced lyrics studio — built with SwiftUI & direct CoreAudio HAL.**

**轻量级 macOS 原生超低延迟人声监听与贴唱录歌工具** —— 无需打开庞大的 Logic Pro，戴上耳机即可获得丝滑混响、压缩、降噪、伴奏升降调、双轨贴唱剪辑与同步歌词提词体验。

---

## Features / 核心功能

- **Ultra-Low-Latency Direct CoreAudio HAL Engine / 超低延迟直通音频引擎**
  - Runs directly inside `AudioDeviceCreateIOProcID` with selectable 32 / 64 / 128-frame I/O buffers and automatic same-clock-domain zero-drift aggregate routing (~6 ms round-trip on wired headphones).
  - 绕过 `AVAudioEngine` 额外缓冲，直接运行在 CoreAudio HAL 硬件回调中，支持自由选择输入/输出设备与 32 / 64 / 128 帧缓冲，并支持「贴唱延迟自动对齐」开关。
- **Zero-Latency Studio Vocal Chain / 0 延迟人声效果链**
  - 80 Hz HPF → Mic Gain → Soft Downward Expander **Noise Reduction（降噪）** → Soft-Knee **Vocal Compressor（压缩 + 实时 GR 显示）** → Phase-Coherent 5.5 kHz Split-Band **De-Esser（齿音消除）** → Apple Native 0.0 ms **MatrixReverb（混响）** → Warm Band-Limited Stereo **Echo（回声）** → Master Vocal Volume.
  - 5 built-in presets (**经典 KTV / 演唱会 / 录音棚 / 抒情 / 干声**) + save & manage unlimited **Custom Presets（自定义预设）**.
- **Lightweight 2-Track Backing & Recording Studio / 轻量双轨贴唱与剪辑**
  - Drag & drop `MP3 / M4A / WAV / FLAC / AIFF` backing tracks with **±6 semitone Key Pitch Shifting（伴奏升降调）**.
  - Live real-time red waveform while recording; cleanly separates **Live Sing-Along Mode** (Monitor ON) from **Mix Review Mode** (Monitor OFF) to adjust backing & vocal balance post-recording.
  - Interactive In/Out **Audio Trimming（区间裁剪）** with multi-step **Undo (`⌘Z`)**.
  - Export **M4A (256 kbps AAC)** or **Lossless 24-bit WAV**, full mix or **Vocal-Only Stem**, with automatic 15 ms anti-click micro-fades and optional 2-second ending fade-out.
- **Synced Lyrics Teleprompter / 同步歌词提词器**
  - Powered by [LRCLIB](https://lrclib.net) with automatic filename cleaning (strips `(Instrumental)`, AI stem tags, `KTV`, etc.), title fallback, `lyrics.ovh` secondary fallback, 1-click web search, clipboard paste, and `.lrc` file import.
  - Smooth auto-scrolling highlight, click-to-seek, `±0.5s` sync nudge, and an **Auto-Scroll toggle** for free manual scrolling.
- **Native macOS 26/27 Design / 原生 macOS 体验**
  - Built with Swift 6, SwiftUI Liquid Glass controls, adaptive Light & Dark mode, floating window pin, and responder-safe single-key DAW shortcuts.

---

## Keyboard Shortcuts / 快捷键

| Shortcut | Action / 功能 |
| :--- | :--- |
| `M` | Toggle Live Vocal Monitoring / 开启或停止监听 |
| `R` | Start / Stop Recording / 开始或停止录歌 |
| `Space` | Play / Pause Backing Track or Mix Review / 播放或暂停 |
| `Return` | Rewind to Start (or Trim In) / 回到开头 |
| `←` / `→` | Seek Backward / Forward 5s / 快退或快进 5 秒 |
| `C` | Toggle Trim Edit Mode / 开启或关闭剪辑模式 |
| `I` / `O` | Set Trim In / Out at Playhead / 设为裁剪起点或终点 |
| `⌘L` | Show / Hide Synced Lyrics / 显示或隐藏歌词 |
| `⌘O` | Import Backing Track / 导入伴奏轨 |
| `⌘E` | Export M4A / WAV / 导出成品 |
| `⌘Z` | Undo Trim / 撤销裁剪 |

---

## Requirements / 系统要求

- **macOS 26.0+** (Apple Silicon recommended)
- Wired headphones or USB audio interface recommended for lowest monitoring latency (Bluetooth headphones inherently add 100–200 ms hardware latency).

---

## Installation / 安装方式

### Download from GitHub Releases / 直接下载安装包

1. Download `SingLite-v3.2.0-macOS-arm64.zip` from the [Releases](../../releases) page and unzip it.
2. Move `SingLite.app` into your `/Applications` folder.
3. Because this app is ad-hoc signed (not Apple Developer notarized), macOS Gatekeeper may warn on first launch. Run once in Terminal to clear quarantine:
   ```bash
   xattr -cr /Applications/SingLite.app
   ```
   Then open `SingLite` normally and grant Microphone permission when prompted.

### Build from Source / 从源码编译

Requires Xcode 26+ / Swift 6.2+ on macOS:

```bash
git clone https://github.com/<your-username>/SingLite.git
cd SingLite

# Run unit tests
swift test

# Build & package dist/SingLite.app
./scripts/build_app.sh

# Or build a distributable GitHub Release ZIP
./scripts/package_release.sh
```

---

## License / 开源协议

Released under the [MIT License](LICENSE).

Lyrics search powered by the open [LRCLIB](https://lrclib.net) community database.
