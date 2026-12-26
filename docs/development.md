# Developing Hover

[Hover](../README.md) · [Regression tests](#regression-tests) · [Benchmarks](#benchmark) · [Models](models.md)

## Build from source

Use an Apple Silicon Mac with the Command Line Tools and a macOS 26 SDK.
The app targets macOS 14 and later. You can also build on a newer Mac and copy
`build/Hover.app` to a Mac running macOS 14 or 15.

```bash
git clone https://github.com/hcompai/hover.git
cd hover
scripts/build.sh --run
```

If you already have a checkout, run just the last command from its root.
It closes any running Hover instance before launch. Omit `--run` to build only.

Before your first build, run `scripts/signing.sh` once so that macOS keeps Hover's permissions
across rebuilds ([details](#toolchain-and-signing)).

| Command | Result |
| --- | --- |
| `scripts/dev.sh` | Try a change on a real task ([details](#try-a-change)) |
| `scripts/test.sh` | Run local self-tests and replay the regression suite |
| `scripts/lint.sh` | Check Swift, Python and JavaScript formatting |
| `scripts/dmg.sh` | Package `dist/Hover.dmg` with `uv` |

### Try a change

```bash
scripts/dev.sh                                          # build and open Hover
scripts/dev.sh "Open example.com and tell me its title"   # build, run the task for real, report, quit
```

It is Hover itself, in a debug build, with the settings, keys and permissions it already has. The menu of its icon in the
menu bar starts with the branch it was built from.

With a task, Hover works on your screen, with your pointer. The script then prints each action with its time and writes a
page with the screenshots. Everything goes to `build/Dev/`, which is git-ignored: requests, answers and screenshots of
your screen.

One Hover runs at a time. If the one that is open is not from this worktree, `scripts/dev.sh` and `scripts/build.sh --run`
stop and say which branch it is; `--take` quits it. To measure speed, use `scripts/build.sh`: a debug build is slower.

### Toolchain and signing

`scripts/compile.sh` calls `swiftc` with the newest installed macOS 26 SDK by default.
It uses every core. `scripts/compile.sh debug` recompiles only the files that changed.
Set `HOVER_SDK` to override the SDK. A macOS 27 SDK requires Swift 6.4.
Set `HOVER_MACOS=26.0` to target only macOS 26 and later.

The build looks for an Apple Development identity, then a local identity in `.signing/`.
With neither available, it signs ad hoc: the signature changes with the code, so macOS may ask for
Accessibility and Screen Recording again after a rebuild. You do not need H's Developer ID
certificate for development.

`scripts/signing.sh` creates the local identity once per Mac. Its keychain is shared, and the
password is in `.signing/`, which is git-ignored. Worktrees use the one of the main checkout; a separate clone needs a copy:

```bash
cp -Rp /path/to/first/checkout/.signing .
```

The last line of the build shows which identity it used. `signed: -` means ad hoc.
macOS may ask for permissions once more when you switch identities.

The packaging script checks for bundled `.env` files and likely API keys before creating the installer.

Every build uses the hardened runtime with the entitlements in `Resources/Hover.entitlements`.
To release, raise the version in `scripts/build.sh`, merge it, then run the **Release** workflow on `main` with
the new tag. It signs and notarizes `Hover.dmg` and drafts a release: write its notes and publish it.
Publishing it is what sends the update: every Hover from 0.1.7 on reads `appcast.xml` in the latest release, then installs its
`Hover.dmg` ([Sparkle](https://sparkle-project.org)). Keep both files in the release. A tag with a dash, such as `v0.1.8-preview`, makes a
pre-release: nobody is updated to it.
Without a tag, the workflow only keeps the notarized `Hover.dmg` and its `appcast.xml` in its artifacts.

```bash
gh workflow run release.yml --ref main -f tag=v0.1.7
```

The certificate and the notary key are secrets of the `release` environment, which only `main` can use:
`DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_KEY_P8`, `NOTARY_KEY_ID` and `NOTARY_ISSUER_ID`.

To do the same on your Mac, import the Developer ID certificate into your keychain, save the
notary key once, then build:

```bash
xcrun notarytool store-credentials hover-notary --key AuthKey.p8 --key-id KEY_ID --issuer ISSUER_ID
HOVER_SIGN_IDENTITY="Developer ID Application: …" HOVER_NOTARY_PROFILE=hover-notary scripts/dmg.sh
```

The first packaged build downloads the official Apple Silicon ElevenLabs CLI. The build verifies
the pinned archive against its SHA-256 digest, includes its MIT license and signs the helper before
signing Hover. Use `HOVER_NO_ELEVENLABS_CLI=1 scripts/build.sh` for an offline build
with manual speech keys. Swift compilation and offline tests require no CLI download. The first build also downloads
Sparkle, checked in the same way (`scripts/sparkle.sh`). A build that H does not sign has no update feed: it never replaces itself.

The CLI runs with an isolated home directory and no inherited credentials. Its session lives in
the Vault between calls. During login and refresh, the CLI uses a private temporary directory
(0700) and a session file (0600). Hover removes that directory when the operation ends.
Each Scribe WebSocket receives a fresh [single-use token](https://elevenlabs.io/docs/api-reference/tokens/create).
When updating the CLI, verify its storage format and browser permissions as well as the token command.

`scripts/lint.sh` uses swift-format from the Swift toolchain (`.swift-format`), ruff through `uvx` or `pipx`
(`ruff.toml`) and Prettier through `npx` (`bench/general/.prettierrc.json`), each at a pinned version.

**Sign in with H** uses the desktop authorization flow with PKCE and a temporary loopback callback.
Only the issued H Models key is stored in the Vault. The portal session lasts for the sign-in attempt.
For local development, the app also looks for `HOLO_API_KEY` or `HAI_API_KEY` in the environment
or a `.env.holo` file after checking the Vault. The benchmark skips the Vault.

### Preview the setup window

```bash
HOVER_PREVIEW=1 scripts/build.sh                                   # separate bundle id, no hover:// links
build/Hover.app/Contents/MacOS/Hover --snapshot-setup /tmp/shots   # every page, light and dark, as PNG
open -n build/Hover.app --args -setupOnly YES                         # the setup window alone
```

`open -g hover://permissions` writes what macOS really grants to `~/Library/Logs/Hover/permissions.json`.

## Regression tests

Run `scripts/test.sh` after a change or double-click `scripts/Tester-Hover.command`.
The default suite checks the local code and replays 100 synthetic English and French scenarios
without API calls. Open `build/Regression/latest-replay/index.html` to inspect any decision.
Use `scripts/test.sh --native` to include the isolated AppKit tests. For new, potentially
billable model decisions run `scripts/test.sh --live`. GitHub Actions uses only the offline suite.

See the [suite guide](../bench/regression/README.md) for paired comparisons, timing definitions,
the five known failures and the limits of the simulated environment.

`Tests/Spreadsheets/run.sh numbers` (or `excel`) runs the spreadsheet tools in the real app, on new documents closed
without saving. It is not in CI, which has neither app. `Tests/Finder/run.sh` does the same in Finder, on a new folder.

The [browser interaction suite](../bench/general/README.md) adds 512 scenarios across 16
families. It checks final UI state, replays 40 recorded model attempts and checks the
Swift tool translator in CI. Fresh model decisions and live film lookups are opt-in.

## Benchmark

Build first with `scripts/build.sh`. Live model calls use `HOLO_API_KEY` and may incur charges.
Run the examples from the repository root.

```bash
.build/swiftc/release/HoverBench --image bench/screen.png --task "Turn on dark mode" \
    --runs 6 --target 444,258,521,338
bench/make-speech.sh      # the spoken requests, once, with the voices of this Mac
.build/swiftc/release/HoverBench --ears bench/e2e/samantha-00.aiff --locale en-US
```

The image benchmark accepts `--model`, `--thinking` and `--width`.
`bench/screen.html` renders the test screen (`screen.png`). The target box is the Dark thumbnail on Holo's
0–1000 grid. Make test speech with `say -v Samantha -o file.aiff "…"`.

### Ask a failed step again

Turn on **Hover → Record Tasks on This Mac**, or run the task with `-logLevel debug`. When Holo takes a wrong step, ask it
again with the prompt it had and with the one of your branch. Nothing is clicked.

```bash
.build/swiftc/debug/HoverBench --replay ~/Library/Logs/Hover/TASK --step 4 --runs 5 --expect 'click .*Connect'
```

`--step` is the last one by default. `--expect` is a regular expression for the right decision: the command fails when this
build finds it less often than the recorded prompt, or never. Only the prompt and the tool descriptions are replaced; the
notes in the conversation stay as they were. To check a change in the notes or in the actions, run the task again.
A recording holds screenshots: do not commit one.
### Tools Holo makes

```bash
.build/swiftc/release/HoverBench --tools bench/tools/cases.json --verbose 1    # or holdout.json
```

Whether Holo writes a tool when it should, and whether its code works. The prompt, the tools and the sandbox are the real ones; the pages,
sheets and sites are made up, so nothing on the Mac is touched. Calls are spaced for a key limited to 30 requests a minute.

### Things that move by themselves

```bash
export HOLO_API_KEY=your-key
bench/live/run.sh all             # snake, pong, runner, gauge, export
bench/live/run.sh snake --without # the same, without reflex and watch
```

Real Holo and the real `LocalEye`, `Reflex` and `Watch`, in front of the pages of `bench/live/pages`, in a Chrome without a
window. The agent loop is a small copy, so this does not test the app itself: focus, permissions, the screen stream.

45 s a run, `holo4-27b`, 25 December 2026. "With" is the present code, with the reasoning of the app (`thinking task`) and the page at
the size it has on a laptop; `--fast` turns the reasoning off:

| What it takes | Page | With | Without (3 runs) |
|---|---|---|---|
| Line up with a moving target | `pong` | 14 of 14 (3 runs) | 0 of 36 or 37 |
| Avoid what comes | `runner` | 33 obstacles in a row (3 runs) | 1 to 3 in a row |
| Wait for an end | `export` | Right code, 2 calls (2 runs) | Right code, 20 calls |
| Follow what jumps from square to square | `snake` | 0: out of reach (1 run) | 0 |

`gauge` (keep a needle that drifts inside a zone that moves) came after the tools were written, to try them on something they were
not improved on. The figures above were taken before the last change to the words of the tool.

Where the tools help, a run takes 1 or 2 calls, against 33 to 36 without them. In the app itself, in one minute: 20 of 21 on `pong`,
45 obstacles on `runner` (2 runs each), and the right code for `export` in 3 or 4 calls. The pages were made for this bench, and
the tools were improved on all but `gauge`: other pages will do worse.

### Background tasks and hands-free speech

```bash
mkdir -p .build/fixture
swiftc bench/background/Fixture.swift -o .build/fixture/Fixture      # the test app, once
.build/swiftc/release/HoverBench --background --only animated-dialog,app-mail --runs 2
.build/swiftc/release/HoverBench --background bench/interjection/live.json      # words said during each task
python3 bench/background/serve.py & .build/swiftc/release/HoverBench --background-apps bench/background/apps.json  # TextEdit, Calculator, Safari
.build/swiftc/release/HoverBench --addressed bench/addressed/cases.json      # or holdout.json, questions.json (small talk)
.build/swiftc/release/HoverBench --addressed bench/addressed/answers.json    # after a question of Hover's
.build/swiftc/release/HoverBench --addressed bench/addressed/short.json      # short, vague or misheard orders
.build/swiftc/release/HoverBench --addressed bench/addressed/people.json     # what only a person nearby could answer
.build/swiftc/release/HoverBench --interjection bench/interjection/cases.json    # or holdout.json
.build/swiftc/release/HoverBench --requests bench/requests/cases.json        # or holdout.json
```

`--background` runs the real agent on trap pages (`bench/night/traps`) in a test window placed behind yours,
and checks after each task that Hover moved no pointer and changed no front app. In `bench/interjection/live.json`
each task gets a question, a correction or a thank-you once its first action has started: the task must still succeed. Use the held-out sentences in
`bench/addressed/holdout.json` to measure both missed requests and conversation accepted by mistake.
`--background-apps` asks for tasks in real apps while it types in a window in front. It takes the screen, so leave the Mac
alone, and skips an app that is already open. `--event minimise|close|quit|stop` does that to the app partway.
On CI, `Tests/Background/run.sh` does the same with scripted answers in place of Holo's: it needs no key.
`--interjection` sorts labelled sentences said during a task and prints, for a range of `asideThreshold`, how many
corrections would have been answered as questions (the task goes on uncorrected) against questions that steered.
`--requests` checks what Holo reads in a request (`RequestReading`: closing something, a condition, every item of a set…) on
labelled sentences in ten languages, English apart from the others. `former-words.json` has one English
sentence for each word Hover used to look for, to check that none is lost.
`--languages bench/languages/typed.json` sends typed requests in 15 languages, one conversation that goes from English to French
and back included, and checks the action and the language of the reply. `--hear CLIPS.json` plays recordings through the ears one
after the other, with no language set, and prints the word accuracy per language.

## Words said during a task

![Holo sorts what you say during a task in 0.11 s: a question gets a side answer in 0.66 s, a correction goes into the running task, another task replaces it, the rest is ignored.](images/conversation-lane.png)

One short Holo call sorts the words (`Interjection`). The work loop waits for the verdict before each action and before
it ends. The answer to a question comes from a separate call that repeats the task's last request with a fresh screenshot
and can only use the `answer` tool. It runs on the selected model, never on `holo4-35b-a3b`,
which misread the prices of the bench's shop page every time. In doubt, the words are a correction. The drawing is `docs/images/conversation-lane.svg`.

## Latency

The task log records the time from the end of the request to the first action.
The numbers below come from individual experiments. They depend on the model, network,
screen content and server load.

- **Words during a task.** Holo sorts them in 0.11 s (median of 91; 0.14 s for 9 in 10) while the current action runs.
  Side answers come 0.66 s after the words (median of 20; 9 in 10 within 2.6 s). A task that is asked a question takes
  its next look as soon as one that is not (0.15 s after the action). A task nobody speaks to makes no extra call.
- **Ears.** The microphone never stops. Gradium or ElevenLabs Scribe hears each utterance, push to talk included, or
  Parakeet on the Mac: it has no streaming mode, so it reads the utterance again every 150 ms. What you say while the
  agent works steers it ("no, the other window") without stopping it, and a question is answered beside it.
- **Speculation** (hands-free, off unless `speculate` is on). After 150 ms of silence, once the live words cover the
  speech before it, the Holo call starts on them. Its actions are held until your turn really ends (350 ms of silence,
  550 ms after a sentence) with the same request; otherwise the call is dropped and restarted. In two days of use, 20
  calls out of 248 were kept.
- **Streamed actions.** Each tool call runs the moment its JSON closes in the stream, while Holo is
  still writing the next one.
- **No thinking before the first step.** Holo reasons at every later step (`thinking task`), and at the first when the
  request is a click ("click Q3"): otherwise it clicks something else when Q3 is not on screen. `thinking auto` turns its
  reasoning on only after a step failed or changed nothing on screen.
- **No long reasoning on a screen that goes on by itself.** In a task that must react or wait, if the screen changed while Holo was
  answering, the next step is not reasoned: its picture would be gone.
- **Local commands.** Typed requests such as “Open Safari” can run locally in foreground mode.
- **Local transcription.** [Parakeet](speech.md#on-this-mac) took about 40 ms to transcribe a
  completed sentence in local tests. It can mishear very short commands.
- **Instant commands.** Directions, enter, space, escape, "left three times", "again", and browser shortcuts
  (next tab, back, reload, zoom, copy, paste, page down…) run as key presses. Hands-free mode still checks who is being addressed. In a game,
  a lone short word goes to the closest direction ("Lef" → left).
- **Several moves per call.** `press_keys` lets Holo send its next 3–4 moves at once in a keyboard game.
- **Light context.** Earlier screenshots stay in context at 480 px: three full frames took 927 ms to a decision,
  the current frame plus two small ones 590 ms, as fast as one frame.
- **Sharp screenshots.** The current one is up to 1920 px wide; a smaller screen is sent at one pixel per point. In a copy of
  the night bench, a 2560 × 1440 screen went from 58% of runs finished at 1120 px to 76%, and a 1512 × 982 one from 67% to 77%
  (47 tasks, 364 runs each). A step takes 0.1–0.2 s longer, a finished task no longer.
- **One memory for long tasks.** The history is the only one, and it gets lighter with age (`WorkingMemory.swift`). The text of
  each earlier screenshot, read on this Mac, is written beside it: whole for a new page, only what came and went for a
  screen seen before. It stays when the screenshot goes. Past 40 steps (or 40,000 characters of screen text) the older
  half becomes one line per action and per screen. Up to 12,000 characters of screen text stay there: the first pages,
  where the rules of a task are read, and the most recent ones.
- **Warm connection.** A ping every 20 s while Hover is in use; a cold connection cost 0.7–2 s.
- **Several models.** Each [Holo 4 model](models.md) has its own rate limit. When one has no room left in the minute,
  the call goes to the next.
- **Racing slow calls.** If no token comes back after a normal delay, the same request also starts on another
  model and the first to answer wins (p90 per call 1.4 s, worst 1.9 s, where single calls spiked to 2–4 s).
- **Live screen.** During a session the display is captured continuously (ScreenCaptureKit, 30 fps): an
  observation costs 2 ms instead of a 52 ms capture, and "settled" is read from the changed rectangles around
  the last action, 132 ms on a still screen instead of 300–450 ms. A video elsewhere does not hold it back.

### Time to first action

`hover-bench` makes the app's exact first call (prompt, tools, screenshot) on a test screen, paced
for a key limited to 30 requests per minute per model. Task: "Turn on dark mode" on a System
Settings screenshot, 6 runs each, every click on target.

| Model | Screenshot | Time to the first action (median) |
|---|---|---|
| `holo4-27b` | 1280 px | **0.59 s** |
| `holo4-35b-a3b` | 1280 px | 0.77 s |
| `holo4-27b` | 960 px | 0.74 s |
| `holo4-35b-a3b` | 960 px | 1.02 s |

Holo playing a simulated 2048 (`hover-bench --play2048`, same prompt, tools and context as the app, 0.4 s per
step added for capture and settle): one move per call, 50 useful moves per minute; with `press_keys` and small
earlier frames, 122 useful moves per minute (40 calls, 4 moves per call, score 764).
