# Handoff: Polyglot — Bilingual Language Learning Video Player

## Overview

Polyglot is a desktop app for language learners who want to watch video content (saved files, YouTube, IPTV, live streams) with **dual subtitles** — target language on top, native gloss below — where every word is clickable for instant lookup and one-tap saving to a spaced-repetition deck. Think mpv meets Anki, with a language-learning-first UI.

---

## About the Design Files

The files bundled here are **hi-fi HTML/React prototypes** — design references showing intended look, layout, and interactive behavior. They are **not** production code to ship directly.

Your task is to **recreate these designs in a real desktop app** using the stack that best fits the project. The recommended stack is:

| Layer | Choice |
|---|---|
| App shell | **Tauri** (Rust backend, React/TS frontend) |
| Video engine | **libmpv** (embedded, IPC-controlled) |
| ASR | **NVIDIA NeMo Parakeet-TDT-1.1B** (FR/ES), **Whisper-large-v3** (AR) |
| Word alignment | **WhisperX** |
| Translation | **NLLB-200** (local) |
| SRS | **FSRS** algorithm |
| Dictionary | Wiktionary dumps (kaikki.org JSON) |
| IPTV | M3U playlist → libmpv |
| YouTube | yt-dlp → libmpv |

If no existing codebase exists, start fresh with Tauri + React + TypeScript.

---

## Fidelity

**High-fidelity.** These are pixel-precise mocks with final colors, typography, spacing, and interactions. Recreate the UI pixel-accurately using the production stack's component system.

---

## Design Tokens

### Colors
```
--bg:       #0B0B0D       /* near-black warm neutral — app background */
--bg-1:     #101013       /* sidebar, rail backgrounds */
--bg-2:     #15151A       /* nested panels */
--bg-3:     #1B1B22       /* elevated cards */

--line:     rgba(255,255,255, 0.06)   /* default border */
--line-2:   rgba(255,255,255, 0.10)   /* slightly elevated */
--line-3:   rgba(255,255,255, 0.16)   /* interactive borders */

--ink:      #E8E6E3       /* primary text */
--ink-2:    #B5B4B8       /* secondary text */
--ink-3:    #8B8A8E       /* tertiary / muted */
--ink-4:    #56555A       /* disabled / placeholder */
--ink-5:    #3A393E       /* very subtle */

--accent:   oklch(0.74 0.06 240)      /* Graphite — default. Swappable. */
/* Palette options: */
/* Sapphire  oklch(0.72 0.13 245)  #5A8CD9 */
/* Amber     oklch(0.78 0.13 70)   #D6A05B */
/* Jade      oklch(0.74 0.11 158)  #5DAE8B */
/* Violet    oklch(0.72 0.13 305)  #A37AD8 */
/* Ember     oklch(0.68 0.18 28)   #D86C4D */

--warn:     oklch(0.78 0.12 65)    /* amber warnings */
--good:     oklch(0.78 0.11 155)   /* green success / easy */
--live:     oklch(0.66 0.18 25)    /* red-orange live indicators */
```

### Typography
```
--sans:   'Geist', ui-sans-serif, -apple-system, BlinkMacSystemFont, sans-serif
--mono:   'Geist Mono', ui-monospace, SFMono-Regular, Menlo, monospace
--arabic: 'Noto Naskh Arabic', serif

font-feature-settings: "ss01", "cv11", "calt"
-webkit-font-smoothing: antialiased
```

### Spacing / Shape
```
--radius:  10px     /* default card radius */
shadows:   0 1px 0 rgba(255,255,255,.04) inset, 0 24px 60px -20px rgba(0,0,0,.6)

Min app width: 1180px
Sidebar width: 220px
Right rail (player): 340px
```

---

## Screens / Views

### 1. Library (`/library`)

**Purpose:** Browse and launch saved video content. Default landing screen.

