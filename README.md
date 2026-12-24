# Aside

**A second set of ears on every call. It answers your private questions with proof, and it catches contradictions while the call is still live.**

Aside is a native Mac app for Apple silicon. It listens to both sides of a Zoom, Google Meet, Teams, FaceTime or relayed iPhone call, transcribes them on the Mac, and uses Claude for three things:

1. **Ask.** Type a question instead of interrupting. The answer streams back in a few seconds, and under it are the exact lines it rests on. Click one to jump to that moment in the transcript.
2. **Ledger.** Every number, date, commitment, ask and decision is recorded as it is said, each tied to its line and speaker. When something contradicts an earlier line, a previous call with the same people, or your own prep brief, a banner tells you while you can still ask about it.
3. **Notes.** Summary, decisions and action items when you press Stop, saved with the ledger and transcript as one Markdown file.

> **Status.** The call logic (questions, receipts, ledger, memory, file export) is covered by 59 automated tests that pass. The Mac-only layer (window, audio capture, speech-to-text) has been syntax-checked and reviewed against Apple's documentation, but it has **not yet been compiled or run on a Mac**. Expect a short fixing session on the first build. See [What is verified](#what-is-verified).

## What a call looks like

```
 ┌───────────────────────────────────────────────────────────────┐
 │ ■ Stop    Listening                                   📌  ⚙   │
 ├───────────────────────────────────────────────────────────────┤
 │ ⚠ Conflict with earlier in this call            [Show line] ✕ │
 │ Before: ARR is $1.2M (line 14)                                │
 │ Now:    "around two million in ARR" (line 96)                 │
 ├───────────────────────────────────────────────────────────────┤
 │   Ask  │  Ledger (1!)  │  Transcript  │  Notes                │
 │                                                               │
 │ What did they commit to on timing?                            │
 │ A signed term sheet by March 3, and the data room link        │
 │ by Friday.                                                    │
 │  ❝ L41 Them: we can have a signed term sheet by…    line 41   │
 │  ❝ L58 Them: I'll get you the data room link by…    line 58   │
 ├───────────────────────────────────────────────────────────────┤
 │ [What did I miss?] [What was I just asked?] [Commitments?]    │
 │ Ask privately…                                        [Ask]   │
 └───────────────────────────────────────────────────────────────┘
```

## What is different

| | |
|---|---|
| **Receipts, not just answers** | Answers use Claude's citation feature over a line-by-line transcript, so each quoted line is the model's actual source, returned by the API, and not a paraphrase. You can check an answer in one glance before you repeat it out loud. |
| **A ledger that argues back** | The app does not wait to be asked. It keeps the record of hard facts and interrupts only for a real contradiction: a different figure for the same metric, a different date for the same deadline. |
| **Memory across calls** | Name who the call is with and the ledger from earlier calls is loaded. You see what they owed you from last time before you start, and a figure that changed since the last call gets flagged. |
| **It knows what you know** | Point Aside at a folder of your own files: research, decks saved as PDF, and notes exported from Plaud, Granola, Otter or any other note-taker. Ask "what did my research say about machining capacity in Torrance?" mid-call and the answer cites the file and passage. |
| **Your brief is part of the call** | Paste what you know going in (their deck numbers, an email, your goals). Answers draw on it and the ledger checks what is said against it. |
| **Built for long calls** | The transcript is sent in sealed 40-line chunks that never change, so the API can cache what was already said. Follow-up questions within five minutes of each other reuse that cache, which cuts their cost and wait. |
| **No bot, no audio leaving the Mac** | The other side is captured from the Mac's own audio output. Speech-to-text runs on the device with Apple's model. Only text goes to Claude. No audio is ever stored. |

## How it works

```mermaid
flowchart LR
    Mic[Your microphone] --> STT1[Apple SpeechAnalyzer<br/>on device]
    Sys[Mac audio output<br/>Core Audio tap] --> STT2[Apple SpeechAnalyzer<br/>on device]
    STT1 -->|Me| T[Numbered transcript<br/>in memory]
    STT2 -->|Them| T
    B[Prep brief] --> E
    M[(Memory of<br/>earlier calls)] --> E
    T --> E[Call engine]
    E -->|your question + cited documents| A[Claude Opus 5.6<br/>answer with receipts]
    E -->|new lines every few seconds| L[Claude Haiku 5.5<br/>ledger + conflicts]
    E -->|on Stop| N[Notes]
    N --> F[Markdown file<br/>Documents/Aside]
    L --> M
```

