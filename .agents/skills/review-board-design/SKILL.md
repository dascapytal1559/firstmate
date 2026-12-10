---
name: review-board-design
description: Load before writing or revising the page of a Lavish review board by hand, as a worker or as firstmate. Boards generated from a fixed template (Bearings, /lavish-url snapshots) keep their own look.
user-invocable: false
metadata:
  internal: true
---

# Review board design

This is the captain's house look for Lavish review boards: a page designed for its own subject, showing the same information a board always showed.
It is the specific look the captain asked for, so it replaces Lavish's own design fallback (the Tailwind and DaisyUI that `lavish-axi design` offers); when Lavish asks which design source you used, name this guide.
It governs only the board's own page.
Lavish's annotation, conversation panel, rounds and worker hookup stay exactly as Lavish provides them, and how you open, arm and answer the board stays as your brief's Lavish line says.
A picture or mockup of a product's interface still shows that product in its own design system; this look is the page around it.

## The look

- Draw the look from the board's subject, never from a template: its own pair of typefaces, 4 to 6 colour tokens, and one signature mark only this subject would have (a share bar on a usage report, a ruler on a spacing review, a cutaway on a hardware design), drawn in HTML or inline SVG as content, not ornament.
- Write the plan into the file first: a one-line `/* LAYOUT: ... */` comment, then every token on `:root`, and build the rest from those tokens.
- Type: a display face used with restraint, a text face, and a mono face for figures, from Google Fonts with a real fallback stack.
  Keep one type scale, `text-wrap: balance` on headings, running text near 65 characters wide, and `font-variant-numeric: tabular-nums` where digits line up.
- Choose neutrals on purpose, tinted slightly toward the accent rather than a plain mid-grey.
- Group by space and hairlines first.
  A border, fill, radius or shadow marks only something that really is one object, such as a call or a phone frame; no box inside a box, and not the same card on every block.
- Avoid the stock generated looks unless the subject calls for one: warm cream with a serif and a terracotta accent, near-black with one acid accent, a purple-to-blue gradient hero, emoji as section markers, everything centred, the same rounded card everywhere.
- Structure says something true: number things only when their order matters.

## Day and night

Lavish has no theme switch for the board, which follows the viewer's day or night through `prefers-color-scheme`, so design both and paint your own background:

```css
:root { --bg: ...; --ink: ...; --soft: ...; --rule: ...; --accent: ... }  /* every token, day values */
@media (prefers-color-scheme: dark) { :root:not([data-theme="light"]) { --bg: ...; color-scheme: dark } }
:root[data-theme="dark"] { --bg: ...; color-scheme: dark }  /* the same night values again */
body { background: var(--bg); color: var(--ink) }
```

- Every colour is a token defined first on bare `:root`; the night blocks only redefine tokens, and no component uses a literal colour that reads in one theme only.
- Give night the same care as day: keep the contrast and keep the accent working on both grounds rather than inverting.

## Width: desktop and phone

- Lavish frames the board with a top bar and, on a wide screen, a 360 px conversation panel, so at 1440 px the board gets about 1,080 px; below 860 px the board takes the whole width.
  Use one centred column of about 1,100 to 1,280 px that reflows cleanly at every width in between.
- The board works at about 400 px wide with no sideways page scroll.
  Put the side gutter `padding-left: max(16px, env(safe-area-inset-left, 0px))` and its right twin on each band's inner wrapper, give vertical padding with `padding-block`, let grids stack to one column, and put `min-width: 0` on grid and flex children and `max-width: 100%` on pictures.
  Only a wide table, diagram or code block may scroll sideways, inside its own `overflow-x: auto` box.
- Space siblings with flex or grid `gap`, not per-element margins.
- A sticky bar of switches uses `top: env(safe-area-inset-top, 0px)` and becomes static on a narrow screen, where it would wrap into several rows.
- On a phone the board is for reading: the read path must work there, and nothing else needs to.

## Order of the page

Each round opens on the thing being iterated on, because that is what he looks at; the words come after it and stay few.

1. The hero, kept compact: a small kicker (project, kind of pass, date) and the board's name as the heading, with the signature mark beside or under it rather than above the picture.
2. On a board with more than one round, the round switcher: one switch button per round, the newest pressed on load, each showing its own round's panel and setting the others `hidden`.
   A first-round board has no switcher and is one panel.
3. The round's panel, which holds only that round's own material:
   1. The current snapshot: the latest mockup or screenshot of what this round is iterating on, or for a document board the current draft itself.
      No more than about three lines of text, the hero's included, sit between the top of the page and it, at both about 1440 px and about 400 px wide.
   2. **Open for you**: every open call, short, as a call he answers by tapping (below).
      Each has its own id, a plain question as its title, one line per option, the worker's pick marked, and the section it is about.
      Keep settled calls listed as settled, without controls, and list the choices the worker made for him where he can overrule them.
   3. The variations and any detail, each with as few words as it needs beside its pictures, comparisons side by side.
   No changelog and no "what changed since the last round" section: at most one line, and only when he cannot follow the round without it.
   Keep text to the minimum throughout; he looks at the pictures and rarely reads the prose.
   Material from an earlier round stays in that round's panel and is not repeated in a later one; a later panel links to it instead, and following the link switches to its round.
   Only settled calls and the choices made for him carry forward, listed in the newest panel's Open for you where he decides.