**Layout:**
- Full-height scrollable content area (sidebar excluded)
- Header: 24px padding, title "Saved videos" (`font: 600 24px Geist, letter-spacing: -.02em`), right-aligned action buttons + search input
- Sticky filter strip below header: source pills → language pills → type pills → sort control + grid/list toggles. `border-bottom: 1px solid var(--line)`, `background: var(--bg)`, `z-index: 5`
- "Continue watching" shelf: 4-column fixed grid, shown only when lang/type/search filters are all = "all"
- "All titles" shelf: `auto-fill` grid, `minmax(212px, 1fr)`, `gap: 18px`

**Video card (212px min-width):**
- Thumbnail: `aspect-ratio: 16/9`, `border-radius: 8px`, striped gradient SVG placeholder (no real artwork). Overlay on hover: play button (32×32 circle, white bg, dark icon) + action icons bottom-right. Progress bar: 3px bottom edge, accent color fill.
- Title: `font: 600 13.5px Geist`, `color: var(--ink)`, nowrap + ellipsis. Arabic titles: `dir="rtl"`, Noto Naskh Arabic
- Subtitle line: `font: 400 11.5px Geist`, `color: var(--ink-3)`
- Lang chip (top-right of metadata): colored dot + 2-letter code

**Badges:** NEW (accent tone), WATCHED (default tone) — `font: 500 9.5px Geist Mono`, uppercase

---

### 2. Player (`/player/:id`)

**Purpose:** Watch video with live dual subtitles; look up words; save to deck.

**Layout:** Full height, flex column.
- **Top bar** (44px): breadcrumb path + title, right-aligned lang chips + PiP/Full buttons. `border-bottom: 1px solid var(--line)`
- **Main split:** flex row
  - **Left (flex: 1):** video stage + subtitles + transport bar
  - **Right rail (340px):** tabbed panel — Engine / Words / Notes

**Video stage:** `background: #000`, flex center. Placeholder frame shows film-grain gradient. ASR model badge top-left, loop badge top-right when active.

**Subtitle layouts (user-switchable):**
- **Stacked (default):** below video, `padding: 24px 28px`. Previous line at 42% opacity. Active line has a 3px left accent bar. Target language: `font: 500 28px Geist, color: var(--ink)`. Native gloss: `font: 400 17px Geist, color: var(--ink-3)`. Arabic: `dir="rtl"`, Noto Naskh Arabic, 28px.
- **Overlay:** centered bottom, semi-transparent pill, `text-shadow: 0 1px 8px rgba(0,0,0,.85)`, target 30px / native 17px
- **Reader:** full-height scroll panel, each line is a clickable row; active line has accent left-border + soft accent bg tint

**Word tokens:** every word in target-language line is clickable. Hover: `background: color-mix(in oklch, var(--accent) 18%, transparent)`. Click → dictionary popover (320px wide, `backdrop-filter: blur(16px)`). Saved words: accent underline.

**Dictionary popover fields:** word (18px bold), POS + lemma (10.5px mono), gloss (14px), definition (12.5px), example (italic quote block with accent left-border). Action row: "Save to deck" (primary), "Conjugate", "Listen".

**Transport bar:** scrub track with subtitle-line tick marks, time display (Geist Mono), control row:
- Back 10s, Prev line, **Play/Pause** (40px circle, white bg), Next line, Fwd 10s
- Divider → Loop toggle (active state: accent border), Speed selector (dropdown with pitch-preserve label: 0.5×, 0.75×, 1.0×, 1.25×, 1.5×)
- Divider → Volume + mini bar
- Right-aligned: "LINE N / TOTAL" mono label

**Right rail — Engine tab:**
- Model: LED + model name pill (accent tint)
- Language hint, vocabulary, backend device, VRAM progress bar (tiny 60px), latency (green mono)
- Translation, alignment model pills
- Confidence threshold value
- Live monitor: streaming status, waveform SVG (48 bars, accent fill for past, dim for future), WER + VAD labels
- Buffer knobs: window, chunk, beam size

