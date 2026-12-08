// The document model shared by the document server and the editor page.
//
// One Markdown document has two texts:
//   text      what the file holds now, every change applied
//   accepted  the same document with every change the worker made, and the
//             captain has not kept or undone, taken back out
// The worker's waiting changes are the difference between the two, computed
// fresh each time with a word-aligned diff, so there is nothing to keep in step
// beyond the two texts.
//
// The rules this module owns:
//   - The captain's own edits (typed in the page, or saved by any other app)
//     land in both texts, so they never show as waiting.
//   - An edit of his that touches a waiting change keeps that change first:
//     after it, the words are his.
//   - A worker proposal is diffed against the text it read; a part that touches
//     anything changed since that read is refused, and the rest is rebased onto
//     the current text.
//   - An outside save that touches typing not yet written to disk wins over it;
//     the caller keeps a history copy first.
import { ChangeSet, Text } from "@codemirror/state";
import { presentableDiff } from "@codemirror/merge";

export { ChangeSet, Text };

// Bound the diff so a pathological pair of texts degrades to a coarser diff
// instead of blocking the server.
const DIFF_CONFIG = { scanLimit: 20000, timeout: 400 };

export function textOf(s) {
  return Text.of(s.split("\n"));
}

const WORD = /[\p{L}\p{N}_']/u;
const isWord = (s, i) => i >= 0 && i < s.length && WORD.test(s[i]);

// The word-aligned diff of a and b: [{fromA, toA, fromB, toB}]. A change that
// starts or ends inside a word grows to the whole word, so "Change me" turned
// into "Changed by worker" is one change of whole words; changes that then
// meet are merged.
export function diffChanges(a, b) {
  // The diff can report an empty change; it changes nothing, so drop it.
  const raw = presentableDiff(a, b, DIFF_CONFIG).filter((c) => c.fromA < c.toA || c.fromB < c.toB);
  // Grow each change in A, then merge ranges that meet.
  const ranges = [];
  for (const c of raw) {
    let from = c.fromA;
    let to = c.toA;
    if (isWord(a, from - 1) && (isWord(a, from) || isWord(b, c.fromB))) while (isWord(a, from - 1)) from--;
    if (isWord(a, to) && (isWord(a, to - 1) || isWord(b, c.toB - 1))) while (isWord(a, to)) to++;
    const last = ranges[ranges.length - 1];
    if (last && from <= last[1]) last[1] = Math.max(last[1], to);
    else ranges.push([from, to]);
  }
  // Each range now starts and ends outside every raw change or on its edge,
  // so its B side follows from how much the raw changes before it grew.
  const shift = (p, atStart) => {
    let off = 0;
    for (const c of raw) if (c.toA <= p && (!atStart || c.fromA < p)) off += c.toB - c.fromB - (c.toA - c.fromA);
    return p + off;
  };
  return ranges
    .map(([from, to]) => ({ fromA: from, toA: to, fromB: shift(from, true), toB: shift(to, false) }))
    .filter((c) => a.slice(c.fromA, c.toA) !== b.slice(c.fromB, c.toB));
}

// A change set turning string a into string b, built from the word-aligned diff.
export function changeSetFromDiff(a, b) {
  const specs = diffChanges(a, b).map((c) => ({ from: c.fromA, to: c.toA, insert: b.slice(c.fromB, c.toB) }));
  return ChangeSet.of(specs, a.length);
}

// The worker's waiting changes: [{fromA, toA, fromB, toB}] with A positions in
// accepted and B positions in text.
export function pendingItems(accepted, text) {
  if (accepted === null || accepted === text) return [];
  return diffChanges(accepted, text).map((c) => ({ fromA: c.fromA, toA: c.toA, fromB: c.fromB, toB: c.toB }));
}

// Whether two ranges in the same document touch. Two insertions at one point
// never touch; an insertion touches a range only strictly inside it; two ranges
// with length touch when they overlap.
export function touches(aFrom, aTo, bFrom, bTo) {
  const aPoint = aFrom === aTo;
  const bPoint = bFrom === bTo;
  if (aPoint && bPoint) return false;
  if (aPoint) return bFrom < aFrom && aFrom < bTo;
  if (bPoint) return aFrom < bFrom && bFrom < aTo;
  return aFrom < bTo && bFrom < aTo;
}

function changedRanges(changes) {
  const ranges = [];
  changes.iterChanges((fromA, toA) => ranges.push([fromA, toA]));
  return ranges;
}

function keepItems(accepted, text, items) {
  let out = accepted;
  for (const it of [...items].sort((x, y) => y.fromA - x.fromA)) {
    out = out.slice(0, it.fromA) + text.slice(it.fromB, it.toB) + out.slice(it.toA);
  }
  return out;
}

// Map a text position outside every waiting change to accepted. Where the
// worker deleted words, one text position stands for both sides of them: an
// edit starting there begins after the deleted words, one ending there ends
// before them, so his edit never takes the worker's deletion with it.
function toAccepted(items, pos, side) {
  let offset = 0;
  for (const it of items) {
    if (pos < it.fromB) break;
    if (pos === it.fromB) return it.fromB === it.toB && side === "start" ? it.toA : it.fromA;
    if (pos < it.toB) throw new Error("position inside a waiting change");
    offset = it.toA - it.toB;
  }
  return pos + offset;
}

// Apply one of the captain's own edits (changes, a ChangeSet on text) to
// accepted. Returns the new accepted string, or null when nothing is left
// waiting. accepted null means nothing was waiting.
export function ownEdit(accepted, text, changes) {
  const newText = changes.apply(textOf(text)).toString();
  if (accepted === null || accepted === text) return null;
  const ranges = changedRanges(changes);
  let acc = accepted;
  let items = pendingItems(acc, text);
  // Keep every waiting change the edit touches. A re-diff after keeping can
  // align differently, so repeat until no remaining change is touched.
  for (;;) {
    const hit = items.filter((it) => ranges.some(([f, t]) => touches(f, t, it.fromB, it.toB)));
    if (!hit.length) break;
    const kept = keepItems(acc, text, hit);
    if (kept === acc) throw new Error("keeping a waiting change changed nothing");
    acc = kept;
    items = pendingItems(acc, text);
  }
  if (!items.length) return null;
  const specs = [];
  changes.iterChanges((fromA, toA, _fromB, _toB, inserted) => {
    if (fromA === toA) {
      const at = toAccepted(items, fromA, "end");
      specs.push({ from: at, to: at, insert: inserted.toString() });
    } else {
      specs.push({ from: toAccepted(items, fromA, "start"), to: toAccepted(items, toA, "end"), insert: inserted.toString() });
    }
  });
  const next = ChangeSet.of(specs, acc.length).apply(textOf(acc)).toString();
  return next === newText ? null : next;
}

// Keep one waiting change: accepted takes the text's words for it.
export function keepItem(accepted, text, item) {
  const next = keepItems(accepted, text, [item]);
  return next === text ? null : next;
}

// The change to text that undoes one waiting change.
export function undoChange(accepted, text, item) {
  return ChangeSet.of([{ from: item.fromB, to: item.toB, insert: accepted.slice(item.fromA, item.toA) }], text.length);
}

// Rebase a worker proposal. base is the text the worker read, since the
// ChangeSet from base to the current text (null when nothing changed), and
// proposed the worker's edited copy. Returns {changes, applied, refused}:
// changes is a ChangeSet on the current text (null when nothing applies), and
// each refused part names its base line and the words on both sides.
export function rebaseProposal(base, since, proposed) {
  const hunks = diffChanges(base, proposed);
  const sinceRanges = since ? changedRanges(since) : [];
  const keep = [];
  const refused = [];
  for (const h of hunks) {
    if (sinceRanges.some(([f, t]) => touches(h.fromA, h.toA, f, t))) {
      refused.push({
        line: base.slice(0, h.fromA).split("\n").length,
        was: base.slice(h.fromA, h.toA),
        proposed: proposed.slice(h.fromB, h.toB),
      });
    } else {
      keep.push(h);
    }
  }
  if (!keep.length) return { changes: null, applied: 0, refused };
  let changes = ChangeSet.of(keep.map((h) => ({ from: h.fromA, to: h.toA, insert: proposed.slice(h.fromB, h.toB) })), base.length);
  if (since) changes = changes.map(since);
  return { changes, applied: keep.length, refused };
}

// Fold a save made outside (another app, git, a script) into the live text.
// lastSaved is what the server last wrote or read, disk what the file holds
// now, and unsaved the ChangeSet from lastSaved to the current text (null when
// everything is written). Returns {changes, unsaved, conflict}: changes is the
// ChangeSet to apply to the current text, unsaved the typing still unwritten,
// now relative to disk. On conflict the disk wins outright: changes turns the
// current text into disk and nothing is left unwritten.
export function foldOutside(lastSaved, disk, current, unsaved) {
  const outside = changeSetFromDiff(lastSaved, disk);
  if (!unsaved || unsaved.empty) return { changes: outside, unsaved: null, conflict: false };
  const mine = changedRanges(unsaved);
  const clash = changedRanges(outside).some(([f, t]) => mine.some(([g, u]) => touches(f, t, g, u)));
  if (clash) return { changes: changeSetFromDiff(current, disk), unsaved: null, conflict: true };
  return { changes: outside.map(unsaved), unsaved: unsaved.map(outside, true), conflict: false };
}
