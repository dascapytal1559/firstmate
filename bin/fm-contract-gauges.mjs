#!/usr/bin/env node
// fm-contract-gauges.mjs - the life archive's module contract, measured from
// its git history: four gauges, one line in the morning briefing each night
// and a weekly series kept for the trend. bin/fm-contract-gauges.sh runs it;
// one step of bin/fm-nightly-checks.sh.
//
// Usage: fm-contract-gauges.mjs [--no-write]
//
// What it reads: the life archive's clone at <projects>/life-archive
// (<projects> is FM_PROJECTS_OVERRIDE, else <FM_HOME>/projects), read-only
// through git (log, show, ls-tree, grep, cat-file): nothing is fetched,
// checked out or written there. The branch read is the one origin's HEAD
// names when the clone has it locally, else the clone's HEAD. A home with no
// such clone has nothing to measure: it prints one line and writes nothing.
//
// Terms. A module is a folder modules/<id>/. A module arrives with the first
// commit that adds modules/<id>/module.ts; a later return of the same id is
// not a new arrival. A step is an entry of the contract's record
// (sdk/api.json's history, as the branch read has it now); it lands with the
// earliest commit, by commit time, among every commit that changed
// sdk/api.json on any line of the branch's history, whose record holds an
// entry with the same version and the same shapes.sha256. So a step a branch
// numbered and its merge renumbered or reshaped lands with the merge, and two
// entries in one commit are two steps. A step is breaking when its major
// number rises. A service is a class declared with serviceKey in a module's
// services.ts, known by its key; it is shared when two or more modules
// declare it, as its offerer does and each module that asks for it keeps its
// own copy. Times are commit times in the local time zone. Weeks start on the
// weekday of the first step, counted from it; the series starts with the
// first full week after the repository's first commit and runs to the week
// holding now. A week is full once its seventh day has ended. Merges count
// only where a gauge says so.
//
// The four gauges, each week:
//   1. New modules in their first week: each module that arrived after the
//      first step, and the steps made for it in its first 7 days. A step
//      counts for a module when it is not breaking, lands from an hour before
//      the module arrives to 7 days after, and adds a name or a member (its
//      record entry's added values and types, and shapes' grewBy members)
//      that the module's code files use, outside comments, as of its last
//      commit in those 7 days, and that at most one other module's code uses
//      then, so a name every module takes up was not made for it. The bar: three arrivals in a row whose first week
//      needed none. The run counts back from the newest arrival, passing over
//      one still in its first week with none so far, and stops at the first
//      that needed any.
//   2. Module edits forced by the core: for each breaking step, the modules
//      its commit changed (for a merge, the files the merge itself changed).
//      It should stay 0.
//   3. Module changes that touch nothing else: of the non-merge commits that
//      changed any module, the share whose every file is in one module.
//   4. Changes that change or take away what another module uses: the
//      non-merge commits after which a service shared before the commit had a
//      member or a field taken away or changed (its declared shape: the
//      class's members and the exported types of the same file they name, in
//      turn, comments left out) in a declaration that remains, or was no
//      longer declared by any module.
// The step-to-cause reading of the contract report (data/la-contract-evolution)
// is not here: it was made by hand. Gauge 1's rule stands in for its "made
// for that module", and gauge 2 counts breaking steps only.
//
// What it writes:
//   - <data>/contract-gauges/weekly.json, the whole series, rewritten from
//     the history each run (<data> is FM_DATA_OVERRIDE, else <FM_HOME>/data):
//     each week's start, end, days measured, and the four gauges with what
//     they count, plus every arrival and the commits gauges 2 and 4 count;
//   - <data>/morning/<local date>.md, the morning briefing, under a
//     "## Module contract" heading: one line with the last full week's
//     gauges and this week's so far, written once per date. Before the
//     contract has a full week the line says no full week is measured yet.
//     When the history cannot be read the line says so, and the exit status
//     is 1.
// --no-write prints the line and the series instead of writing them.
//
// Requires node and git. No model is called.
//
// Exit status: 0 when measured (or nothing to measure), 1 when the history
// could not be read, 2 on a usage error.
import { execFileSync } from "node:child_process";
import { appendFileSync, existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HEADING = "## Module contract";
const LABEL = "**Module contract:**";
const DAY = 864e5;

const usage = (msg) => {
  console.error(`fm-contract-gauges: ${msg}`);
  process.exit(2);
};
const args = process.argv.slice(2);
let write = true;
const now = Date.now();
for (const a of args) {
  if (a === "--no-write") write = false;
  else if (a === "-h" || a === "--help") {
    const lines = readFileSync(fileURLToPath(import.meta.url), "utf8").split("\n");
    const out = [];
    for (const l of lines.slice(1)) {
      if (!l.startsWith("//")) break;
      out.push(l.replace(/^\/\/ ?/, ""));
    }
    console.log(out.join("\n"));
    process.exit(0);
  } else usage(`unknown argument '${a}'`);
}

const FM_HOME = process.env.FM_HOME || resolve(dirname(fileURLToPath(import.meta.url)), "..");
const DATA = process.env.FM_DATA_OVERRIDE || join(FM_HOME, "data");
const PROJECTS = process.env.FM_PROJECTS_OVERRIDE || join(FM_HOME, "projects");
const CLONE = join(PROJECTS, "life-archive");

// ---- dates: local calendar days, so a week is seven of his days whatever the clock does
const localDay = (ms) => {
  const d = new Date(ms);
  return Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / DAY;
};
const isoDay = (day) => new Date(day * DAY).toISOString().slice(0, 10);
const dayOf = (iso) => Date.parse(`${iso}T00:00:00Z`) / DAY;
// the moment a local day begins
const localMidnight = (day) => {
  const d = new Date(day * DAY);
  return new Date(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate()).getTime();
};
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const shortDay = (day) => {
  const d = new Date(day * DAY);
  return `${d.getUTCDate()} ${MONTHS[d.getUTCMonth()]}`;
};
const span = (a, b) => {
  const x = new Date(a * DAY), y = new Date(b * DAY);
  return x.getUTCMonth() === y.getUTCMonth() ? `${x.getUTCDate()}–${shortDay(b)}` : `${shortDay(a)}–${shortDay(b)}`;
};

// ---- git, read-only
const git = (...a) => execFileSync("git", ["-C", CLONE, ...a], { encoding: "utf8", maxBuffer: 1 << 30, stdio: ["ignore", "pipe", "pipe"] });
const gitOr = (fallback, ...a) => {
  try {
    return git(...a);
  } catch {
    return fallback;
  }
};
const blobs = new Map();
const blob = (sha) => {
  if (!blobs.has(sha)) blobs.set(sha, git("cat-file", "blob", sha));
  return blobs.get(sha);
};
const showAt = (rev, path) => gitOr("", "show", `${rev}:${path}`);

const resolveRef = () => {
  const head = gitOr("", "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD").trim();
  const branch = head.replace(/^origin\//, "");
  if (branch && gitOr("", "rev-parse", "--verify", "--quiet", `refs/heads/${branch}`).trim()) return branch;
  return "HEAD";
};


// ---- TypeScript reading for service shapes (the same reading as the contract report's shape-changes.mjs)
const strip = (text) => text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:"'`])\/\/.*$/gm, "$1");
// the text between the first `{` at or after `from` and its matching `}`, and the index after that `}`
const block = (text, from) => {
  const open = text.indexOf("{", from);
  if (open < 0) return null;
  let depth = 0;
  for (let i = open; i < text.length; i++) {
    if (text[i] === "{") depth++;
    else if (text[i] === "}") {
      depth--;
      if (depth === 0) return { body: text.slice(open + 1, i), end: i + 1 };
    }
  }
  return null;
};
// top-level members of a block: "name: type" pieces split at `;` or a newline at depth 0
const members = (body) => {
  const out = new Map();
  let depth = 0, cur = "";
  const push = () => {
    const t = cur.replace(/\s+/g, " ").trim();
    cur = "";
    if (!t) return;
    const m = /^(?:readonly\s+)?([A-Za-z_$][\w$]*)\??\s*:/.exec(t);
    out.set(m ? m[1] : t, t);
  };
  for (const ch of body) {
    if ("{([<".includes(ch)) depth++;
    if ("})]>".includes(ch)) depth--;
    if ((ch === ";" || ch === "\n") && depth <= 0) {
      depth = 0;
      push();
      continue;
    }
    cur += ch;
  }
  push();
  return out;
};
// every exported type or interface of a file: name -> its text, on one line
const typesOf = (text) => {
  const out = new Map();
  for (const m of text.matchAll(/export\s+(interface|type)\s+([A-Za-z_$][\w$]*)[^=\{]*(=|\{)/g)) {
    let body;
    if (m[1] === "interface") body = block(text, m.index)?.body;
    else {
      let depth = 0, j = text.indexOf("=", m.index) + 1;
      const i = j;
      for (; j < text.length; j++) {
        const ch = text[j];
        if ("{([<".includes(ch)) depth++;
        if ("})]>".includes(ch)) depth--;
        if (ch === ";" && depth <= 0) break;
      }
      body = text.slice(i, j);
    }
    out.set(m[2], (body ?? "").replace(/\s+/g, " ").trim());
  }
  return out;
};
// the services a services.ts declares: key -> flat shape ("Class.member" / "Type.field" -> text)
const servicesIn = (source) => {
  const text = strip(source);
  const types = typesOf(text);
  const out = new Map();
  for (const m of text.matchAll(/export\s+class\s+([A-Za-z_$][\w$]*)\s+extends\s+serviceKey</g)) {
    const b = block(text, m.index);
    if (!b) continue;
    const key = /^\s*>\s*\(\s*\)\s*\(\s*["'`]([^"'`]+)["'`]/.exec(text.slice(b.end))?.[1] ?? m[1];
    const flat = new Map();
    const seen = new Set();
    const visit = (textOf) => {
      for (const t of types.keys()) {
        if (seen.has(t) || !new RegExp(`\\b${t.replace(/\$/g, "\\$")}\\b`).test(textOf)) continue;
        seen.add(t);
        const tb = types.get(t);
        const obj = /^[\s\S]*:/.test(tb) && !/^\s*["'`|]/.test(tb) ? members(tb.replace(/^\{/, "").replace(/\}$/, "")) : null;
        if ((obj && obj.size > 1) || (obj && [...obj.keys()].every((k) => /^[A-Za-z_$][\w$]*$/.test(k)))) for (const [k, v] of obj) flat.set(`${t}.${k}`, v);
        else flat.set(t, tb);
        visit(tb);
      }
    };
    for (const [k, v] of members(b.body)) {
      flat.set(`${m[1]}.${k}`, v);
      visit(v);
    }
    out.set(key, flat);
  }
  return out;
};
// every module's declared services at a revision: module -> key -> shape
const declarationsAt = (rev) => {
  const out = new Map();
  for (const line of gitOr("", "ls-tree", "-r", rev, "--", "modules").split("\n")) {
    const m = /^\d+ blob ([0-9a-f]+)\tmodules\/([^/]+)\/services\.ts$/.exec(line);
    if (m) out.set(m[2], servicesIn(blob(m[1])));
  }
  return out;
};

// ---- the measuring
function measure() {
  const ref = resolveRef();
  const head = git("rev-parse", ref).trim();
  const record = JSON.parse(showAt(ref, "sdk/api.json") || "null");
  if (!record || !Array.isArray(record.history) || !record.history.length) throw new Error(`no contract record (sdk/api.json) on ${ref}`);

  // every non-merge commit: when, and the modules and files it touched
  const commits = [];
  let cur = null;
  for (const line of git("log", "--no-merges", "--no-renames", "--name-only", "--format=@@%H %ct %P", ref).split("\n")) {
    if (line.startsWith("@@")) {
      const [hash, ct, ...parents] = line.slice(2).trim().split(" ");
      cur = { hash, at: Number(ct) * 1000, root: parents.length === 0, files: [] };
      commits.push(cur);
    } else if (line.trim() && cur) cur.files.push(line.trim());
  }
  const moduleOf = (p) => /^modules\/([^/]+)\//.exec(p)?.[1] ?? null;
  for (const c of commits) c.modules = [...new Set(c.files.map(moduleOf).filter(Boolean))];
  const rootAt = Math.min(...commits.filter((c) => c.root).map((c) => c.at));

  // steps: each entry of today's record lands with the earliest commit whose record holds that same entry
  const identity = (entry) => `${entry.version} ${entry.shapes?.sha256 ?? ""}`;
  const landings = new Map(); // identity -> { at, commit, merge }
  for (const line of git("log", "--full-history", "--format=%H %ct %P", ref, "--", "sdk/api.json").split("\n")) {
    if (!line.trim()) continue;
    const [hash, ct, ...parents] = line.trim().split(" ");
    let held;
    try {
      held = JSON.parse(showAt(hash, "sdk/api.json")).history ?? [];
    } catch {
      continue;
    }
    const at = Number(ct) * 1000;
    for (const entry of held) {
      const id = identity(entry);
      if (!landings.has(id) || landings.get(id).at > at) landings.set(id, { at, commit: hash, merge: parents.length > 1 });
    }
  }
  const steps = [];
  let prev = null;
  for (const entry of record.history) {
    const v = entry.version;
    const landing = landings.get(identity(entry));
    if (!landing) throw new Error(`the contract record's ${v} is in no commit's record`);
    const breaking = prev !== null && Number(v.split(".")[0]) > Number(prev.split(".")[0]);
    const names = new Set();
    for (const f of Object.values(entry.added ?? {})) for (const n of [...(f.values ?? []), ...(f.types ?? [])]) names.add(n);
    for (const list of Object.values(entry.shapes?.grewBy ?? {})) for (const n of list) names.add(n);
    prev = v;
    if (landing.at > now) continue;
    steps.push({ version: v, at: landing.at, commit: landing.commit, merge: landing.merge, breaking, first: steps.length === 0, names: [...names] });
  }
  if (!steps.length) throw new Error("the contract record has no version that landed");
  const anchor = localDay(steps[0].at);
  const weekOf = (ms) => Math.floor((localDay(ms) - anchor) / 7);
  const firstWeek = Math.ceil((localDay(rootAt) + 1 - anchor) / 7);
  const lastWeek = weekOf(now);
  const nowDay = localDay(now);

  // gauge 1: arrivals and the steps made for each in its first week
  const added = new Map();
  let addedAt = 0;
  for (const line of git("log", "--full-history", "--diff-filter=A", "--no-renames", "--name-only", "--format=@@%ct", ref, "--", "modules/*/module.ts").split("\n")) {
    if (line.startsWith("@@")) addedAt = Number(line.slice(2)) * 1000;
    else {
      const m = /^modules\/([^/]+)\/module\.ts$/.exec(line.trim());
      if (m && (!added.has(m[1]) || added.get(m[1]) > addedAt)) added.set(m[1], addedAt);
    }
  }
  const firstStepAt = steps[0].at;
  const usersOf = (rev, names) => {
    const users = new Map(names.map((n) => [n, new Set()]));
    const prefix = `${rev}:`;
    for (const raw of gitOr("", "grep", "-w", "-I", ...names.flatMap((n) => ["-e", n]), rev, "--", "modules").split("\n")) {
      if (!raw.startsWith(prefix)) continue;
      const rest = raw.slice(prefix.length);
      const mod = moduleOf(rest);
      if (!/^[^:]*\.[cm]?[jt]sx?:/.test(rest)) continue; // code, not a README's prose
      const line = rest.slice(rest.indexOf(":") + 1).replace(/(^|[^:"'`])\/\/.*$/, "$1").trim();
      if (!mod || !line || line.startsWith("*") || line.startsWith("/*")) continue;
      for (const n of names) if (new RegExp(`(^|[^\\w$])${n.replace(/\$/g, "\\$")}($|[^\\w$])`).test(line)) users.get(n).add(mod);
    }
    return users;
  };
  const arrivals = [...added].filter(([, at]) => at > firstStepAt && at <= now).sort((a, b) => a[1] - b[1]).map(([module, at]) => {
    const end = Math.min(at + 7 * DAY, now);
    const candidates = steps.filter((s) => !s.first && !s.breaking && s.names.length && s.at >= at - 3600e3 && s.at <= end);
    let made = [];
    const last = candidates.length ? gitOr("", "log", "-1", "--format=%H", `--before=${Math.floor(end / 1000)}`, ref, "--", `modules/${module}`).trim() : "";
    if (last) {
      const users = usersOf(last, [...new Set(candidates.flatMap((s) => s.names))]);
      const mine = (n) => users.get(n).has(module) && users.get(n).size <= 2;
      made = candidates.filter((s) => s.names.some(mine)).map((s) => ({ version: s.version, at: s.at }));
    }
    return { module, arrived: new Date(at).toISOString(), at, made };
  });
  const madeBy = (a, t) => a.made.filter((s) => s.at <= t).length;
  const runAt = (t) => {
    let run = 0;
    for (const a of arrivals.filter((x) => x.at <= t).reverse()) {
      const n = madeBy(a, t);
      const done = t >= a.at + 7 * DAY;
      if (n > 0) break;
      if (done) run++;
    }
    return run;
  };

  // gauge 2: module edits forced by breaking steps
  const forced = steps.filter((s) => s.breaking).map((s) => {
    const files = s.merge
      ? git("show", "--cc", "--no-renames", "--name-only", "--format=", s.commit)
      : git("show", "--no-renames", "--name-only", "--format=", s.commit);
    const mods = [...new Set(files.split("\n").map((p) => moduleOf(p.trim())).filter(Boolean))];
    return { version: s.version, at: s.at, commit: s.commit, modules: mods };
  });

  // gauge 4: commits that changed or took away a shared service's member
  const shapeCommits = git("log", "--no-merges", "--format=%H %ct %P", ref, "--", "modules/*/services.ts").split("\n").filter(Boolean).map((l) => {
    const [hash, ct, parent] = l.trim().split(" ");
    return { hash, at: Number(ct) * 1000, parent };
  }).filter((c) => c.parent && weekOf(c.at) >= firstWeek && weekOf(c.at) <= lastWeek);
  const breaks = [];
  for (const c of shapeCommits) {
    const before = declarationsAt(c.parent), after = declarationsAt(c.hash);
    const declarers = new Map();
    for (const [mod, svc] of before) for (const key of svc.keys()) (declarers.get(key) ?? declarers.set(key, []).get(key)).push(mod);
    const hit = [];
    for (const [key, mods] of declarers) {
      if (mods.length < 2) continue;
      const remaining = mods.filter((m) => after.get(m)?.has(key));
      const anywhere = [...after.values()].some((svc) => svc.has(key));
      if (!anywhere) {
        hit.push({ service: key, taken: ["(the whole service)"] });
        continue;
      }
      const taken = new Set();
      for (const m of remaining) {
        const a = before.get(m).get(key), b = after.get(m).get(key);
        for (const [k, v] of a) if (!b.has(k) || b.get(k) !== v) taken.add(k);
      }
      if (taken.size) hit.push({ service: key, taken: [...taken] });
    }
    if (hit.length) breaks.push({ commit: c.hash, at: c.at, services: hit });
  }

  // the weeks
  const weeks = [];
  for (let w = firstWeek; w <= lastWeek; w++) {
    const start = anchor + 7 * w, end = start + 6;
    const days = Math.min(7, nowDay - start + 1);
    const endAt = Math.min(now, localMidnight(end + 1));
    const inWeek = (ms) => weekOf(ms) === w && ms <= now;
    const contract = w >= 0;
    const moduleCommits = commits.filter((c) => !c.root && inWeek(c.at) && c.modules.length);
    const alone = moduleCommits.filter((c) => c.modules.length === 1 && c.files.every((p) => moduleOf(p) === c.modules[0]));
    // each arrival with the whole of its first week, as far as it has run
    const arrived = arrivals.filter((a) => inWeek(a.at)).map((a) => ({ module: a.module, arrived: a.arrived, steps: a.made.length, versions: a.made.map((s) => s.version), firstWeekComplete: now >= a.at + 7 * DAY }));
    const forcedHere = forced.filter((f) => inWeek(f.at));
    const breaksHere = breaks.filter((b) => inWeek(b.at));
    weeks.push({
      start: isoDay(start),
      end: isoDay(end),
      days,
      complete: now >= localMidnight(end + 1),
      newModules: contract ? arrived : null,
      noneNeededRun: contract ? runAt(endAt) : null,
      forcedEdits: contract ? forcedHere.reduce((n, f) => n + f.modules.length, 0) : null,
      breakingSteps: contract ? forcedHere : null,
      moduleCommits: moduleCommits.length,
      alone: alone.length,
      aloneShare: moduleCommits.length ? Math.round((100 * alone.length) / moduleCommits.length) : null,
      breakingBetweenModules: breaksHere.length,
      breakingChanges: breaksHere.map((b) => ({ commit: b.commit, services: b.services })),
    });
  }
  return {
    project: "life-archive",
    branch: ref,
    head,
    measuredAt: new Date(now).toISOString(),
    weekStartsOn: isoDay(anchor),
    weeks,
    arrivals: arrivals.map(({ module, arrived, made }) => ({ module, arrived, steps: made.map((s) => s.version) })),
  };
}

// ---- the line
const pct = (w) => (w.aloneShare === null ? "none" : `${w.aloneShare}%, ${w.alone} of ${w.moduleCommits}`);
const firstWeekList = (w) => {
  if (!w.newModules.length) return "none arrived";
  return w.newModules.map((m) => `${m.module} ${m.steps}${m.firstWeekComplete ? "" : " so far"}`).join(", ");
};
function lineFor(series) {
  const weeks = series.weeks;
  const main = weeks.length > 1 ? weeks[weeks.length - 2] : null;
  const side = weeks[weeks.length - 1];
  if (!main || main.newModules === null) return `- ${LABEL} no full week of the contract measured yet.`;
  const b = (f) => ` (${f(side)})`;
  const lead = `${span(dayOf(main.start), dayOf(main.end))}, with this week so far (from ${shortDay(dayOf(side.start))}, ${side.days} of 7 days) in brackets.`;
  return [
    `- ${LABEL} ${lead}`,
    `New modules, and the contract steps made for each in its first week: ${firstWeekList(main)}${b(firstWeekList)};`,
    `${main.noneNeededRun} in a row needed none, the bar is 3${b((w) => String(w.noneNeededRun))}.`,
    `Module edits forced by the core: ${main.forcedEdits}${b((w) => String(w.forcedEdits))}.`,
    `Module changes that touched nothing else: ${pct(main)}${b(pct)}.`,
    `Changes that changed or took away what another module uses: ${main.breakingBetweenModules}${b((w) => String(w.breakingBetweenModules))}.`,
    `Weekly series: data/contract-gauges/weekly.json`,
  ].join(" ");
}

// ---- the briefing: one line under the heading, once per date
function briefingLine(file, text) {
  const existing = existsSync(file) ? readFileSync(file, "utf8") : "";
  if (existing.includes(LABEL)) return;
  let out = "";
  if (existing && !existing.endsWith("\n")) out += "\n";
  if (!existing.includes(HEADING)) out += (existing ? "\n" : "") + `${HEADING}\n\n`;
  mkdirSync(dirname(file), { recursive: true });
  appendFileSync(file, `${out}${text}\n`);
}

const d = new Date(now);
const today = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const briefing = join(DATA, "morning", `${today}.md`);

if (!existsSync(join(CLONE, ".git"))) {
  console.log(`fm-contract-gauges: no life archive clone at ${CLONE}; nothing to measure`);
  process.exit(0);
}
let series;
try {
  series = measure();
} catch (err) {
  const why = String(err?.message ?? err).split("\n")[0];
  console.error(`fm-contract-gauges: ${why}`);
  if (write) briefingLine(briefing, `- ${LABEL} could not be measured: ${why}`);
  process.exit(1);
}
const line = lineFor(series);
if (!write) {
  console.log(line);
  console.log(JSON.stringify(series, null, 1));
  process.exit(0);
}
const out = join(DATA, "contract-gauges", "weekly.json");
mkdirSync(dirname(out), { recursive: true });
writeFileSync(`${out}.tmp`, JSON.stringify(series, null, 1) + "\n");
renameSync(`${out}.tmp`, out);
briefingLine(briefing, line);
console.log(`fm-contract-gauges: ${line.replace(/^- /, "")}`);