**Right rail — Words tab:** filter input + scene vocabulary list — token + gloss/pos per row, "+" save button or checkmark if already saved.

**Right rail — Notes tab:** bookmark list (timestamp + note text), quick-capture textarea.

---

### 3. Live (`/live`)

**Purpose:** Watch IPTV channels, YouTube Live, radio, or screen capture with live rolling subtitles.

**Layout:** Header + tab bar + horizontal split (360px channel list | flex-1 preview).

**Tabs:** IPTV · YouTube Live · Radio · Screen/Mic

**IPTV channel row (360px list):**
- 44×44 logo placeholder (gradient, 2-letter abbrev), channel name + now-playing text, LIVE badge (red-orange LED + "LIVE"), viewer count
- Category filter pills strip above list, M3U filename + Reload at bottom

**Live preview (right):**
- Video stage with HUD: LIVE badge, signal quality, buffer lag, viewer count
- Rolling caption strip (bottom): 4 lines, oldest at 22% opacity, newest full. Each line: timestamp (mono, accent if live) | target sentence | native gloss | confidence bar (36px track, green/amber/red by threshold). Partial/live line has blinking cursor.
- Bottom bar: "Watch fullscreen" (primary dark button), Captions toggle, Record from now, EPG next-up

**Radio view:** centered layout, 80×80 icon, waveform SVG (120 bars), caption scroll panel below.

**Screen capture view:** centered empty state with dashed border, camera icon, "Start screen capture" primary button.

---

### 4. Decks (`/decks`)

**Purpose:** Browse saved vocabulary; launch review session.

**Layout:** scrollable page. Header with "Review N due" primary CTA top-right.

**SRS stat strip:** 5 cards — New (ink-2), Learning (amber), Review (accent), Mature (green), Streak. Each: `80px min-width, padding: 10px 14px, background: var(--bg-1), border: 1px solid var(--line), font: 600 18px`.

**Table:** 7-column grid (`1.6fr 1.4fr 60px 1.6fr 100px 110px 40px`). Columns: Token/Phrase, Gloss, Lang, Source, SRS chip, Added, chevron. `border-radius: 10px`, `background: var(--bg-1)`.

**SRS chips:** NEW (default), LEARNING (amber), REVIEW (accent), MATURE (green), PHRASE (default). All uppercase mono 9.5px badges.

---

### 5. Review (`/review`)

**Purpose:** Flashcard session for due items. FSRS algorithm drives intervals.

**Layout:** Full height, flex column. No sidebar content — just top bar + card area.

**Top bar:** "End session" ghost button | progress bar (full-width, 3px accent fill, animated) + fraction counter + session tallies | card type picker (Recognize / Cloze / Listen segmented control)

**Card (max-width 720px, centered):**
- Meta strip: SRS chip + lang chip + card-type badge + "Show context" toggle
- Front panel (`background: var(--bg-1), border-radius: 14px`):
  - Prompt label (10px mono, uppercase)
  - **Recognize mode:** token at `font: 600 56px Geist` (Arabic: Noto Naskh Arabic, `dir="rtl"`)
  - **Cloze mode:** source sentence with blank (`border-bottom: 2px solid accent`, accent "?" placeholder)
  - **Listen mode:** large play circle (80×80, accent tint), 32-bar waveform, "0.75×" speed label
  - Action row: "Pronounce" + "Replay clip" ghost buttons
- Back panel (revealed on Space/click):
  - Gloss `font: 600 26px Geist`, lemma `font: 500 12px Geist Mono`
  - Info chips: POS, frequency band, CEFR level
  - (Verbs only) Conjugation strip: 3×2 grid, person (mono ink-4) + form (sans ink), inside tinted block

