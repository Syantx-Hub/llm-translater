# 8. Captions and the overlay

What you'll learn: how to draw on top of everything on macOS without stealing clicks, and
why the preview and the real overlay share one view.

## Concepts

**A floating, click-through window.** An `NSPanel` at `.screenSaver` level sits above
full-screen video; `ignoresMouseEvents` passes clicks through; `.canJoinAllSpaces` +
`.fullScreenAuxiliary` make it appear on every Space, including full-screen apps.

**One source of truth for rendering.** If the preview is drawn by different code from the
overlay, they drift apart. Render both with one view and scale it.

## How Subtitler does it

- `OverlayPanel`: borderless, non-activating, never key or main.
- `OverlayController` sizes it to the screen with the mouse pointer (minus the notch) and
  re-picks the screen when displays, Spaces or the front app change (not when Subtitler
  itself comes forward: clicking its window on another screen isn't the video moving). The panel covers
  the whole screen, so moving captions only re-lays out SwiftUI.
- `CaptionSlot.slots(...)` decides what's on screen: `lineCount` boxes (default 1). The
  bottom box has a fixed identity: live words and then the finished line appear *in the
  same box*, in the same style, so nothing jumps.
- `CaptionLayer` is used by both the overlay and the Captions window preview; the preview
  passes `scale = previewWidth / screenWidth`.
- `CaptionStyle` persists every setting (`caption.*`): font, weight, size, spacing,
  colours, edge (shadow or outline), background, position, offset, width, line count,
  show original (off by default), learning layout, clear-after.
- **Learning layout** (`originalOnTop`, with "Show original"): the spoken words are the big
  line and the translation the small one under it, for learning the spoken language. Each
  line uses the font for its own language (`originalLanguage`), so a Burmese or Chinese
  original gets the right one.
- Font "Automatic" = Noto Sans Myanmar for Burmese (shapes stacked consonants correctly),
  system font otherwise. Both ship with macOS.
- `SampleCaptions` has lines in every language so the preview shows real scripts.
- The same `CaptionLayer` also powers the small preview in the panel and the tour
  (`CaptionPreview` in `UI/Explain.swift`): choosing a mode replays a few seconds of what
  that mode shows (words arriving for Transcribe, whole sentences for Translate, lines on a
  running clock for Subtitle file), in your caption style.

## Transcript window

For studying, like a language-learning player's sidebar, but for any player since it
works from what the Mac plays:

- `AppState.transcript`: every line of the session (live, or the file's lines in Subtitle
  file mode) with when it was spoken. Kept after Stop, cleared on the next Start; capped at
  1000 lines.
- `AudioHistory`: the last 3 minutes of captured audio in a ring buffer, **in memory only**,
  never written to disk; cleared on Start. Samples are timed by when they arrive, like
  `SpokenSpan`, so a line's span picks out its audio. A gap in delivery is filled with
  silence so older audio keeps its time.
- `ClipPlayer`: plays a line again at normal speed or 0.7× (same pitch). The capture leaves
  out the app's own sound, so a replay isn't transcribed again.
- A line cut from longer speech has no start of its own; it's taken to begin where the
  previous line ended, but no earlier than its words take to say (about 12 characters a
  second, 3–12 s).

### Looking up a word

Click any word of a line's original (`WordLinks`; the translation stays selectable for
copying). The panel at the bottom (`WordPanel`, state in `WordLookup`) shows:

- **Its dictionary form** ("ging" → "gehen") from macOS's Natural Language lemmas, for the
  languages macOS has them for (English, German, French, Spanish, Italian, Portuguese,
  Russian, …). Words are split by `NLTokenizer`, which also splits Chinese, Japanese and Thai.
- **Its dictionary entry**, offline, from the dictionaries turned on in the Dictionary app
  (`DCSCopyTextDefinition`, dictionary form first, then the word as written). macOS ships
  free bilingual ones (German–English, French–English, Japanese–English, …) that are turned
  on in Dictionary › Settings; with none for the language the panel says so and opens the
  app. "Dictionary" opens the full entry there.
- **What it means in this sentence**, only when asked ("Explain in this sentence"), written
  in the captions' translation language. It uses the session's translator when it's an LLM
  (`WordExplaining`: Gemma, or a cloud model, which is sent the sentence and the word), so
  only while subtitles translate (not in Transcribe mode); MADLAD can't explain. Gemma takes
  the same queue as the translations, so captions wait a few seconds meanwhile, and the next
  line re-reads its whole prompt (the explanation replaced it in the model's cache) — fine
  while paused, the way it's meant to be used. A cloud explanation counts against the
  provider's free requests like a translation, and waits its turn in the rate limit.
  Right-click a line to copy it. A small model's grammar notes can be wrong; the dictionary is the
  reference.

### Pausing the video (any player)

- `PlayerControl.playPause()` posts the keyboard's play/pause key; macOS hands it to the
  app that's playing (a browser tab, IINA, VLC, QuickTime, Music). Posting keys to other
  apps needs the **Accessibility** permission, asked for when you first turn auto-pause on
  (or press ⌃⌥K). macOS grants it as control of the whole Mac; the app only ever
  posts this one key, hard-coded.
- The key toggles; it can't say "pause". So it's only sent while sound is heard
  (`AudioHistory.hearsSound`: audio in the last half second that isn't digital silence).
  So it never wakes Music when nothing plays. It hears every app, though: with your video
  paused and music playing, the key goes to whichever app macOS thinks is playing.
  After a pause it waits 1.5 s before sending another, while the sound dies away.
- **Pause after each line** (`AppState.autoPause`, Transcript window): live, the video
  pauses when a line arrives, so a little after it was said (recognition takes a moment);
  replay the line from memory. Following a subtitle file, it pauses exactly when the
  file's line ends — only a line that played to its end, not one skipped by a seek, and
  never twice for the same line.
- Shortcuts from any app (`HotKeys`, Carbon hot keys, no permission needed):
  ⌃⌥R pause and hear the last line again, ⌃⌥S the same slower, ⌃⌥K play/pause,
  ⌃⌥P pause after each line on/off.

## Try it

```sh
app/build/Subtitler.app/Contents/MacOS/Subtitler --snapshot /tmp/ui && open /tmp/ui
```

Renders every window and the overlay, light and dark, offscreen.

## Code map

- `app/Sources/Subtitler/Overlay/`: `OverlayController`, `SubtitleOverlayView` (`CaptionSlot`, `CaptionLayer`), `CaptionStyle`, `SampleCaptions`
- `app/Sources/Subtitler/UI/CaptionsView.swift`: settings + live preview
- `app/Sources/Subtitler/UI/TranscriptView.swift`, `Audio/AudioHistory.swift`, `Audio/ClipPlayer.swift`, `Audio/PlayerControl.swift`: the Transcript window, replay, auto-pause and shortcuts
- `app/Sources/Subtitler/Translation/WordLookup.swift`: word splitting, dictionary forms and entries, and LLM explanations
- Tests: `CaptionStyleTests`, `CaptionSlot` tests, `AudioHistoryTests`
