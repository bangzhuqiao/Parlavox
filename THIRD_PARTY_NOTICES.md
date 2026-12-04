# Third-Party Notices

Parlavox incorporates the following open-source components and pre-trained models.
Each is used in accordance with its respective license.

---

## WhisperKit & SpeakerKit

- **Source**: https://github.com/argmaxinc/WhisperKit
- **Copyright**: Copyright (c) 2024 argmax, inc.
- **License**: MIT License

```
MIT License

Copyright (c) 2024 argmax, inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## Whisper (openai_whisper-tiny, bundled model weights)

The Whisper tiny model weights bundled in this application are derived from
OpenAI's Whisper model, converted to CoreML format by argmax, inc. via WhisperKit.

- **Original model**: https://github.com/openai/whisper
- **CoreML conversion**: https://github.com/argmaxinc/WhisperKit
- **Copyright**: Copyright (c) 2022 OpenAI
- **License**: MIT License

```
MIT License

Copyright (c) 2022 OpenAI

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## swift-transformers

- **Source**: https://github.com/huggingface/swift-transformers
- **Copyright**: Copyright (c) 2023 Hugging Face
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## swift-argument-parser

- **Source**: https://github.com/apple/swift-argument-parser
- **Copyright**: Copyright (c) 2020 Apple Inc. and the Swift project authors
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## swift-collections

- **Source**: https://github.com/apple/swift-collections
- **Copyright**: Copyright (c) 2021 Apple Inc. and the Swift project authors
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## swift-crypto

- **Source**: https://github.com/apple/swift-crypto
- **Copyright**: Copyright (c) 2019 Apple Inc. and the Swift project authors
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## swift-asn1

- **Source**: https://github.com/apple/swift-asn1
- **Copyright**: Copyright (c) 2022 Apple Inc. and the Swift project authors
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## swift-jinja

- **Source**: https://github.com/johnmai-dev/Jinja
- **Copyright**: Copyright (c) 2024 John Mai
- **License**: Apache License 2.0 — https://www.apache.org/licenses/LICENSE-2.0

---

## yyjson

- **Source**: https://github.com/ibireme/yyjson
- **Copyright**: Copyright (c) 2020 YaoYuan
- **License**: MIT License — https://github.com/ibireme/yyjson/blob/master/LICENSE

---

## Apple System Frameworks

Parlavox uses the following Apple system frameworks under the macOS SDK license:
AVFoundation, CoreML, Speech (SFSpeechRecognizer), AppKit, SwiftUI, CoreAudio.
These are not redistributed and are subject to Apple's standard SDK terms.

---

## Runtime Dependencies (not bundled)

The following are **not bundled** with Parlavox and must be installed separately
by the user. Their licenses apply only to those installations:

| Component | Purpose | License | URL |
|-----------|---------|---------|-----|
| Ollama | Local LLM inference (translation & summaries) | MIT | https://github.com/ollama/ollama |
| pyannote.audio | Optional Python-based speaker diarization | MIT | https://github.com/pyannote/pyannote-audio |