4. A footer on how the pictures were made: which data, made up or real, and when.

## Calls he answers by tapping

He picks an open call's option directly and queues that answer, so every open call is a small form, not only words.

- Copy [`assets/board-calls.js`](assets/board-calls.js) beside the board and load it with a plain `script` element at the end of the body; its header owns the markup it wires.
- Write each open call in the form that header shows, with its `data-board-call` set to the call's own id on every copy, while a later round's copy of the form takes the round suffix on its `id` as below.
- Mark the worker's pick with a word beside the option in an element carrying `data-pick`, as the header shows, never by checking it, so nothing is queued that he did not pick and the marker stays out of his answer.
- Make every option row at least 44 px tall and tint the radios with `accent-color: var(--accent)`, and style the form's `data-state` so a picked call and a queued one look different.
- Native radios, labels and buttons stay usable while Lavish annotates, so add no `data-lavish-action` to them and no other question controls; he still annotates or writes in the conversation when he wants to say more.
- A queued pick arrives in your round as a `choice` item whose text is `<call id>: <option> - <words>`: that is his answer to that call.

## Pictures and switches

- Every switch is a group of native `<button type="button">` elements with `aria-pressed`, which Lavish leaves usable while annotating.
- The round switcher is the first group in the sticky bar.
- When pictures come in variants, show one variant at a time behind switches: Desktop and Phone, Day and Night, and Both, Before and After for a change.
  Start on Phone on a narrow screen and on the viewer's own day or night; a switch that applies to every picture appears once, in the sticky bar.
- In annotate mode a click on a picture annotates it, so a tap never opens a picture.
  Give each picture a native "Full size" button beside its caption that opens one overlay marked `data-lavish-action`, so Lavish does not annotate it, closed by its Close button, a click or Escape; the overlay fits the picture whole in the window and never scrolls:

  ```html
  <figure id="fix-v1-after"><figcaption>After <button class="full" type="button">Full size</button></figcaption><img alt="..."><!-- the img's relative picture path --></figure>
  <div class="zoom" id="zoom" hidden data-lavish-action><button type="button">Close</button><img alt=""></div>
  ```

  ```css
  figure img { display: block; width: 100%; height: auto }
  figure.phone img { max-width: 390px }
  .zoom { position: fixed; inset: 0; display: grid; grid-template-rows: auto minmax(0, 1fr); place-items: center }
  .zoom[hidden] { display: none }
  .zoom img { max-width: 100%; max-height: 100% }
  ```

- Show every picture whole, at its own shape: the CSS above fits it to the column's width, and a phone picture to no wider than its phone.
  Never put a picture in a frame that scrolls or clips it, and never set its `height`, `max-height`, `aspect-ratio` or `object-fit`.
  A scrolling frame gives a tall picture a scrollbar on a Mac set to always show them, which also squeezes the picture, and a test browser never draws that bar.
- Show a page longer than one screen as crops, never as one picture: one picture per part the round is about, each no taller than one screen of the device it shows (a 390 x 844 phone, a laptop window), taken at that screen's size scrolled to the part, and captioned with the part it shows.
  Take the same crops of each variant, so the Before and After of one part sit side by side.
- Every picture has alt text and a caption naming the view it shows.

## Ids, files and the sandbox

- Give each call, proposal, fix and figure a stable `id` named for what it is (`call-direction`, `fix-v1`), kept across rounds, so a note names exactly what it is on.
  Each id appears once in the whole document, and an earlier round's panel stays in the page behind `hidden` rather than being removed, so a note on it still names it.
  When an item appears in more than one round's panel, such as a settled call carried forward, the earliest panel's copy keeps the plain id and each later copy takes its round as a suffix (`call-direction-r2`), so a note left on an earlier round still names the copy it was left on.
- The board is one full HTML document with its pictures beside it, linked by relative path with no leading `/`.
- Lavish runs the board in a sandbox without same-origin, so browser storage throws and a `fetch` of a sibling file is cross-origin.
  Keep what the page needs inside it, load pictures, audio and fonts through their own elements, and wrap any storage in `try`/`catch` so the page renders without it.
- No `alert`, `confirm` or `prompt`; keyboard focus is visible on every control, and motion respects `prefers-reduced-motion`.

## Words

- Write from his side of the screen in plain words, and few of them: what it is, what it means, and what is his to decide, naming things the way he does rather than by internal ids, paths or tool names.
- Use short, direct sentences, without em dashes, "not X, but Y" framing or stock phrases.
- Use real content only, and say so where data is made up.
- Your brief's privacy rules decide what a picture or line may show.

## Check once

Before arming, open the board once in a headless browser at about 1440 px and about 400 px wide, in day and night: the newest round's snapshot is in view with no more than about three lines of text above it at both widths, every picture loads, nothing runs wider than the screen, and the switches, Full size buttons and each call's pick and Queue answer work.
At both widths and with each picture switch, run [`assets/board-pictures-check.js`](assets/board-pictures-check.js) on the board, as its header says, until it reports no problem: it is the only check that sees a picture that scrolls, is squeezed or is too long, because a headless browser draws no scrollbars.
On a board with more than one round, the newest round's panel is short to read at about 400 px wide, with earlier rounds behind their switches.
Fix what that shows, then arm.
