<p align="center">
  <img src="Resources/HoverIcon.png" width="96" alt="">
</p>

<h1 align="center">Hover</h1>

<p align="center">Control your Mac by voice or text.<br>
Hover uses Holo models to answer questions about your screen, click and type.</p>

<p align="center">
  <a href="https://github.com/hcompai/hover/releases/latest"><strong>Download Hover</strong></a> ·
  <a href="docs/usage.md">User guide</a> ·
  <a href="docs/development.md">Build from source</a>
</p>

## Get started

You need an **Apple Silicon Mac running macOS 14 or later** and an [H account](https://platform.hcompany.ai) with access to H Models, or [your own model server](docs/models.md#your-own-server).

1. **Install Hover.** Open [Hover.dmg](https://github.com/hcompai/hover/releases/latest/download/Hover.dmg) and drag Hover into Applications.
2. **Grant access.** Allow Accessibility, Screen Recording and Microphone during setup. Reopen the app when prompted.
3. **Choose where the model runs.** Choose **Sign in with H** in **Model** and continue with Google in your browser. Hover saves a dedicated key on your Mac. To use an existing key, choose **Advanced**. Or choose **Your own server**: with one on this Mac, nothing Hover sends leaves it.
4. **Choose how Hover hears you.** Connect ElevenLabs to talk in any of 15 languages, or download the voice model (483 MB, free, no account) to keep your audio on your Mac.

## Your first task

Open a web page, press **⌃H** and ask “What are the main points on this page?” Pause to send.
Press **⌃H** again to turn off the microphone. Click the orb to review the task.
It starts at the top of the screen; drag it anywhere if it covers something.

| Shortcut | Action |
| --- | --- |
| <kbd>⌃</kbd> <kbd>H</kbd> | Start or stop listening |
| <kbd>⌃</kbd> <kbd>⌘</kbd> <kbd>H</kbd> | Type a request |
| <kbd>⌘</kbd> <kbd>⇧</kbd> <kbd>.</kbd> or <kbd>Esc</kbd> twice | **Stop the task** |

Talk or type in English, French or [another language](docs/speech.md#languages), and change from one request to the next:
there is nothing to set. Hover also supports [background requests](docs/usage.md#working-in-the-background).

## Privacy and control

Hover acts on your desktop and sends requests and screenshots to the selected model.
With [your own model server on this Mac](docs/models.md#where-your-data-goes), nothing Hover sends leaves it: no H, no cloud voice, no automatic update check.
Keep sensitive windows out of view and supervise the task. Vault stores your keys in an encrypted file only your macOS user can read.
Setup offers [a voice model on your Mac](docs/speech.md#on-this-mac), which keeps your audio there, or
[ElevenLabs](docs/speech.md#connect-a-speech-account), which receives it.

<details>
<summary>Interruptions, click checks and replies</summary>

- **Taking over.** Move the pointer, scroll, click or type, and the task pauses at once. Two seconds after you let go, Hover
  looks at the screen again and goes on. What you say or type meanwhile corrects the task.
- **It asks first.** Before anything that cannot be undone or that reaches other people (send, delete, buy, publish, share, install,
  accept, call, account settings), Hover stops, says what it is about to do and waits for your yes, however long it takes, even
  if you asked for it. No countdown, no setting. See [what asks and what does not](docs/guardrails.md). Just before any click, Hover also
  checks that the target still looks as it did in Holo's screenshot; if something moved, Holo looks again instead of clicking.
- **Your bank, your passwords.** On a bank, tax or health record site, or in a password manager, Hover does nothing: it asks you to do the next
  steps and goes on by itself once you have left.
- **Orders and payments.** Hover never clicks a button that places an order or pays, nor presses return near one, until
  it has told you the total and asked, you have said yes and nothing else, and the screen still shows that total. You
  can ask something first ("how much is delivery?"): the order waits. One yes covers one order. This comes on top of
  the check above and has no setting.

- **Human checks.** A CAPTCHA, an “I'm not a robot” box or a “verify you are human” page is for you: Hover never clicks one.
  It asks you to pass it, shows “Waiting for you”, and goes on by itself once the page has moved on. It recognises these
  checks in English and in French.

- **Links.** A `hover://run?task=…` link never starts a task by itself: Hover shows everything the link wrote,
  says it does not come from you, and runs it only if you click Run.

- **Language.** Hover replies in the language of your request, whatever the language of the screen,
  and can draft or translate text in the language you ask for. What it says by itself during a task is in English or French.

</details>

## Reference

[Build and test](docs/development.md) · [Sites and apps tested](docs/sites.md) · [Speech options](docs/speech.md) · [Benchmarks](docs/development.md#benchmark) · [Models and your own server](docs/models.md)

<details>
<summary>Models and advanced settings</summary>

Hover runs on Holo 4, H's model for operating a computer, through the H Models API. There is nothing to choose: when the model
is busy or slow to answer, Hover switches to another version of Holo 4 by itself.
See [models and endpoints](docs/models.md) for the exact models or to use your own server.

## Configuration

Run these from Terminal, then relaunch Hover. Use `defaults delete io.holodive.agent KEY`
to reset a preference. See [Preferences.swift](Sources/DiveKit/Preferences.swift) for the full list.

| `defaults write io.holodive.agent …` | Default | Purpose |
|---|---|---|
| `baseURL URL` | H Models API | [Your own OpenAI-compatible server](docs/models.md#your-own-server) (or `HOLO_BASE_URL=` in `.env.holo`), as in the Vault: one model, no per-minute limit, no race, and no call to H |
| `model NAME` | `holo4-27b-hover` | The Holo 4 model asked first, or the name of a model on your own server |
| `endpoints -dict ID URL …` | none | A model's server, e.g. `my-model http://127.0.0.1:8000/v1` (or `HOLO_ENDPOINTS=id=url,…` in `.env.holo`); a self-hosted one gets one model, no per-minute limit, no race |
| `toolChoice auto\|required` | per server | Override the tool choice |
| `fallbackModel NAME` | `holo4-27b` | The Holo 4 model asked next, when `model` is at its rate limit or slow to answer |
| `thinking off\|auto\|task\|on` | `task` | Reasoning before a step. `task`: every step but the first, so the first action stays fast; a request to click something (“click Save”) reasons from the first. `auto`: only after a step that failed or changed nothing. With `auto` and `off`, a report that a check cannot confirm ends the task instead of going back to Holo |
| `speculate -bool YES` | off | Hands-free: start the model call at a pause, before the end of your turn. Faster when the pause was the end; otherwise the call is dropped, and it counts against the per-minute limit |
| `speechLocale en-GB` | `en-US` | The regional voice that reads English replies |
| `spokenLanguage fr` | automatic | The only language to expect in speech (Hover → Spoken Input). Not set, each sentence is recognised in its own |
| `silenceMs -int MS` | `550` | Base silence after a sentence. Short commands use a separate threshold. |
| `turnSettleMs -int MS` | `400` | A spoken request acts no sooner than this after your turn ends; if you go on meanwhile, the whole sentence becomes one request |
| `maxWidth -int PX` | `1120` | Screenshot width sent to Holo (as precise as 1280 on the click bench, ~150 ms faster) |
| `settle -float S` | `1.0` | Max wait for the screen to settle after actions |
| `settleSustained -bool NO` | on | While waiting for the screen to settle, ignore only what keeps moving (a video, an ad); off, everything that changed in the 0.7 s before an action is ignored, a closing dialog included |
| `warmRamp -bool NO` | on | Before a task, ramp the connection up with one 512 KB request the server turns down (first request of a task ~0.45 s faster from Europe) |
| `voiceReplies -bool YES` | off | Speak answers aloud (the mic is muted meanwhile) |
| `sileroVAD -bool NO` | on | Tell speech from music, typing and other sounds with the Silero model that comes with Hover; off, by loudness alone |
| `smartTurn -bool YES` | off | Use the optional Smart Turn model to time the end of your turn without ElevenLabs |
| `speechEngine elevenlabs\|gradium\|local\|whisper-gpu` | ElevenLabs if connected, then Gradium, then this Mac | Choose the transcription engine in the Speech menu. ElevenLabs Scribe accepts browser sign-in or a key. Removing the selected speech connection restores automatic selection. See [speech options](docs/speech.md). |
| `whisperURL URL` | `http://127.0.0.1:18004/v1` | The GPU Whisper endpoint (OpenAI-compatible `/audio/transcriptions`) |
| `judgeRisky -bool NO` | on | Holo says what a click or a key would do before it happens; off, Hover asks you each time it would have asked Holo |
| `touchTolerance -float PT` | `30` | Trackpad movement in half a second that counts as taking over; less is a resting hand. `0`: any movement pauses the task |
| `touchPauses off\|touch` | on | Moving, scrolling, clicking or typing stops Hover at once, a drag or a text under way included; it goes on when you let go, from a new look at the screen. `off`: your input only delays the next action. `touch`: a finger that lands on the trackpad without moving does too (experimental) |
| `touchResume -float S` | `2` | Seconds without your input before a task paused by `touchPauses` goes on |
| `clickGuard -bool NO` | on | Do not click if the target changed since Holo's screenshot |
| `liveCaptions -bool YES` | off | Show each word heard and each step in the orb's capsule, as **Hover → Show Live Captions**, instead of “Listening” and “Working” |
| `glassLook -bool YES` | off | Draw the orb and the menu bar icon as an octopus of glass, which shows with its arms what Hover is doing, and point with an arrow of glass instead of a ring, as **Hover → Glass Look** (also in Settings → Advanced) |
| `steadyCaption -bool NO` | on | With live captions, between two actions, keep showing the last one; "Thinking harder…" only while the model reasons |
| `accessibility -bool NO` | on | Allow corrections to a unique, nearby control with the requested label |
| `chromePages role\|enhanced\|off` | `role` | How Chrome is asked to show its pages to Accessibility: its basic mode, or screen reader mode (slower, can upset window managers) if fields in pages are not found |
| `hybridControls -bool NO` | on | Bind foreground clicks to native controls and validate them again before dispatch |
| `reuseTabs -bool NO` | on | Go to a tab that is already open for an address instead of opening it again |
| `orderedArguments -bool NO` | on | Send tool arguments in a fixed order. Off: a random order at each launch, with which some arguments cannot be given |
| `taskEvidence -bool NO` | on | Disable task reminders, enhanced tool guidance and local foreground edit and outcome checks |
| `historyRecord -bool NO` | on | Where long tasks and sessions drop old steps or requests from Holo's context, leave one line per dropped tool call (its words and result), screen (its text) or request (its words and answer), and keep a background request's result in the session; measured with `bench/general/run.mjs --long` (6 long tasks: 5 passed with it, none without) |
| `makesTools -bool YES` | off | Let Holo write its own JavaScript tools, run in a sandbox, and read pages and addresses directly (also in the menu of Hover's menu bar icon, Tools Hover Made) |
| `background -bool YES` | off | Work in the app in front without your pointer or screen (also in the Hover menu) |
| `addressedCheck -bool NO` | on | Hands-free: act only on sentences Holo judges said to Hover |
| `addressedThreshold -float P` | `0.4` | Below this probability a sentence is left alone |
| `asides -bool NO` | on | During a task, Holo sorts your words into a correction, a question answered beside the task, another task, or nothing to act on; off, word rules decide and every sentence steers |
| `asideThreshold -float P` | `0.6` | How sure Holo must be that words are a question (or another task) before they leave the running task |
| `hiddenApps -array ID …` | password managers | Bundle IDs of apps left out of every screenshot (also in the Hover menu, Hidden from Holo) |
| `hiddenSites -array SITE …` | 69 password, bank, tax and health record sites | Websites whose browser window is left out of every screenshot, subdomains included (also in the menu) |
| `hidePrivateWindows -bool NO` | on | Leave private browser windows out of every screenshot (also in the menu) |
| `hideNotifications -bool NO` | on | Leave notifications and desktop widgets out of every screenshot (also in the menu) |
| `checkForUpdates -bool NO` | on | When Hover opens, then once a day, ask GitHub for a newer version, and install it when Hover quits (also in Settings) |
| `logLevel off\|metrics\|debug` | `metrics` | Task logs in `~/Library/Logs/Hover/`. `debug`, or **Hover → Record Tasks on This Mac**, also keeps your words, Holo's answers and the screenshots, for 3 days |

The `latency` event measures milliseconds from the end of your request to the first action.
See [speech options](docs/speech.md) for the local voice model, GPU Whisper and speech detection.

</details>

<details>
<summary>What each mode shares</summary>

- With your own server, all that follows goes to it instead of H. On this Mac, nothing Hover sends leaves the Mac.
- Desktop model requests include the request, screenshots of the display under the pointer, relevant
  observations and any matching app preference. A native control label can accompany pointer references.
- **Hidden from Holo.** Some windows are cut out of every screenshot on your Mac, before anything is sent, and Holo cannot
  click or type in them. Edit the list in the menu, Hidden from Holo. By default:
  - password managers (Passwords, Keychain Access, 1Password, Bitwarden, LastPass, KeePassXC, MacPass, Keeper, Proton Pass,
    Enpass, NordPass);
  - browser windows whose open tab is one of a [short list](Sources/DiveKit/Screen/HiddenSites.swift) of password, bank, tax and
    health record sites, or the browser's own password page;
  - private browser windows;
  - notifications and desktop widgets.

  An address never opens in one of these windows: Hover opens an ordinary window for it, or tells you if it can't.

  Holo is still told which app is in front. Other banks and health sites, the titles of other tabs, and the same information in
  a document or an email are not hidden. Checked with Safari, Chrome and Firefox; in a browser that does not give its
  page's address to Accessibility, sites are not recognized.
- **Background Task…** sends the typed request, available control names and toggle states, completed action
  descriptions and any matching preference to the configured model service. Existing editable values
  are compared locally. No screenshots are taken in this mode. Control labels may contain personal data.
  On the hosted H service a second, one-token target check can receive the request and control list.
- **Words said or typed during a task** go to H with the task's request and the app name to be sorted. A question asked
  then is answered from the task's context and a fresh screenshot.
- **Work in the Background** and one-off background requests send screenshots of the chosen app’s windows, task context
  and request to the model. Hosted hands-free checks can send the transcript, app name
  and previous request to H, including words ultimately classified as conversation.
  For a one-off request, the target selection call sends only instructions and the
  current request. Voice prediction can send a desktop observation before a late
  background instruction is heard. Say “in the background” first to avoid this.
- **Speech.** Parakeet transcribes on your Mac. Gradium and ElevenLabs receive the audio
  the voice filter accepts. Selecting `whisper-gpu` sends that audio to your configured Whisper server.
- **Updates.** When it opens, then once a day, Hover asks GitHub for its latest version, and downloads it when it is newer. Without an answer, it tries again an hour later. GitHub sees your IP address.
- **Logs.** Task logs stay on your Mac. By default they include timings, command names and errors.
  **Hover → Record Tasks on This Mac** also keeps your words, Holo's answers and the screenshots, for 3 days.

</details>

<details>
<summary>Source map</summary>

| Path | Contents |
|---|---|
| `Sources/DiveKit/Model` | Holo client (streamed tool calls), Holo tools → commands, credentials, Vault, models and endpoints |
| `Sources/DiveKit/Audio` | Ears (on-device recognition and endpointing), microphone |
| `Sources/DiveKit/Agent` | Agent (sessions, speculation, work loop), executor, task log |
| `Sources/DiveKit/Commands`, `Input`, `Screen` | Command parsing, keyboard and pointer input with CGEvent, screen capture with ScreenCaptureKit |
| `Sources/Hover` | The app: companion, drawings, menus, `hover://` URLs |
| `Sources/Hover/Orb` | The orb and what drops from it: sphere, text field, past requests, answers, questions |
| `Sources/Hover/Setup` | Setup and Settings window: permissions, Vault, shortcuts, the Hover menu |
| `Sources/HoverBench` | `hover-bench` |
| `scripts` | Build, try a change (`dev.sh`), test, DMG (`dmg.sh` and `dmg/`) |

</details>

---

[MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