**Source context strip** (below card — the video-learning differentiator):
- 2-column layout: `180px thumbnail | flex-1 sentence`
- Thumbnail: clip placeholder with play button overlay, timestamp + "±3s LOOP" label
- Sentence: source label (mono ink-4), original sentence with saved token highlighted (`background: accent 18% tint, border-bottom: 1.5px accent`), native translation below

**Rating row (4 columns, appears after reveal):**
- Again `<1m` (live/red), Hard `8m` (amber), Good `1d` (accent), Easy `4d` (green)
- Each: `padding: 14px 12px, border-radius: 10px`, label + Kbd chip + next-interval sub-label
- Keyboard shortcuts: 1/2/3/4

**Session end screen:** centered card, checkmark (green circle), accuracy %, streak, 4-stat breakdown grid, "Review more" + "Back to decks" buttons.

---

### 6. Settings (`/settings`)

**Layout:** fixed left nav (220px) + scrollable content area.

**Left nav items:** Transcription · Translation · Subtitles · Dictionaries · Library & sources · Compute · General. Active item: `background: rgba(255,255,255,.05), color: var(--ink)`. Inactive: `color: var(--ink-3)`.

**Transcription section (the showcase):**
- Language tab bar (FR · AR · ES) — selects model list
- Model cards (radio-select): model name mono, vendor, size, recommended/streaming badges. Selected: accent border + soft tint.
- Settings rows: 2-column grid `(1fr 280px)`. Left: label + hint text. Right: control (slider, segmented, toggle, pill).
  - Confidence threshold: range slider, accent fill, white thumb, value shown as `XX%`
  - Beam size / Chunk size: segmented pill controls
  - VAD toggle: 34×18 pill, accent fill when on, white dot animates left↔right
  - Device: CUDA / MPS / CPU segmented
  - VRAM ceiling: range slider
  - Precision: fp32 / fp16 / int8 segmented

---

## Interactions & Behavior

| Trigger | Behavior |
|---|---|
| Click thumbnail in Library | Navigate to Player screen |
| Click word token in subtitle | Open dictionary popover (centered on stage) |
| "Save to deck" in popover | Add to savedSet; word gets accent underline + check in Words rail |
| Click line in Reader transcript | Seek player to that timestamp |
| Loop toggle | Visual badge on video; transport shows "A→B LOOP · LINE N" |
| Speed selector | Dropdown opens above button; selected option shows checkmark |
| "Review 14 due" in Decks | Navigate to Review screen |
| Space in Review | Reveal card back |
| 1–4 keys in Review | Rate card; advance to next; tallies update live |
| Esc in Review | Exit to Decks |
| Rate last card | Show session summary "done" state |
| Click channel in IPTV list | Load preview on right |
| "Watch fullscreen" in Live | Navigate to Player screen |
| Tweaks panel | Swapping palette updates `--accent` CSS var on `:root` immediately; subtitle layout toggles between stacked/overlay/reader; confidence threshold feeds into caption confidence coloring |

### Animations
- Card flip (back reveal): `captionIn` — `opacity: 0 → 1, translateY(4px → 0), 0.18s ease-out`
- Rating button hover: `background: color-mix(accent 18%)` transition `.12s`
- Progress bar: `transition: width .25s`
- LED pulse: `opacity .55 → 1 → .55, 1.4s ease-in-out infinite`
- Caret blink (live captions): `opacity 0 → 1, 1s infinite`

---

## State Management

```
app.screen             'library' | 'player' | 'live' | 'decks' | 'review' | 'settings'
app.filter             { lang, type, source, q }
app.savedSet           Set<string>  — word tokens saved to deck
tweaks.palette         'graphite' | 'sapphire' | 'amber' | 'jade' | 'violet' | 'ember'
tweaks.layout          'stacked' | 'overlay' | 'reader'
tweaks.dimUnderlay     boolean
tweaks.confidenceThreshold  0.0–1.0  (default 0.6)
player.currentLineIdx  integer — current subtitle line
player.playing         boolean
player.speed           0.5 | 0.75 | 1.0 | 1.25 | 1.5
player.looping         boolean
player.popover         { word, anchor } | null
review.idx             integer — current card index
review.revealed        boolean
review.cardType        'recognize' | 'cloze' | 'listen'
review.counts          { again, hard, good, easy }
live.activeChannelId   string
live.tab               'iptv' | 'youtube' | 'radio' | 'capture'
```

