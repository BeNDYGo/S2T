# S2T · Offline dictation for macOS with Telegram TinyASR

[Download S2T](https://github.com/BeNDYGo/S2T/releases/latest) · [Русский](../README.md)

Press **Option Shift D** to dictate into the focused text field. Press it again to finish. Speech recognition runs locally on your Mac using [Telegram’s TinyASR models](https://huggingface.co/TelegramMessenger/TinyASR). Choose whole-recording transcription or insert phrases as you pause. In pause mode, Silero VAD detects speech boundaries while recording continues.

![S2T transcript editor with fictional notes](images/history.png)

## Installation

Requires **Apple Silicon and macOS 14 or later**. The interface and spoken punctuation commands are in Russian.

1. **[Download S2T.dmg](https://github.com/BeNDYGo/S2T/releases/download/v2.0.0/S2T-2.0.0-arm64.dmg)** from [GitHub Releases](https://github.com/BeNDYGo/S2T/releases/latest). Open the disk image and drag S2T into Applications. The ZIP is an alternative download.
2. Open S2T. The build is not notarized by Apple. If macOS blocks launch and you trust the download, go to **System Settings → Privacy & Security** and allow S2T to open.
3. Click the waveform in the menu bar and download a **Telegram TinyASR** language pack such as **RU + EN** (about 33 MB).
4. Grant **Microphone** access to record. Enable **S2T** under **System Settings → Privacy & Security → Accessibility** to paste into the focused field. Without this permission, S2T copies the transcript to the clipboard.

![macOS Privacy & Security showing Open Anyway for S2T](images/macos-open-anyway.png)

Press **Option Shift D** to start dictating and again to transcribe the recording.

For pause mode, install [uv](https://docs.astral.sh/uv/getting-started/installation/) and select **По паузам → Установить детектор речи**. The default pause is 500 ms. Esc discards pending phrases and leaves previously inserted text in place.

Audio stays in memory. Transcript history is stored in `~/Library/Application Support/S2T/history.sqlite`. S2T uses the clipboard to paste. Downloads and weekly model update checks require network access. Model upgrades are manual and retain one rollback copy.

## Build from source

Install Xcode with Swift 6 and [Rust with Cargo](https://rustup.rs/).

```bash
git clone https://github.com/BeNDYGo/S2T.git
cd S2T
./build.sh
open dist/S2T.app
```

Run `./create-dmg.sh` after building to generate the DMG and ZIP in `dist/`.

See [dependencies and licenses](../README.md#зависимости).
