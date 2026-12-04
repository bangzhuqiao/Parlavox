# Parlavox

**Parlavox** (会议同译助手) is a macOS native app for real-time bilingual meeting transcription, speaker diarization, and AI-powered meeting notes — running entirely on-device with no data leaving your machine.

## Features

- **Real-time ASR** — WhisperKit (tiny built-in → small auto-upgrade → turbo manual) + SFSpeechRecognizer fallback
- **Live translation** — Ollama local LLM (qwen3:4b recommended), EN↔ZH
- **Speaker diarization** — SpeakerKit (CoreML, post-meeting), speaker labels auto-backfilled into transcript
- **Meeting library** — Every session saved as a self-contained bundle (transcript / notes / summary / audio)
- **AI summaries** — 5 types (briefing, structured, minutes, deep analysis, sales recap) via local Ollama
- **Offline correction** — Re-transcribe with a larger Whisper model + re-run diarization on saved audio
- **Floating subtitle panel** — Always-on-top overlay for live meetings
- **Export** — Markdown, SRT, CSV, full ZIP bundle

## Requirements

- macOS 15.0+
- Apple Silicon (M1 or later) recommended
- [Ollama](https://ollama.com) for translation and AI summaries (optional)

## Build

```bash
git clone https://github.com/bangzhuqiao/Parlavox.git
cd Parlavox
make app          # build + package Parlavox.app
open build/app/Parlavox.app
```

Requires Xcode Command Line Tools (`xcode-select --install`).

## Permissions

Grant **Microphone** and **Speech Recognition** in System Settings → Privacy & Security after first launch.

---

## 📄 License & Copyright

Copyright © 2026 **Winson Qiao**

This program is free software: you can redistribute it and/or modify it under the terms of the **GNU General Public License v3.0** as published by the Free Software Foundation. See [LICENSE](./LICENSE) for the full text.

- **You may**: use, copy, study, modify, and distribute this software and its source code, including for commercial purposes.
- **You must**:
  1. Retain the original copyright and license notices in all copies or derivative works.
  2. **Any derivative software that modifies, extends, or incorporates this code must be released under the same GPL-3.0 license with full source code available** (closed-source distribution or commercial re-packaging is not permitted).

---

## ⚠️ Disclaimer

This software is provided **AS IS**, without warranty of any kind, express or implied, including but not limited to the warranties of merchantability, fitness for a particular purpose, and non-infringement.

In no event shall the author or copyright holder be liable for any claim, damages, or other liability — including but not limited to data loss, business interruption, or device failure — arising from the use of or inability to use this software.

Third-party models, frameworks, and libraries integrated in this project (including but not limited to WhisperKit, SpeakerKit, CoreML, and Ollama) are the property of their respective owners and are subject to their own licenses. See [THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md) for full attribution.