---

## Assets

- **Fonts:** Geist Sans + Geist Mono (Google Fonts or local via npm `geist`), Noto Naskh Arabic (Google Fonts — required for Arabic RTL content)
- **Icons:** All inline SVG line icons (24×24 viewBox, stroke-based, 1.5 stroke-width). No icon library dependency — all drawn inline. See `atoms.jsx` for the full set (~40 icons).
- **No images:** all video thumbnails are programmatic gradient + striped SVG placeholders. In production, replace with real poster art from the media file's embedded metadata.

---

## Files in This Bundle

| File | Contents |
|---|---|
| `player.html` | Entry point HTML, loads all modules |
| `data.jsx` | Mock library items, subtitle script, dictionary, deck items, IPTV channels, radio stations, palettes |
| `atoms.jsx` | Shared primitives: `ThumbPlaceholder`, `LangChip`, `Badge`, `Icon`, `LED`, `IconBtn`, `Btn`, `Kbd` |
| `subtitles.jsx` | `SubtitleStacked`, `SubtitleOverlay`, `SubtitleReader`, `WordPopover`, token renderer |
| `library.jsx` | Library screen with grid cards, shelves, filters |
| `player-screen.jsx` | Player with transport, ASR rail, words/notes rail |
| `live-screen.jsx` | IPTV list + preview, YouTube, Radio, Screen capture |
| `decks-screen.jsx` | SRS deck table + stats |
| `review-screen.jsx` | Flashcard session (recognize/cloze/listen), source context, rating |
| `settings-screen.jsx` | ASR engine settings, model picker, compute knobs |
| `app.jsx` | Root shell, sidebar, screen router, Tweaks panel wiring |
| `tweaks-panel.jsx` | Tweaks protocol component (starter — don't ship as-is) |

---

## Developer Notes

1. **Start with the sidebar + router.** All screens are independent — build Library first, then Player, then Live. Review and Decks are simple data tables + card UI.

2. **libmpv integration is the crux.** Embed mpv as a render surface inside your Tauri window. Drive it via the mpv IPC socket (JSON protocol). All transport controls in `player-screen.jsx` map 1:1 to mpv commands (`set_property pause`, `seek`, `set_property speed`, etc.).

3. **Subtitle word-level alignment.** The `tokens` array on each subtitle line (see `data.jsx`) is produced by WhisperX forced alignment in production. Each token needs a `{ word, start, end }` tuple — that's what makes per-word hover/click work accurately.

4. **RTL.** All Arabic text nodes need `dir="rtl"` on their container, not just `font-family`. Test the library grid, player subtitles, and deck table with Arabic content early.

5. **Confidence coloring.** The confidence threshold from Tweaks (default 0.6) gates caption line color: below threshold → `var(--warn)`, above but < 0.85 → `var(--ink-2)`, ≥ 0.85 → `var(--good)`. Wire this to real ASR confidence scores from Parakeet's output.

6. **FSRS.** The rating buttons (Again/Hard/Good/Easy) need to call the FSRS scheduler with the card's current stability/difficulty state to compute the real next review interval. The intervals shown (`<1m`, `8m`, `1d`, `4d`) are mocked — replace with `ts-fsrs` or a Rust FSRS crate.

7. **Tweaks → real preferences.** In production, replace `useTweaks()` (prototype persistence) with your app's settings store (e.g. Tauri's `tauri-plugin-store` or a SQLite preferences table).