## Requirements

- A Mac with Apple silicon running macOS 26 or later
- Apple's developer tools (free)
- A Claude API key from [platform.claude.com](https://platform.claude.com) (pay as you go; separate from a claude.ai subscription)

## Setup

The step-by-step version, with the GitHub and API key steps and a troubleshooting table, is in [SETUP.md](SETUP.md). The short version:

```bash
xcode-select --install          # once, if Xcode is not installed
git clone https://github.com/SupremeElementary/aside-call-assistant.git
cd aside-call-assistant
./build.sh                      # builds build/Aside.app and opens it
```

Paste your API key into the Settings sheet (it is stored in the Mac's Keychain), press **Start listening**, and allow **Microphone** and **System Audio Recording** when macOS asks.

## Using it on a call

1. Before the call, type who it is with and press **Add brief** if you have prep material. Both are optional.
2. Join the call as usual. **Wear headphones.** On speakers, the microphone also hears the other side and their words show up twice.
3. Press **Start listening** and say that the call is being transcribed (see [Consent](#consent)).
4. Ask questions in the box at the bottom. Watch for the orange conflict banner.
5. Press **Stop**. The ledger is finished, notes are written, and everything is saved to `Documents/Aside`.

If you share your entire screen, the other side can see the Aside window. Share a single window instead.

## Knowledge folder

Aside reads every supported file in `Documents/Aside/Knowledge` (or a folder you choose with **Change**) and sends them with each question as citable sources. Supported: `.md`, `.txt`, `.pdf`, `.docx`, `.rtf`, `.html`, `.srt`, `.vtt`, `.csv`, `.json`. Subfolders are included.

| Source | How to get it into the folder |
|---|---|
| Your own research and notes | Save or drag the files in. |
| **Plaud** | In the Plaud app, export a recording's summary or transcript as Markdown, TXT, DOCX or PDF and save it to the folder. Plaud exports one recording at a time. If a Claude project has the Plaud connector, ask Claude there to write the recordings you name into the folder instead. |
| Granola, Otter, Fireflies and others | Export or copy the note as a file and save it to the folder. |
| Past Aside calls | Already remembered per person through the **Call with** name. To make a call available in every conversation, copy its file from `Documents/Aside` into the folder. |

Rules the app follows:
- A file is sent whole or not at all. Total size is capped at about 800,000 characters (roughly 200,000 tokens). When the folder is larger, the most recently changed files are kept and the rest are named in the Knowledge line, so you always know what Claude can and cannot see.
- The files are cached by the API for an hour. On Opus, the first question of a call costs up to about $1.60 with a full folder, and later questions a few cents each.
- The ledger does not check against the knowledge folder, only against the call, earlier calls with the same people and your brief. Put a fact in the brief if you want contradictions to it flagged.
- You can ask questions before a call starts, to prepare from the same files.

A live connection to Plaud's or Granola's servers, with no export step, is not built. It depends on each service's sign-in, which could not be tested without an account.

## Phone calls

| Call type | Works? | How |
|---|---|---|
| Zoom, Google Meet, Teams, FaceTime on the Mac | Yes | Both sides are captured directly. |
| iPhone call answered **on the Mac** (iPhone call relay) | Expected to work, not yet tested | The call audio plays through the Mac, so the tap should pick it up. |
| Call taken on the iPhone itself | Speakerphone only | iOS gives other apps no access to call audio. Put the phone on speaker next to the Mac; everything lands in the **Me** stream. |

## Consent

California (Penal Code 632) and about a dozen other states require every party's consent to record a confidential call, and whether live transcription counts as recording is being litigated now (suits against Otter and Granola are pending). The app is built around that: it stores no audio, keeps the transcript on your Mac, and step 3 above is to say at the start that the call is being transcribed.

## Models and cost

| Job | Default model | Rough cost for a one-hour call |
|---|---|---|
| Answers and notes | Claude Opus 5.6, low effort | A few cents per question, about 15 cents for notes |
| Ledger | Claude Haiku 5.5 | Under 10 cents for the whole call |

Both are changeable in Settings. Pick Haiku for answers if they feel slow; pick Sonnet for the ledger if it misses conflicts. Opus 5.6 requires the API organization's default 30-day data retention.

## What is verified

**Tested here (59 tests, run with `swift test`, also on Linux):**
- Transcript lines are numbered, chunked and cached correctly, and sealed chunks stay byte-identical as the call grows.
- Every request to Claude has the documented shape: citations on every document, one cache mark in the right place, a strict JSON schema for the ledger, no parameters the current models reject.
- Citations from the API map back to the right transcript lines, the brief, or earlier calls; indexes that do not exist are rejected.
- The ledger drops entries pointing at lines it was not asked about, removes duplicates, takes the speaker from the transcript rather than from the model, and survives malformed or cut-off replies.
- Reference files are split into citable passages without losing a character, are never cut short, keep the same order between questions, and carry the one-hour cache mark ahead of the five-minute one.
- A full call from start to Stop, against a simulated Claude: answers stream, conflicts raise alerts, the file is written, and the next call with the same people starts with the memory.
- The tests were checked by breaking the code on purpose and confirming they fail.

**Not yet verified, in order of risk:**
1. **Nothing has run against the real Claude API.** Request shapes follow the current documentation, but no key was available in the build environment. How well the ledger model spots real contradictions is unmeasured.
2. **The Mac layer has never been compiled.** It passes a syntax check and matches Apple's documented signatures, but type errors are likely on the first build.
3. **Two transcribers at once.** Apple limits simultaneous speech analyses. If your own side fails to start, the app keeps going with the other side only and says so.
4. **The Core Audio tap** on a real machine: the permission prompt, and switching audio devices mid-call.
5. **Reading PDF and Word files** in the knowledge folder (uses Apple's readers; untested here).
6. **Relayed iPhone calls.**
7. **"Them" is one stream.** Several people on the other side are not told apart yet.

## Project layout

```
Sources/AsideCore/          Plain Swift, fully tested, no Apple-only frameworks
  CallEngine.swift            One call: transcript, questions, ledger, notes, finish
  TranscriptDocuments.swift   Transcript as cited, cacheable documents
  Ledger.swift                Entries, conflicts, validation, pacing
  Knowledge.swift             Reference files: size budget and passage splitting
  Requests.swift              Exact JSON for every Claude request
  StreamParser.swift          Streaming replies and citations
  MemoryStore.swift           Memory of earlier calls, per counterpart
  Exporter.swift              The saved Markdown file
  Prompts.swift               The three system prompts
Sources/Aside/              The Mac app
  ContentView.swift           Window: Ask, Ledger, Transcript, Notes, brief, settings
  CallSession.swift           Connects audio and speech to the engine
  LiveTranscriber.swift       On-device speech-to-text for one audio stream
  MicCapture.swift            Your side (microphone)
  SystemAudioCapture.swift    Their side (Core Audio tap on the Mac's output)
  KnowledgeLoader.swift       Reads the knowledge folder (text, PDF, Word)
  ClaudeTransport.swift       HTTPS streaming to the Claude API
  Keychain.swift              API key storage
Tests/AsideCoreTests/       59 tests
Support/Info.plist          App metadata and permission prompts
build.sh                    Builds build/Aside.app
SETUP.md                    Step-by-step setup guide
ACKNOWLEDGMENTS.md          Open-source projects this builds on
```

## Built on

The audio tap follows [AudioCap](https://github.com/insidegui/AudioCap) (BSD 2-Clause) and the live speech-to-text follows [swift-scribe](https://github.com/FluidInference/swift-scribe) (MIT). Details and license notices are in [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md).

## Next

- Tell apart the people on the other side (speaker diarization, for example with FluidAudio)
- Global hotkey to jump to the question box from any app
- Measure ledger accuracy on recorded calls and tune the prompt
- Direct connection to Plaud and Granola, with no export step
- Search across all past calls
