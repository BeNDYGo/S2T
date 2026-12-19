# S2T · Offline dictation for macOS with Telegram TinyASR

[Русский](../README.md)

Press **Option Shift D** to dictate into the focused text field. Press it again to finish. Speech recognition runs locally on your Mac using [Telegram’s TinyASR models](https://huggingface.co/TelegramMessenger/TinyASR). Choose whole-recording transcription or insert phrases as you pause. In pause mode, Silero VAD detects speech boundaries while recording continues.

![S2T transcript editor with fictional notes](images/history.png)

## Build and run

Tested on Apple Silicon. Requires macOS 14 or later, Xcode with Swift 6, and Rust with Cargo. The interface and spoken punctuation commands are in Russian.

```bash
git clone https://github.com/BeNDYGo/S2T.git
cd S2T
./build.sh
open dist/S2T.app
```

Run `./create-dmg.sh` after building to generate a DMG, ZIP and SHA-256 checksums in `dist/`.

Open the waveform menu and download a Telegram TinyASR language pack. Grant microphone access to record and Accessibility access to paste. Without Accessibility access, the transcript is copied to the clipboard when dictation ends.

For pause mode, install [uv](https://docs.astral.sh/uv/getting-started/installation/) and select **По паузам → Установить детектор речи**. The default pause is 500 ms. Esc discards pending phrases and leaves previously inserted text in place.

Audio stays in memory. Transcript history is stored in `~/Library/Application Support/S2T/history.sqlite`. S2T uses the clipboard to paste. Downloads and weekly model update checks require network access. Model upgrades are manual and retain one rollback copy.

See [dependencies and licenses](../README.md#зависимости).
