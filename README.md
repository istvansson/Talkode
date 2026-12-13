# Talkode

Local-first dictation for developers on macOS and iOS. Speak in Hungarian, English or a mix of both, and Talkode turns it into clean text, an e-mail, a commit message or code. Speech recognition and text processing run on the device with whisper.cpp and llama.cpp.

> Status: personal project, not on the App Store.

## How it works
1. **Record.** The Mac menu bar app listens on a global hotkey (default ⌃⌥D, push-to-talk or toggle). Silence detection stops the recording automatically.
2. **Transcribe.** whisper.cpp converts speech to text (Large v3 Turbo on the Mac, Small on the iPhone). A custom developer vocabulary is passed as the initial prompt, and a small model shows a live preview in a HUD.
3. **Rewrite.** A local LLM (Qwen2.5-Coder, quantized GGUF via llama.cpp) post-processes the text according to the dictation mode.
4. **Insert.** The result is typed into the active app: streamed token by token for text, pasted in one piece for code (so the editor's auto-indent stays intact).

## Dictation modes
| Mode | Output |
|---|---|
| Auto | Code mode in IDEs and terminals (Xcode, VS Code, RustRover, Terminal…), clean text everywhere else |
| Code | Generates new code, or refactors the selected code from a spoken request |
| Plain text | Grammar and punctuation fixed, same language |
| E-mail | Polite e-mail body in short paragraphs |
| Commit | Conventional Commits message in English |

## iPhone and keyboard
- The iOS app dictates fully on the device.
- The keyboard extension sends the audio to the Mac over Multipeer Connectivity (local network, encrypted), where the larger models do the work.
- Optional cloud fallback with the user's own OpenAI API key. Names and other personal data are masked before the text step, but the raw audio is sent for transcription, so the app says this clearly. Without a key, everything stays local.

## Privacy
Everything runs locally by default. Models are downloaded from Hugging Face on first use. The dictation history (last 50 entries) is stored on the device and can be turned off.

## Tech
Swift · SwiftUI · AppKit (menu bar, HUD) · whisper.cpp and llama.cpp (xcframeworks, Metal) · Multipeer Connectivity · Carbon hotkeys · CGEvent text insertion · Keychain · App Groups

## Project structure
| Folder | Contents |
|---|---|
| `macOS/` | Menu bar app, hotkeys, HUD, text insertion, Mac-side Multipeer server |
| `iOS/` | iPhone app and on-device dictation |
| `Keyboard/` | Keyboard extension, Multipeer client, cloud fallback |
| `Shared/` | Audio recording, model catalog and downloads, prompts, settings, history |
| `SharedInference/` | Swift wrappers around whisper.cpp and llama.cpp |

## Building
Open `Talkode.xcodeproj` in Xcode and choose the macOS app, the iOS app or the keyboard scheme. Set your own development team and App Group identifier (currently `group.com.istvan.Talkode`). The speech and language models are downloaded from inside the app.
