# 5. The live pipeline and latency

What you'll learn: where lag comes from in a speech → text → translation system, how to
measure it, and the scheduling tricks that hide model time.

## Concepts

**Latency budget.** Lag is a sum. Measure each part before optimizing; the biggest part is
usually not where you'd guess.

**Speculative work.** Start the expensive work *before* you know you need it (when the
speaker merely pauses). If the guess was right, the result is ready; if not, cancel it.

**Backpressure.** If new work arrives faster than you can process it, don't queue it all,
or lag grows forever. Keep only the newest draft; always process finals.

**Ordering.** Parallel work finishes out of order; the output must not.

## How Subtitler does it

`SubtitlePipeline` is an actor. Inputs from the segmenter: `submit(.partial)` /
`submit(.final)`. From Apple Speech: `submitVolatile`, `submitFinal`. Outputs:
`.draft`, `.line(original, translation, latency)`, `.detectedLanguage`, `.error`.

### Where the lag goes (M2, Whisper fast + MADLAD Q4)

| Step | Time |
|---|---|
| Notice the pause (VAD) | ~0.12 s |
| Audio arrives (100 ms chunks) | ~0.25 s |
| Whisper decode | ~0.6 s (1.0–1.2 s plain Turbo) |
| Translation | ~0.5 s per sentence |
| **Total after speech ends** | **~1.5 s** (was 3–4 s before these changes) |

### Draft reuse (the main trick)

```mermaid
sequenceDiagram
    participant Seg as Segmenter
    participant P as Pipeline
    participant ASR as Whisper
    participant MT as Translator
    Seg->>P: pause draft (+120 ms of silence)
    P->>ASR: transcribe draft
    ASR-->>P: "Where have you been?"
    P->>MT: translate it in the background
    Seg->>P: final (+480 ms, only silence added)
    Note over P: final = draft + silence → reuse text and translation
    P-->>P: emit line
```

If `final.count - draft.count <= trailingSilence`, the draft heard every word, so Whisper
and translation are both skipped for the final. A pause draft that finishes *after* the
final arrived is still recorded (the common case: decode ~0.6 s, final arrives 240–580 ms
after the pause). Drafts carry an **utterance generation**; stale ones are dropped.

### Scheduling rules

- Finals always run, in order. Only the newest draft is kept.
- One decode at a time. A pause cancels a draft that's decoding (it's stale now); a final
  cancels a regular draft but lets a pause draft finish (it'll reuse it).
- Translations of finals form a **chain**: each task awaits the previous, so lines appear
  in speech order while the next line is already being transcribed.
- `cancel()` stops everything when the session ends.

### Translate mode: finished sentences only

Burmese, Korean and Japanese put the verb last, so half a sentence can't be translated
well, and showing the original words while waiting mixes languages. So in translate mode
**no live words are shown**. The wait isn't wasted: `stableSplit` cuts what's been heard
into *complete* sentences/clauses (a clause needs a comma/semicolon and ≥3 words) and an
unfinished tail; the complete part is translated in the background. Translations are
cached **per sentence** (64 entries), so the final only translates what's new.

In transcribe mode, live words are shown and replaced in place by the finished line.

**A pause mid-sentence doesn't split the translation.** The segmenter ends an utterance
after 480 ms of quiet, and film dialogue pauses longer than that inside sentences. Half
a sentence translates badly and flashes by as its own line, so when translating, a line
that doesn't end a sentence is **held** for its continuation and the two are translated
as one (`commit` → `held`). It's released after 1.2 s without speech, or 3 s in any case.
Whisper and Apple Speech both put a full stop on every piece, so in English a last word
no sentence ends on ("that", "the", "and", "I"…) also marks a fragment, and the false
stop is dropped when joining. Measured with a `say` clip ("Frank, I told you that
[0.8 s] we are not doing this again."): one line with both recognizers, where it used to
be two.

**Transcribing works the same way.** A piece cut by a pause is held too, and the words
that follow are shown after it, so the box grows ("Are you" → "Are you ready?") instead of
blanking and starting over; the wait runs from the first piece and the line stops growing
at about 80 characters. Apple Speech runs with `.fastResults` here: without it, results
came in bursts about every 4 s (late, then a rush of words), with it about every second.
"Are you ready" showed at 4.8 s instead of 7.8 s on the *Tears of Steel* clip, at some cost
in accuracy ("How's it" → "Has it"); Translate keeps the slower, more accurate results.

**Apple revises words it has already sent** ("Of you're ready." becomes "Of course you're
ready."). The part already shown was tracked by character count, so a revision cut the
next line in the wrong place and scraps like "e ready." flashed up as lines. The shown
part is now kept as text and found again by its last word.

**Context.** The last 6 lines go to the translator (MADLAD ignores them). An LLM gets
the whole line in one request instead of sentence by sentence, and Gemma remembers what
it translated, so the next line sees earlier translations too.

**No blinking.** When words just spoken turn into a line, they stay on screen (up to
2.5 s) until the line arrives, instead of dropping back to the previous line or to
nothing. The *Clear after* timer restarts with every caption update, so a caption never
clears while someone is still talking.

### Apple Speech specifics

Apple sometimes keeps a paragraph in one phrase. When a volatile result has a punctuated
sentence followed by more speech, that sentence is committed at once (`commitEarly`);
the final only adds what's left. Committed text is tracked by character count. When
Silero sees the speaker pause, `speakerPaused` commits without waiting for Apple's final.

### Sentence splitting

- After `. ! ?` only when followed by whitespace ("3.5" stays intact).
- Latin pieces < 4 characters join the next ("Mr. Kim").
- After `。！？` and Burmese `။` even without a space.

## Try it

```sh
say -o /tmp/test.aiff "Where have you been all night? I waited for hours. Nobody called me."
SUBTITLER_TRACE=1 app/build/Subtitler.app/Contents/MacOS/Subtitler \
  --file /tmp/test.aiff --source en --target my --realtime
```

Look for `reused draft` in the trace and the `lag` printed per line. Mix in background
noise (e.g. with `ffmpeg -filter_complex amix`) and compare.

## Code map

- `app/Sources/Subtitler/SubtitlePipeline.swift`: everything above; `Trace` for `SUBTITLER_TRACE`
- Tests: `SubtitlePipelineTests` (reuse, order, cancel, stableSplit, early commit)

## Further reading

- "Turning Whisper into Real-Time Transcription System" (LocalAgreement): https://arxiv.org/abs/2307.14743
