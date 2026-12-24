# Aside

**Ask a private question in the middle of a call, and get the answer from what has already been said.**

Aside is a native Mac app for Apple silicon. It listens to both sides of a Zoom, Google Meet, FaceTime or relayed iPhone call, transcribes them on the Mac, and lets you type a question to Claude without interrupting anyone. When the call ends it writes the notes.

> **Status: first draft, not yet built or run on a Mac.** The code was written in an environment with no Swift compiler and no audio hardware. Expect compile errors on the first build and plan a short fixing session. See [What is untested](#what-is-untested).

## What it does

| | |
|---|---|
| **Ask on the fly** | Type a question such as "what number did they quote for year two?" and get a one to three sentence answer, streamed as it is written. |
| **One-tap prompts** | "What did I miss in the last two minutes?", "What was I just asked?", "Action items so far?" |
| **Live transcript** | Two labeled streams: **Me** (your microphone) and **Them** (everything the Mac plays). |
| **Notes** | Summary, decisions, action items, open questions, names and numbers. Written when you press Stop, or on demand during the call. |
| **Saved as text** | Notes, your private questions and the transcript go to one Markdown file in `Documents/Aside`. Audio is never stored. |

## How it works

```mermaid
flowchart LR
    Mic[Your microphone] --> STT1[Apple SpeechAnalyzer<br/>on device]
    Sys[Mac audio output<br/>Core Audio tap] --> STT2[Apple SpeechAnalyzer<br/>on device]
    STT1 -->|Me| T[Running transcript<br/>in memory]
    STT2 -->|Them| T
    You[Your typed question] --> C
    T --> C[Claude API]
    C --> A[Short answer in the Aside window]
    T --> N[Notes at end of call]
```

- **No bot joins the call.** The other side is captured from the Mac's own audio output with a Core Audio tap, so it works with any calling app.
- **Speech-to-text runs on the Mac.** Audio never leaves the machine. Apple's speech model downloads once on first use.
- **Only text goes to Claude**, and only when you ask a question or notes are written.

## Requirements

- A Mac with Apple silicon running macOS 26 or later
- Apple's developer tools (free, installed in step 1)
- A Claude API key from [platform.claude.com](https://platform.claude.com) (pay as you go; this is separate from a claude.ai subscription)

## Setup

The step-by-step version, with the GitHub and API key steps and a troubleshooting table, is in [SETUP.md](SETUP.md). The short version:

1. Open **Terminal** and install Apple's developer tools. Skip this if Xcode is already installed.
   ```bash
   xcode-select --install
   ```
2. Download this repository and build the app.
   ```bash
   git clone https://github.com/SupremeElementary/aside-call-assistant.git
   cd aside-call-assistant
   ./build.sh
   ```
   The app opens when the build finishes. It lives at `build/Aside.app`; drag it to Applications if you want to keep it there.
3. Paste your Claude API key into the Settings sheet that appears. It is stored in the Mac's Keychain, never in a file.
4. Press **Start listening**. macOS asks for two permissions the first time: **Microphone** and **System Audio Recording**. Allow both.

## Using it on a call

1. Join the call as usual. **Wear headphones.** On speakers, the microphone also hears the other side and their words show up twice.
2. Press **Start listening** and say that the call is being transcribed (see [Consent](#consent)).
3. Type questions in the box at the bottom. The window stays above the call window while the pin is on.
4. Press **Stop**. Notes are written and everything is saved to `Documents/Aside`.

If you share your entire screen, the other side can see the Aside window. Share a single window instead.

## What works with phone calls

| Call type | Works? | How |
|---|---|---|
| Zoom, Google Meet, Teams, FaceTime on the Mac | Yes | Both sides are captured directly. |
| iPhone call answered **on the Mac** (iPhone call relay through FaceTime) | Expected to work, not yet tested | The call audio plays through the Mac, so the tap should pick it up. |
| Call taken on the iPhone itself | Your side plus speakerphone only | iOS gives other apps no access to call audio. Put the phone on speaker next to the Mac and everything lands in the **Me** stream. |

## Consent

California (Penal Code 632) and about a dozen other states require every party's consent to record a confidential call, and whether live transcription counts as recording is being litigated now (suits against Otter and Granola are pending). The app is built around that: it stores no audio, keeps the transcript on your Mac, and step 2 above is to say at the start that the call is being transcribed.

## Models and cost

The default is **Claude Opus 5.6** at low effort, which keeps answers quick. Settings also offers Sonnet 5.6 and Haiku 5.5; pick Haiku if answers feel slow. Each question sends the transcript so far, so a question an hour into a call costs roughly 5 cents on Opus and a fraction of a cent on Haiku. Opus 5.6 requires the API organization's default 30-day data retention.

## What is untested

Nothing here has run on a real Mac yet. In rough order of risk:

1. **Two transcribers at once.** Apple limits simultaneous speech analyses per device. If the second one fails with "insufficient resources", the fix is to mix both streams into one transcriber and lose the Me/Them labels, or to enable `ignoresResourceLimits`.
2. **The Core Audio tap.** Written from Apple's documented steps; the permission prompt, format handling and device switching mid-call (for example connecting AirPods) all need a live check.
3. **Compile errors.** Apple's speech API is new and a few signatures may differ from what is written here.
4. **Relayed iPhone calls.**

## Project layout

```
Sources/Aside/
  AsideApp.swift            App entry point
  ContentView.swift         Window: Ask, Transcript, Notes tabs and Settings
  CallSession.swift         One call: transcript, questions, notes, saving
  LiveTranscriber.swift     On-device speech-to-text for one audio stream
  MicCapture.swift          Your side (microphone)
  SystemAudioCapture.swift  Their side (Core Audio tap on the Mac's output)
  ClaudeClient.swift        Streaming requests to the Claude API
  Keychain.swift            API key storage
Support/Info.plist          App metadata and permission prompts
SETUP.md                    Step-by-step setup guide
build.sh                    Builds build/Aside.app
```

## Next

- Global hotkey to jump to the question box from any app
- Cache the transcript between questions to cut cost and delay on long calls
- Prep mode: load a brief (who is on the call, your goals) so answers use it
- Searchable history across past calls
