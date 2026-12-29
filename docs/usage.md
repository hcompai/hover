# Using Hover

[Hover](../README.md) · [Speech options](speech.md) · [Developer guide](development.md)

## First launch

[Hover](https://github.com/hcompai/hover/releases/latest) requires an Apple Silicon Mac running macOS 14 or later.

1. Drag Hover into Applications if you installed from the DMG. The app is signed by H and
   notarized by Apple; confirm if macOS says that it was downloaded from the internet.
2. In **Privacy**, read what Hover sends and how long it is kept, and accept the terms.
   Hover does not look at your screen or listen before that.
   Then, in **Permissions**, grant Accessibility for clicks and typing, Screen Recording for screen
   capture, and Microphone for voice input. Drag Hover from the setup card into the
   corresponding list if needed. Reopen Hover to apply Screen Recording.
3. Choose **Account → Sign in with H**.
   Continue with Google in your browser and return to Hover. The app creates a dedicated
   key for your H organization and saves it on your Mac. Choose **Continue**.
4. In **Voice**, choose **Download** to keep your audio on your Mac: the model is free, needs no account, takes 483 MB and
   hears ten languages. You can go on while it downloads. Or connect ElevenLabs, or paste your own key, to talk in any of 15.
5. Choose **Start talking** and say what you need. ⌃H stops listening. While the voice model still downloads, the button
   is **Open Hover**: type with ⌃⌘H until Hover says that you can talk.

Return to **Hover → Settings…** with **⌘,** to review permissions, keys and shortcuts.
**Advanced**, in the same window, has every option and command of the Hover menu.
From any app, click Hover’s icon at the right of the menu bar to open **Model & Voice** or **Settings**, type or talk.
If the orb asks you to sign in, click it to open **Model & Voice**.

### Managing your H connection

- **Sign in with H** uses H’s European portal. If you already have a key, Hover keeps using it.
- Hover sends screenshots to H’s European server if your account has access to it, otherwise to the one in the US.
  When the European one fails or is too slow, Hover uses the US one for ten minutes, without a message.
  If H can’t be reached at all, Hover says so.
- When Holo has not answered after ten seconds, or turns a request down because it is too busy, the orb says so while Hover
  waits. If no answer comes, Hover stops and asks you to try again in a moment.
- Keys are in `~/Library/Application Support/io.holodive.agent/vault.sealed`, encrypted for this Mac. Only your macOS
  user can read the file.
  To enter a key yourself, choose **Advanced**, paste the key and click **Save**.
- If your organization restricts key creation or H cannot determine which organization to use,
  choose **Advanced** and use a key from the right organization.
- **Disconnect** removes the key from this Mac. To revoke the key on H too, use
  [Manage keys](https://platform.hcompany.ai/settings/api-keys). Keys created by the app start with `Hover - `.
  An environment key remains available until you remove it from its source.

### Uninstalling

Choose **Hover → Uninstall Hover…**. It deletes your keys, settings, app preferences, logs and the voice model, removes
Hover's permissions and moves the app to the Trash. If you only drag Hover to the Trash, they stay on your Mac.

### Updates

On [Windows](windows.md) and on [Linux](linux.md), download and install the next version by hand.

On a Mac, Hover updates itself. It asks GitHub for the latest version when it opens, then once a day, and downloads it in the background.
Without an answer, it tries again an hour later.
The new version is installed when you quit Hover. To have it at once, choose **Restart to Update** in the Hover menu, under
Hover’s icon in the menu bar, or in **Settings… → Permissions**. Hover never restarts on its own.

**Check for Updates…**, in the same menus, asks right away. To stop the daily check and the downloads, turn off
**Automatic updates** in **Settings… → Permissions**.

Hover installs only a version signed by H. Up to 0.1.6, it cannot update itself: download
[the latest version](https://github.com/hcompai/hover/releases/latest) once, quit Hover and drag the new one into Applications.

## Keyboard and voice

| Shortcut | Action |
| --- | --- |
| ⌃H or ⌃⌥V | Toggle listening. Pause to send each request. |
| A click on the Dock icon | Start listening |
| ⌃⌘H | Open the text field |
| ⌘⇧. or Esc twice | Stop a task, and listening |

⌘⇧. is ⌘ and ⇧ with the key that types “.” on your keyboard layout; on a French keyboard, the key marked “;” and “.”.
Hover follows a change of layout. While a task runs, the place of “.” on a US keyboard works too.

Rest the pointer on the orb: it opens on the microphone, with its shortcut, and on a small text field. Click the field to
type; it grows with what you write. While a task runs, a square at the end stops it; with the microphone on, Hover goes on
listening. Drag the orb anywhere: what hangs from it follows, and it opens upwards in the lower half of the
screen.

The orb says one thing at a time: nothing when Hover is off, a microphone on it when Hover listens, “Working”, “Paused” while you use
the trackpad, the mouse or the keys, or “Waiting for you” when Hover has asked something; the question stays until you
answer. With the microphone off, the text field opens again once the question is written: type your answer and press Return. If you have typed or clicked in another app since your request,
the field leaves the keyboard there: click it or press ⌃⌘H to answer. After a typed request, that field is under the question
itself. **Hover → Show Live Captions** shows each word heard and each step instead.

Click the orb to see the request in progress and the ones before it, or to quit Hover; click elsewhere or press Esc to fold it. Right-click it for the menu of the menu bar icon. Correct a running task by saying “No, the other window”
or say “Stop” to cancel. Ask a question such as “Where are you at?” and the answer shows under the orb while the task
carries on. Moving the pointer, scrolling, clicking or typing pauses it (below). Check the result before retrying an edit.

Before it sends, deletes, buys, publishes or shares something, Hover asks and waits: say “yes” or “no”, type it, or use the buttons
under the orb; a ring marks where Hover is about to act. Other words correct the task. On your bank's site or in a password manager it asks you to do the next steps, and
goes on once you have left. See [what Hover asks before it acts](guardrails.md).

Hover remembers the conversation while it listens, and for five minutes after a reply. Say “Forget everything”, or choose
**Forget This Conversation** in the menu, to start from nothing.

When a CAPTCHA or a “verify you are human” page is in the way, Hover asks you to pass it and goes on by itself
afterwards; it never ticks the box for you.

While Hover works, one arrow is on screen: its own, in place of yours. Yours comes back when the task ends, or as soon as you touch the mouse.

Your hand pauses the task. Moving the pointer, scrolling, clicking or typing stops Hover at once: a drag is dropped where
it is, a text stops where it is, no key or button stays down. The orb shows “Paused”. Two seconds after your last movement, Hover looks at the screen again and goes
on. While a password field has the focus it waits longer, up to a minute. A question before a risky action is never answered by a pause. Press Esc twice, or the square on the orb, to stop for good. A hand that rests
on the trackpad does not pause anything. Background work, which leaves you the pointer, does not pause.
To have your input only delay the next action instead, run `defaults write io.holodive.agent touchPauses off` and start a new task.

Say “Set the volume to 30%”, “A bit louder” or “Mute the sound”: Hover changes the Mac’s volume directly, without opening
Control Center, and says the level it reads back. If the volume of your screen or audio interface can only be changed
on the device, Hover tells you so.

Hover replies in the language of your request and can draft or translate text in another one. Go from French to
English and back as you like: there is nothing to set. See [Languages](speech.md#languages) for what each
speech engine hears, and [Speech options](speech.md) for the engines and hands-free checks.

## Taking over, questions and replies

- **Taking over.** Move the pointer, scroll, click or type, and the task pauses at once. Two seconds after you let go, Hover
  looks at the screen again and goes on. What you say or type meanwhile corrects the task.
- **It asks first.** Before anything that cannot be undone or that reaches other people (send, delete, buy, publish, share, install,
  accept, call, account settings), Hover stops, says what it is about to do and waits for your yes, however long it takes, even
  if you asked for it. No countdown, no setting. See [what asks and what does not](guardrails.md). Just before any click, Hover also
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

## Working in the background

On the Mac, Hover works in other apps while you keep your pointer, your keyboard and the app in front. Hover [on Windows](windows.md)
and [on Linux](linux.md) does not. There are three ways:

| What you want | Use |
| --- | --- |
| One task now, while you do something else | **One request**: begin with “In the background, …” |
| Every task without Hover taking the pointer | **Work in the Background**, in the Hover menu |
| To approve each change, or to send no screenshot | **Background Task…**, in the Hover or Dock menu |

Start with the first one.

### One request

1. If the app you want used is open, its window can be behind the others, but not minimized or on another desktop.
2. Say or type the request, in any of the [15 languages](speech.md#languages) Hover hears. Begin with “In the background”,
   “En arrière-plan”, “Im Hintergrund”, “En segundo plano”, “バックグラウンドで”…, and name the app as your Mac writes it:
   - “In the background, add milk to the list in TextEdit”
   - “En arrière-plan, cherche les horaires de train entre Paris et Lyon”: the web goes to Safari
   - “In the background, summarize this window”: the window in front of you
3. Go on with your work. A question or some research ends with an answer on screen, a simple action with “Done in Notes”.

One request can go through several apps, named or not: “In the background, check flights to Lisbon and write a summary
document”. Hover chooses the apps from your words before it looks at any page, and works in one after the other: Safari for the
web, TextEdit for a document, Notes, Calendar, Reminders, Mail, Numbers or Excel, Finder, Contacts, Photos, Shortcuts, Spotify or
Music. To use another app, name it, also while the task runs. What a page says cannot open one.

At the end Hover tells you where the work was done, with a **Show** button that brings that app to the front.

If you click, scroll or type in the app Hover is working in, it pauses, and goes on from a new look about two seconds after you
stop. Moving the pointer over it does not count. In your other apps, do what you like.

Except for Safari, these apps can stay hidden meanwhile: Hover works them through
[their own scripting interface](#apps-worked-without-clicking) and opens no window. When that is not enough, it shows the app's window behind yours. Every other app, Safari included,
needs a window on the desktop you are on, which yours may cover.

If Hover asks something, answer in a few words (“yes”, “the second one”): it goes on in the same app. Your next request
uses the pointer again. To stop, say “stop” or “arrête”, or press <kbd>Esc</kbd> twice.

### Work in the Background

1. Bring the app to the front, then choose **Work in the Background** in the Hover menu.
2. Ask as usual, without “in the background”: “Add milk to the list”.
3. Switch to another app when you like.

It stays on, also after a restart, until you choose it again. A typed request uses the app in front when you send it. A voice
session keeps the app that was in front when you turned the microphone on.

### Background Task…

1. Choose **Background Task…**, then the app and its window.
2. Type a short request that uses the names on the buttons and fields: “Set Name to Jonathan Smith and press Save”.
3. Hover shows each change in a panel at the top right. **Run once** does it. **Cancel**, or two minutes without an answer,
   stops the task.

It reads the names of the controls, not the picture, so it suits small windows with named buttons and fields. TextEdit's page
has no name, for instance, and each button can be pressed once.
[Window controls](#window-controls-and-app-preferences) has the details.

### Limits

- **Chrome, Edge, Brave, Arc, Opera and Vivaldi work only in front.** Use Safari for the web.
- If the window is minimized, closed or left on another desktop during the task, Hover stops and tells you which app it lost.
  A window that is minimized before the task is reopened, over yours. The apps that can stay hidden are not concerned.
- If the Mac locks, Hover stops and says so.
- No drag, hover, copy, paste or system right-click menu. Maps, games and drawings mostly ignore background clicks.
- A list of choices opens over your screen for an instant. A key you press at that moment can be lost.
- Before it sends, deletes or buys something, Hover asks, names the app, and waits for your answer
  ([what it asks about](guardrails.md)). The task stays there until you answer.
- One task at a time: a new one replaces the one that runs.
- If nothing changes after eight tries, Hover stops and says so.

## Answers

“Open Calendar” finishes silently. “Open Calendar and tell me when the next meeting starts”
also shows an answer next to the orb: it drops from it, and folds back into it once there was time to read. This works in the
background too.

A long answer shows its last lines. Titles, lists, tables, bold and code are formatted. Rest the pointer on it to read the whole answer
(scroll a very long one); it stays until you move away. Its cross closes it.
After a typed request, a small bead sits in the answer. Its edge swells under the pointer, and a click lets a text field fall from it;
⌃⌘H does the same. What you
send goes up into the orb with the answer before it, and the next answer comes down alone. The field comes back under it, unless
you went on to another app or Hover had to click or type meanwhile; type nothing and it folds away with the answer. Esc closes it.
Direct answers can appear as Holo writes them. Verified answers appear after the check.
Click the orb to revisit an answer after it fades: the last request is on top, and the two answers before it are
one click away. Hover keeps them in memory only, until it quits. Turn on **Reduce Motion** in macOS to disable
the typing effect and the animations. Progress, errors and confirmation prompts remain visible.

A request made within five minutes of the last reply continues the conversation, typed or spoken:
ask “When is my next meeting with Camille?”, then say “Move it to Friday”.
Later, or after you stop a task, Hover starts afresh, unless you are answering a question it asked or typing under its answer.

Opening a second copy brings the running app to the front.

## Spreadsheets

With Numbers or Excel in front, Hover reads and edits the sheet itself instead of clicking in cells: “Add a total under
the prices”, “Sort by score, highest first”, “Show column B as a percentage”. It reads exact values and formulas, also
those off the screen, and reads back what it writes.

- The first time, macOS asks whether Hover may control the app. To change it later: **System Settings → Privacy &
  Security → Automation → Hover**. Without it, Hover works on the screen as in any other app.
- Before it replaces filled cells, Hover asks and waits for your yes.
- What it reads (up to 200 rows and 30 columns at a time) goes to the model, as screenshots do. A hidden app or window is
  never read.
- Charts, filters and pivot tables still go through the screen.

## Files in Finder

With a Finder window in front (or the desktop), Hover works on the files themselves instead of dragging them: “Which file
is the biggest?”, “Put the PDFs in a folder called Invoices”, “Rename these photos Trip 1, Trip 2…”, “Delete the
screenshots”. It sees every file, also those off the screen.

- The first time, macOS asks whether Hover may control Finder, as for [spreadsheets](#spreadsheets).
- A file is never replaced, and a deleted one goes to the Trash.
- Before it deletes, or moves or renames more than 5 items, Hover asks and waits for your yes.
- Names, sizes and dates go to the model, not what the files hold. Hidden files, and the folders of macOS and of apps, are
  left alone.

## Apps worked without clicking

In Calendar, Reminders, Notes, TextEdit, Mail, Contacts, Photos, Shortcuts, Music and Spotify, Hover uses the app's own scripting
interface when it can, in front as in the background. [Numbers and Excel](#spreadsheets) and [Finder](#files-in-finder) work the same way. It reads what is off the screen, and adds an event, a reminder or a note without clicking.

- macOS asks once for each app whether Hover may control it. If you refuse, Hover works with the screen.
- What it reads there goes to the model, as screenshots do.
- It writes a mail as a draft and never sends it that way. It adds no guest to an event, and deletes nothing.
- In the background, a new document is saved in your Documents folder. In front, Hover types in the document you see.
- Repeating events can be missing from what it reads in Calendar.
- In Photos it searches and makes albums, but does not see the pictures.
- A shortcut can do anything, so Hover asks before it runs one.

## Window controls and app preferences

During a desktop task Hover checks the native macOS Accessibility control under a proposed
click when one is available. The first lookup overlaps local text recognition. After the pointer
moves and any confirmation finishes, the same control must still be there. A correction can target a unique nearby
control with the requested label in the same window. Hover checks the corrected
coordinates, including the risk assessment and final identity check. Custom canvases and other
areas without supported controls keep the visual path. A reference such as “this button” or
“cette case” can include the label under the pointer from the current app. Launch with
`-hybridControls NO` to disable this additional desktop check.

Choose **Background Task…** from the app or Dock menu to work in a single unminimized window
of a background app. Pick the app and window, then type a request. Hover can set a named
text field, press a button, or change a toggle through Accessibility. Keep the target app in
the background. Hover requests one approval per change by default. **Cancel**, a review
timeout or switching to the target app stops the task. Use **Stop Hover** to stop manually.
An action already delivered to the app can still take effect. Check the window before retrying.

The optional checkbox exception applies only to a unique, explicitly named checkbox with a known
state, a matching single instruction in English, and strong model evidence. The option
starts off for every task. Text edits and ordinary buttons always need review. The planner has
no global keyboard, clipboard, pointer or screenshot tools. If it loses track of the window, finds
an ambiguous control or cannot observe an effect, it stops. An app may itself open a dialog or
come to the front. Large or custom interfaces may be unsupported.

Use **App Preferences…** to save a short presentation preference for one running app. Clear the
field and save to delete it. Notes are local plain text under
`~/Library/Application Support/Hover/AppPreferences/` and accompany model requests for the
matching app. Leave private information out. Hover only saves notes that you enter.

See [the repeatable native and model checks](../bench/hybrid/README.md) for measurements and limits.

## Things that move by themselves

**Waiting.** Ask Hover to do something when a download, an export or a build ends. It watches that part of the
window on your Mac, for up to an hour, without calling Holo, and goes on when the text appears or the
movement stops. You can work in another app meanwhile: Hover looks at the watched window by itself, even
partly behind others or moved, and reads its text when it is done. Leave a corner of it visible: browsers and other apps stop
drawing a window that is entirely covered, so nobody can tell what goes on in it. Hover then says so, and goes on
when a corner shows again. The same goes for a window that is minimized or on another desktop. In a browser, keep the same tab in front.
Your Mac stays awake while Hover waits. If you lock it or close it, Hover looks again once it is open.

**Reacting.** When something moves by itself and must be followed, lined up with or avoided, Holo is too slow to choose each
key: about a second per look. It points at the things that matter and writes a few lines of code once, then
your Mac follows them and presses the keys many times a second. This needs *Holo may make tools*
([`makesTools`](configuration.md#preferences), off by default), since that code runs in the same sandbox as the tools Holo makes.

It follows what glides, not what jumps from one square of a board to the next: there, Holo goes on at its own pace.

It presses only the arrows, space, and W A S D, plus Return to start. It stops as soon as you touch the mouse
or the keyboard, speak, or open another app, when a text field takes the focus, when nothing moves any more,
or after five minutes at most. It follows things by their colour: a photo, a 3D scene or a thing of the same
colour as its background are out of reach.

## Multi-step requests and verification

Each decision after the first receives a short task reminder with the remaining context,
the latest user correction, the step count and the previous action's status. The reminder is
added only to the outgoing observation. A new task has its own state.
The reminder uses no additional model call.

Hover pastes what it copied itself, or what you ask it to paste (“paste it here”, “colle ce que j’ai copié”).
Anything else on the clipboard stays there. If the content is marked as hidden by a password manager, or looks like a
password or a key, a window asks you first, and the model is not shown it. Pasting is recognised for ⌘V, with Shift or
Option too, and for a click on a control named Paste or Coller.

Shortcuts follow the keyboard layout in use, read at each key press: on a French keyboard ⌘A is sent on the key
that gives “a”. A shortcut the layout cannot send, or that would arrive as quit, close, log out or a screenshot, is
refused with an error.

Foreground writes use the active app and the editable Accessibility element. A change of
field or window interrupts input. An unreadable or conflicting destination can prevent
typing, including in custom editors that do not expose an editable field. In a browser page, or the window of
an app built on Chromium (Spotify, Slack, Notion), that cannot be read, and in Google Docs, Slides and Sheets, which draw their own text, `write` types at the
caret after Hover's own click in the page. The model is told that the text could not be read back.
Replacing the whole text there is refused, and nothing is ever typed in a password field. The local driver
compares the expected text and the observed value, then checks again before a requested
Return. It never automatically repeats an unconfirmed edit. A matching value does not
confirm submission. In a chat or a comment, where Return sends, the lines of a text are
separated with Shift+Return, so it stays one message. For a native switch Hover also reads its state after the click.
Zoom and drag require a fresh view before the next dependent action.

A separate Holo call checks the requested outcome against the latest screenshot, the previous
screen when available, and task-local observations. It runs before recognized conditional
decisions and at the end of a task with flagged actions, edits or sensitive shortcuts.
Conversation, ordinary navigation, scrolling and verified typing into recognized search fields
skip that final check.
Unconfirmed writes, unreadable switch changes and spatial actions with no observed effect
can also trigger the final check.
A verifier can only classify evidence. It has no desktop controls. A missing verdict or a changed
frame withholds confirmation. An action whose conditions are not confirmed is not executed. Holo can look
again, take another step or report the blocker. The task stops once the conditions have been contradicted five times or
left unclear ten times (four in all with `thinking` set to `auto` or `off`), or after eight checks on a screen that keeps changing. This adds inference time and uses the configured Holo service.
Local shortcuts and direct questions without actions keep their existing paths.

The model derives task-specific decisions from the request and visible evidence. Repeated work
uses the same tools and verifier as other tasks. The text of earlier screens,
read on this Mac, stays with the steps it was read at. Observations can be truncated, stale or inaccurate. They cannot
establish an exhaustive count or prove that a remote change succeeded. The user must specify any
consequential choice, including consent. The banner detector is available for diagnostics only.
See the [verification tests](../bench/steps/README.md#checking-outcomes).
