# Licences

Hornero's own code, the bird and the pill design are under the MIT licence: see `LICENSE` (Copyright (c) 2026 The Hornero authors). The parts below keep their own licences. All of them are free and open source; nothing needs an account or a purchase.

## Inside Hornero.app

| Part | What it does | Version / file | Source | Licence |
|---|---|---|---|---|
| whisper.cpp | Runs the speech model on the Mac's GPU (Metal) | b5907 (= v1.9.6), `whisper-b5907-xcframework.zip`, macOS slice only, SHA-256 `2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c` | github.com/ggml-org/whisper.cpp releases | MIT, Copyright (c) 2023-2026 The ggml authors (full text: `vendor/whisper.cpp-LICENSE`) |
| Whisper large-v3-turbo, q5_0 | The speech model itself | `ggml-large-v3-turbo-q5_0.bin`, 547 MB, SHA-256 `394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2` | huggingface.co/ggerganov/whisper.cpp (converted from openai/whisper-large-v3-turbo) | MIT, Copyright (c) 2022 OpenAI (model weights released under MIT) |
| Inter | Text font in the pill | Inter variable (`Resources/fonts/Inter.ttf`) | github.com/rsms/inter | SIL Open Font License 1.1, Copyright 2016 The Inter Project Authors |
| Fraunces | The "+N words" number | Fraunces variable (`Resources/fonts/Fraunces.ttf`) | github.com/undercasetype/Fraunces | SIL Open Font License 1.1, Copyright 2020 The Fraunces Project Authors |
| Hornero app code, bird sprite, pill design | Everything else | this repository | | MIT, see `LICENSE` |

Apple frameworks (AppKit, SwiftUI, AVFoundation, Speech, CoreAudio, ServiceManagement) are part of macOS.

## SIL Open Font License 1.1 (Inter, Fraunces), short form

The fonts may be used, bundled and redistributed with software, free of charge. They may not be sold on their own. Modified versions may not use the reserved font names. The full licence text is at https://openfontlicense.org and is embedded in each font file's name table.

## MIT licence (whisper.cpp, Whisper model, Hornero)

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
