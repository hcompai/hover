# Configuration

[Hover](../README.md) · [User guide](usage.md) · [Models](models.md) · [Speech](speech.md) · [Privacy](privacy.md)

Hover runs on Holo 4, H's model for operating a computer, through the H Models API. There is nothing to choose: when the model
is busy or slow to answer, Hover switches to another version of Holo 4 by itself.
See [models and endpoints](models.md) for the exact models or to use your own server.

## Preferences

Run these from Terminal, then relaunch Hover. Use `defaults delete io.holodive.agent KEY`
to reset a preference. See [Preferences.swift](../Sources/DiveKit/Preferences.swift) for the full list.

| `defaults write io.holodive.agent …` | Default | Purpose |
|---|---|---|
| `baseURL URL` | H Models API | [Your own OpenAI-compatible server](models.md#your-own-server) (or `HOLO_BASE_URL=` in `.env.holo`), as in Settings: one model, no per-minute limit, no race, and no call to H |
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
| `maxWidth -int PX` | `1920` | Largest width of the screenshots sent to Holo; a smaller screen is sent at one pixel per point. `1120` makes a step 0.1–0.2 s faster, but Holo misses more small text and small targets on a large screen |
| `settle -float S` | `1.0` | Max wait for the screen to settle after actions |
| `settleSustained -bool NO` | on | While waiting for the screen to settle, ignore only what keeps moving (a video, an ad); off, everything that changed in the 0.7 s before an action is ignored, a closing dialog included |
| `warmRamp -bool NO` | on | Before a task, ramp the connection up with one 512 KB request the server turns down (first request of a task ~0.45 s faster from Europe) |
| `voiceReplies -bool YES` | off | Speak answers aloud (the mic is muted meanwhile) |
| `sileroVAD -bool NO` | on | Tell speech from music, typing and other sounds with the Silero model that comes with Hover; off, by loudness alone |
| `smartTurn -bool YES` | off | Use the optional Smart Turn model to time the end of your turn without ElevenLabs |
| `speechEngine elevenlabs\|gradium\|local\|mistral\|openai\|groq\|other\|whisper-gpu` | ElevenLabs if connected, then Gradium, then this Mac | Choose the transcription engine in the Speech menu. ElevenLabs Scribe accepts browser sign-in or a key. Removing the selected speech connection restores automatic selection. See [speech options](speech.md). |
| `voiceURL URL`, `voiceModel NAME` | none | Your own speech server and its model (`speechEngine other`), as typed in **Model & Voice** |
| `whisperURL URL` | `http://127.0.0.1:18004/v1` | The GPU Whisper endpoint (OpenAI-compatible `/audio/transcriptions`) |
| `judgeRisky -bool NO` | on | Holo says what a click or a key would do before it happens; off, Hover asks you each time it would have asked Holo |
| `touchTolerance -float PT` | `30` | Trackpad movement in half a second that counts as taking over; less is a resting hand. `0`: any movement pauses the task |
| `touchPauses off\|touch` | on | Moving, scrolling, clicking or typing stops Hover at once, a drag or a text under way included; it goes on when you let go, from a new look at the screen. `off`: your input only delays the next action. `touch`: a finger that lands on the trackpad without moving does too (experimental) |
| `touchResume -float S` | `2` | Seconds without your input before a task paused by `touchPauses` goes on |
| `clickGuard -bool NO` | on | Do not click if the target changed since Holo's screenshot |
| `liveCaptions -bool YES` | off | Show each word heard and each step in the orb's capsule, as **Hover → Show Live Captions**, instead of “Working” |
| `glassLook -bool NO` | on | Draw the orb and the menu bar icon as an octopus of glass, which shows with its arms what Hover is doing, and point with an arrow of glass instead of a ring, as **Hover → Glass Look** (also in Settings → Advanced) |
| `steadyCaption -bool NO` | on | With live captions, between two actions, keep showing the last one; "Thinking harder…" only while the model reasons |
| `accessibility -bool NO` | on | Allow corrections to a unique, nearby control with the requested label |
| `chromePages role\|enhanced\|off` | `role` | How Chrome is asked to show its pages to Accessibility: its basic mode, or screen reader mode (slower, can upset window managers) if fields in pages are not found |
| `hybridControls -bool NO` | on | Bind foreground clicks to native controls and validate them again before dispatch |
| `reuseTabs -bool NO` | on | Go to a tab that is already open for an address instead of opening it again |
| `orderedArguments -bool NO` | on | Send tool arguments in a fixed order. Off: a random order at each launch, with which some arguments cannot be given |
| `taskEvidence -bool NO` | on | Disable task reminders, enhanced tool guidance and local foreground edit and outcome checks |
| `historyRecord -bool NO` | on | Where long tasks and sessions drop old steps or requests from Holo's context, leave one line per dropped tool call (its words and result), screen (its text) or request (its words and answer), and keep a background request's result in the session; measured with `bench/general/run.mjs --long` (6 long tasks: 5 passed with it, none without) |
| `makesTools -bool YES` | off | Let Holo write its own JavaScript tools, run in a sandbox, and read pages and addresses directly (also in the menu of Hover's menu bar icon, Tools Hover Made) |
| `background -bool YES` | off | Work in the app in front without your pointer or screen (also in the Hover menu). On the Mac only |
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
See [speech options](speech.md) for the local voice model, GPU Whisper and speech detection.
