# LocalFlow

A local clone of Wispr Flow for macOS. Hold **fn** in any app, speak, and let go: your words are pasted where the cursor is. Transcription uses **NVIDIA Parakeet TDT 0.6B** on the Apple Neural Engine. Audio never leaves your Mac.

## Run it

```bash
cd ~/Documents/LocalFlow
./run.sh
```

`run.sh` does four things:
- builds a release binary with SwiftPM;
- bundles it as `LocalFlow.app`;
- signs it with a local certificate;
- installs it to `~/Applications/LocalFlow.app` and launches it.

After the first build, you can also open **LocalFlow** from Spotlight or Launchpad.

The first launch downloads the Parakeet model (about 460 MB) from Hugging Face into `~/Library/Application Support/FluidAudio/Models/`. Once it is cached, loading takes about 0.2 s.

### Requirements

| Requirement | Notes |
| --- | --- |
| Apple Silicon Mac | Developed on an M4 MacBook Air |
| macOS 15 or later | |
| Xcode Command Line Tools (Swift 6.2 or later) | Full Xcode is not needed |

### One-time permissions

| Permission | Why | How |
| --- | --- | --- |
| Microphone | Record while you dictate | macOS asks on first launch. Click **Allow**. |
| Accessibility | Detect the global **fn** key and paste into other apps | Click **Enable Accessibility** in the hub, or go to System Settings ▸ Privacy & Security ▸ Accessibility and turn on **LocalFlow**. |
| Keyboard (recommended) | Stop fn from opening the emoji picker or macOS dictation | System Settings ▸ Keyboard ▸ "Press 🌐 key to" → **Do Nothing** |

Without Accessibility, recording from the flow bar or the hub still works. The text is copied to the clipboard and the flow bar tells you so.

The app is signed with a self-signed identity, "LocalFlow Local Signing". `scripts/setup-signing.sh` creates it in its own keychain, `localflow-signing.keychain-db`, with the password `localflow`. Because the signature stays the same between builds, macOS keeps your permissions after you rebuild.

## Using it

| Action | Result |
| --- | --- |
| Hold **fn**, speak, release | Push-to-talk. The text is pasted into the frontmost app. |
| Double-tap **fn** | Hands-free recording. Tap fn again or click ■ on the flow bar to finish. |
| **Esc** or ✕ on the flow bar | Cancel and discard the recording |
| Click the idle flow bar | Start hands-free dictation |
| Hub ▸ **Start dictating** | Dictate straight into history (no paste) |
| Hub ▸ History | Search, copy, edit or delete transcripts |
| Hub ▸ Dictionary | Word replacements applied to every transcript (spoken → written) |
| Hub ▸ Settings | Hotkey (fn, right ⌥, right ⌘ or right ⌃), microphone, model (v2 English / v3 multilingual), auto-paste, clipboard restore, sounds, idle flow bar, permissions, clear history |
| Menu bar icon | Start/stop dictation, paste or copy the last transcript, open the hub, quit |

Closing the hub window does not quit the app; it keeps running in the menu bar and the flow bar. Click the Dock icon to bring the hub back.

## Architecture

```mermaid
flowchart LR
  subgraph LocalFlow.app (one process)
    UI[LocalFlow target<br/>AppKit + SwiftUI<br/>hub · flow bar · menu bar] -- facade calls --> E[FlowEngine target<br/>@MainActor FlowEngine]
    E -- "@Published state<br/>(Combine)" --> UI
    E --> H[HotkeyMonitor<br/>NSEvent flagsChanged]
    E --> A[AudioCapture<br/>AVAudioEngine → 16 kHz mono]
    E --> T[ParakeetTranscriber<br/>FluidAudio AsrManager]
    E --> O[TextInserter<br/>pasteboard + ⌘V CGEvent]
    E --> P[Persistence<br/>settings.json · history.json]
    T --> ANE[(CoreML on the<br/>Apple Neural Engine)]
  end
```

- **One native process, two SwiftPM targets.** The frontend talks to the backend with in-process method calls and Combine `@Published` state. There is no server, socket or serialization, so nothing listens on the network.
  - The contract between the two targets is in `Sources/FlowEngine/Contract.swift` (value types) and the public API of `Sources/FlowEngine/FlowEngine.swift`.
