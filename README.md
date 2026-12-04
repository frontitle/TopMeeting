# TopMeeting

[简体中文](README.zh-CN.md) · [Windows download](https://github.com/frontitle/TopMeeting/releases/tag/windows-v0.16.0-preview.1) · [Contributing](CONTRIBUTING.md)

TopMeeting is a local-first meeting assistant for macOS and Windows with **real-time speech-to-text and offline speaker diarization**. Put one microphone on the table and follow a conversation as an editable, speaker-attributed transcript.

- **Name a voice as you go.** On-device speaker embeddings group turns before anyone enrolls. Name an anonymous speaker, reuse a known identity, or merge a mistaken split. The voice profiles stay on your device.
- **Read both sides of an interruption.** After recording, a local second pass separates overlapping voices. When it recovers distinct words, each voice gets a row at the original point in the transcript. Play either track to check its words or speaker. Unclear passages stay available for review. On macOS this uses an installed speech asset and requires macOS 26 or later.
- **Choose what leaves the device.** Local transcription works without a paid transcription API. Connect your own OpenClaw or compatible LLM for summaries, or bind a document workspace to create a meeting link when recording starts.

| | macOS | Windows x64 |
|---|---|---|
| Live captions | Apple Speech, with continuous transcription on supported macOS 26+ devices | Local Chinese/English streaming model |
| Speakers | Automatic discovery, naming, identity merging and overlap detection | Shared local speaker engine, editable paragraph participants |
| Listening window | Two rows show the current speaker, elapsed time and live caption. Pause, resume, end or open the meeting directly | Same controls in a floating desktop window |
| Meeting documents | Start-of-meeting document links. Feishu also supports transcript, recording and final board delivery | Start-of-meeting document links |
| Interface | Simplified Chinese and English | Simplified Chinese |

**Record a meeting.** Click the TopMeeting card at the top of the sidebar to start recording. To add to an earlier meeting, open it in the sidebar and click **Resume meeting** beside its title. New audio and transcript timestamps continue from the previous recording. Live captions and recording controls appear inside the meeting window. Switching apps or minimizing the meeting moves them to a compact floating bar. Open the transcript and click the name beside a finished paragraph to identify the speaker or choose someone you already know. On Windows, the first recording checks the speech models before asking for microphone access. Download approximately 220 MB once for offline transcription, or choose audio-only recording.

**Connect a document account.** Under Settings → Extensions, choose a single destination (Feishu, DingTalk, Tencent Docs, Google Docs or Notion), bind your account and enable automatic creation. Recording starts a document for that meeting. Open it from the meeting workspace. An uncertain creation result stays available for manual reconciliation so that restarting a meeting does not duplicate documents.

**Review a passage.** After recording, click a transcript timestamp to hear that passage in the original audio. On Windows, older resumed recordings without a saved time offset are available in the recording selector.

**Find a meeting or a person.** Open Meeting history to search past meetings, group them by project or rename them. Choose **… → Delete meeting** beside a meeting’s title to move it to Recently Deleted with its transcript and recordings. To restore it, open **Meeting history → Recently Deleted**. Open People to find someone’s meetings, favorite regular attendees, or merge duplicate identities. People with the same name stay separate until you explicitly merge them.

**Read AI notes.** Pick a recent meeting in the sidebar and switch between its notes and transcript in the same reading area. Click a linked timestamp in the notes to find the original passage and speaker. Notes follow your agent’s own format. You can request them during the meeting, and ending a recording triggers a final summary. Identical requests reuse saved notes.

Desktop updates are available starting with 0.15.0. On macOS use **TopMeeting → Check for Updates**. On Windows use the setup installer, then **Settings → Software update**. See the [OTA and release guide](docs/UPDATES.md).

## Install and build

The Windows prerelease includes an unsigned per-user installer and a ZIP. Windows may display an unknown-publisher prompt. See the [Windows guide](apps/windows/README.md) for installation, model setup and document permissions.

The macOS development target is macOS 15 or later. Build using Swift 6 and a macOS 26+ SDK. Build prerequisites include uv, Python 3.13 for the voice setup script, and npm for Feishu CLI. Packaging also verifies the pinned 228 MB MossFormer2 separation model. Packaging downloads a relocatable CPython and a checksum-pinned official Node.js binary for the build Mac’s architecture.

```sh
swift build -c release
./scripts/setup-voice.sh
./scripts/setup-feishu.sh
./scripts/build-app.sh
```

The ad-hoc signed development application is written to `dist/TopMeeting.app`. The bundle includes the Python standard library, voice wheels and Node.js. End users do not need Homebrew, Python or Node.js. The build checks native library paths before signing.

## Data and integrations

Meeting files, source recordings and voice profiles stay on the device. Generating notes sends meeting text to the selected model provider. Automatic document creation sends the meeting title to the selected account. macOS Feishu delivery can send content and original recordings when enabled. See [Security](SECURITY.md) for storage and disclosure details.

On macOS, TopMeeting captures 16-bit audio at the microphone’s sample rate and channel count. After each recording ends, the app compresses it locally with Apple Lossless and verifies the decoded samples before replacing the file. To reduce an older meeting’s storage, open its **…** menu and choose **Compress recordings…**. This converts older floating-point audio to 16-bit. Windows records directly to WebM/Opus.

Meeting saves retain the previous valid snapshot. If the primary file is unreadable, recovery preserves the damaged copy before restoring a valid backup. An unreadable library with no usable backup requires manual recovery.

## Project layout

| Path | Responsibility |
|---|---|
| `Sources/TopMeeting` | Native macOS capture, speech, meeting library and workspace |
| `apps/windows` | Electron desktop host, local audio capture, speech worker and packaging |
| `voice_engine` | Shared speaker identification and overlap detection |
| `packages/documents` | Provider APIs, OAuth handling and macOS document bridge |
| `packages/core` | Portable search, transcript changes and evidence-checked summary operations |
| `Tests`, `scripts`, `.github/workflows` | Regression tests, build tools and release checks |

[Architecture](docs/ARCHITECTURE.md), [roadmap](docs/ROADMAP.md), [testing and contribution instructions](CONTRIBUTING.md) and [third-party notices](THIRD_PARTY_NOTICES.md) describe the implementation and its limits. Voice attribution can be uncertain, especially during overlapping or distant speech. The project currently provides macOS and Windows clients.
