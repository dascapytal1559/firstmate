---
name: doc-cowork
description: >-
  Load before working on a Markdown document together with the captain in a live Lavish co-working page: opening it, answering his notes on it, editing it while it is open, and closing it.
user-invocable: false
metadata:
  internal: true
---

# doc-cowork

A co-working page is one Markdown document open live in Lavish: he types in it, and your edits arrive in it as waiting changes he keeps or undoes, one by one or all at once.
His notes on a passage reach you the way a board's notes do, and the Lavish conversation stays your channel to him.
The header of `bin/fm-doc.mjs` owns the exact commands, flags, output lines and exit codes; this skill owns how a worker uses them.

## Open the document

Run `bin/fm-doc.sh open <file>`, or `bin/fm-doc.sh open --new <name>` for a new document, which starts as `data/docs/<name>.md` in this home.
It prints the document's id (`doc:`), the page it wrote (`page:`) and the Lavish address (`url:`).
A file a project's repository tracks is refused: open the same path inside your own copy of that repository, so the change lands like any other.
Arm the page as your board with `bin/fm-procevent-lavish.sh arm <page> --for <task-id>`, and hand over its address the way your instructions say to hand over a board.
From then on the Lavish loop in your instructions applies unchanged: acknowledge each round, re-arm through it, and stop at the session's end.

## Answer each note

His note carries the passage he selected (`text:`), his words (`prompt:`) and a `target:` block naming the document, `run`, `version`, `from` and `to`.
"Ask now" sends one at once; a plain note waits for him to send it; you answer both the same way.

1. Find the passage now with `bin/fm-doc.sh where <doc> --run <run> --version <version> --from <from> --to <to>`, which follows it through everything typed since; when it cannot place the note (exit 3), find the passage by its words.
2. Run `bin/fm-doc.sh writing <doc> <where>` so his page shows where you are working.
3. Run `bin/fm-doc.sh read <doc>` and edit only the copy it names; never write the open file yourself, because every save to the file counts as his own typing and would never show as yours to keep or undo.
4. Run `bin/fm-doc.sh propose <doc>`: your changes appear on his page as waiting changes, and the copy is rewritten with the current text for your next edit.
5. On exit 2, parts of your edit touched words he changed since your read and were refused, while the rest applied.
   Redo only the printed parts on the rewritten copy and propose again.
   On exit 3, read again.
6. Reply on the board in one or two lines saying what changed and where.

Keep each proposal to what the note asked for, so each waiting change is one he can judge on its own.
Do not wait for him to keep or undo before the next note; what he decides about a change is his call, and his edits always win over a waiting change.
`read` and `propose` print `waiting:`, the number of your changes he has not decided yet.

## Close it

When the session ends, or he asks to stop, run `bin/fm-doc.sh close <doc>`, then conclude the board as your instructions say.
Closing saves the file and turns the page into a read-only last copy.
A change still waiting at close stays in the file as it is; when `close` prints a `waiting:` count above zero, say so in your final reply and report, with the file's path.

## Good to know

- He can open the History panel on the page to see and restore earlier copies; one is kept before each of your proposals and every ten minutes of typing.
- The document server starts on demand and stops by itself after thirty idle minutes; `bin/fm-doc.sh stop` stops it at once, and an open page waits for the next one.
- A save to the file by any other app, such as his own editor, folds in as his typing.
- `operational-home-layout` owns where the document records, pages and server files live.