- **Speech-to-text.** [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.7 runs the CoreML conversions of `nvidia/parakeet-tdt-0.6b-v2` (English, the default) and `-v3` (25 European languages) on the Neural Engine.
  - The model is loaded once, warmed up on one second of silence, and kept resident.
  - Each utterance gets a fresh decoder state. FluidAudio splits long audio into windows internally.
- **Audio.** An AVAudioEngine input tap captures in the hardware format.
  - One reused `AVAudioConverter` turns each buffer into 16 kHz mono Float32, appended to a buffer reserved for 60 s. Nothing is written to disk.
  - The engine stops as soon as recording ends, so the orange mic indicator only shows while you dictate.
  - The UI waveform updates at 30 Hz, only while recording, through a separate `AudioLevelMeter` object. This redraws only the flow bar, never the hub.
- **Output.** The text is post-processed (trimming and dictionary replacements) and then pasted:
  1. The clipboard is snapshotted.
  2. The text is written to the clipboard and a ⌘V keystroke is sent.
  3. The original clipboard is restored about 0.4 s later, but only if nothing else has changed it in the meantime.
- **Recovery.** The app recovers on its own from these cases:
  - **Errors.** "Microphone unavailable", "Microphone access denied", "Model unavailable" and "Transcription failed" show in the flow bar, and the app returns to idle after 2.5 s.
  - **Audio device changes.** Unplugging a device or a Bluetooth profile switch rebuilds the audio engine. If this happens during a recording, the app transcribes what it had captured so far.
  - **Model loading.** A recording made while the model is still loading waits for it. A failed model load can be retried from the sidebar.

| Path | Contents |
| --- | --- |
| `Sources/FlowEngine/` | Backend: engine facade, audio capture, Parakeet wrapper, hotkey, text insertion, persistence, devices |
| `Sources/LocalFlow/` | Frontend: app lifecycle, flow bar panel, hub (Home, Dictionary, Settings), menu bar, theme, QA hooks |
| `scripts/build-app.sh` | Build, bundle, sign and install |
| `scripts/setup-signing.sh` | Create the stable local code-signing identity (idempotent) |
| `scripts/qa.swift` | Drive a QA-mode instance (see below) |
| `~/Library/Application Support/LocalFlow/` | `settings.json`, `history.json` |

## Verification and command-line tools

```bash
B=~/Applications/LocalFlow.app/Contents/MacOS/LocalFlow
$B --transcribe-file speech.wav [--model v2|v3]   # transcribe a file through the real pipeline
$B --mic-test 8 [--model v2|v3]                   # record 8 s from the default mic and transcribe it
LOCALFLOW_QA=1 $B                                  # GUI with QA hooks: state log on stdout
swift scripts/qa.swift toggle-history              # other commands: stop, cancel, start-ptt,
                                                   # page:settings, snapshot:name, model:v3, dict:a=b, stats
```

## Test results (M4 MacBook Air, 16 GB, macOS 26.6)

All of these were run on this Mac. Speech was produced by macOS `say` through the laptop speakers and picked up by the built-in microphone. Background speech in the room was also picked up.

| Test | Result |
| --- | --- |
| Model download + first compile (v2 / v3) | 99 s / 117 s, one time only |
| Cached model load at app launch | 0.2–0.3 s; launch to model ready: **0.58 s** |
| Inference, 6.4 s clip (file) | 60–80 ms |
| Mic → transcript, 7.3 s dictation, measured in the app | 104 ms inference; **187 ms** from stop to text |
| 46.7 s dictation | 238 ms inference, 275 ms from stop to text |
| Accuracy (file input) | Word-for-word, including "Thursday at 3.30" |
| Accuracy (speaker → mic, noisy room) | Correct on short dictations; 2 word errors in 120 words on the long one |
| Push-to-talk without Accessibility | Transcript landed on the clipboard with the notice "Copied to clipboard — enable Accessibility to auto-paste" |
| 5 back-to-back sessions | All transcribed correctly, no leaks (RSS 164 → 176 MB) |
| Cancel / recording under 0.3 s | Discarded, back to idle, no history entry |
| Dictionary "sarah" → "Sara Khan" | "Please forward this to Sara Khan before lunch." |
| Switching model to v3 and back during use | The pending recording was transcribed after the switch; v3 memory was released (596 → 202 MB) |
| History and settings persistence | Survived an app restart |
| Idle resources | 0.0 % CPU, about 175 MB RSS (model weights mapped) |
| Network | 0 sockets open in the running app (`lsof -i`); the only network use is the one-time model download |

## Known limitations

- I could not test the **fn hotkey and auto-paste into other apps** from my automated session. My terminal has no Accessibility or event-posting rights, so it could not press fn or grant LocalFlow Accessibility. Those code paths compile and the clipboard fallback was verified, but they need the one-time Accessibility grant above.
- Transcription runs in a single batch when you stop recording. There is no live partial text, which matches Wispr Flow. With the measured speed, latency stays under about 0.3 s even for long dictations.
- Each model compiles for the Neural Engine once per app identity. For v3 inside the app this took about 15 s the first time; it shows as "Loading model…".
- The English model (v2) is the default. v3 covers 25 European languages. Neither covers Urdu or Hindi.
- Wispr Flow's cloud features are not included: AI rewriting, tone "Styles", accounts and sync.
