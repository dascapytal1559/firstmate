# Workers' how-to

Step by step for what `crew.md` asks of a worker: `crew.md` keeps each principle, and this sheet says only how to carry it out.

## Your no-mistakes run

- Before you start a no-mistakes run, check the repository's default branch on origin for a `.no-mistakes.yaml` that sets `no_ci: true`; where Actions are off, a `.github/workflows` file does not count as CI.
  With neither, do not start the run, because its CI step would wait for checks that never register: report needs-decision and stop.

## Tests that use Docker or servers

- Host-wide clean-ups, which `crew.md` rules out, include `docker volume prune -f`, `docker compose down -v` on a shared compose file, an `lsof` port clean-up and BSD `pkill -f x -P <pid>` (BSD reads `-P` as a pattern).
  Use spare ports and a throwaway compose project, and before you report done remove what you created and stop the servers you started, by their pid.
- Leave Docker Desktop running when you finish, even if you started it; never quit it or kill its processes.

## Background jobs

- A launch agent's first program is the file named after its job, never a bare `bash`, `sh`, `node` or `python3` (macOS shows a background item by the first program it starts).
  The report is your done line: name every launch agent you added, changed or removed and every Privacy & Security permission your work needs.

## Browser control

- chrome-devtools-axi uploads only accept files inside your working folder or `$TMPDIR`: copy the file there first.
  For a drag to exact coordinates, dispatch pointer events with `chrome-devtools-axi eval` rather than repeating an element drag.
- Set `CHROME_DEVTOOLS_AXI_SESSION=<your task id>` on every chrome-devtools-axi call and stop that session when you finish; never run Browser Use's CLI without pinning `BU_CDP_URL`.

## Reading X posts

- X post pages refuse page readers (HTTP 402), so never give one to a web fetcher.
  Read a post with `curl -s https://api.fxtwitter.com/status/<id>` (`curl -sI` a t.co link first); a thread and first replies with its `/2/conversation/<id>` endpoint; 404 means gone.
- Downloading an X post's media is fine by curl of the URLs fxtwitter gives or `yt-dlp --ignore-config`, never with a sign-in or cookies; if a post needs a sign-in, report needs-decision.

## Compatibility

- Readers we own that you cannot change from your copy go under "Readers to change" in your report; they are not a needs-decision.
- Upstream's own compatibility code in the T3 Code and FirstMate forks (what `upstream/main` also has) is not yours to remove.

## Project memory

- If the project's live copy has an `AGENTS.local.md`, read it before you start: it is gitignored, so your copy lacks it, and it wins where it differs from `AGENTS.md`.
- A devlog entry, picture first: a short heading, his words, what you built and the choices you made, and the evidence (screenshots, short clips for anything that moves) saved next to the devlog.
  No entry for pure refactors, test-only or tooling changes.

## Changes to FirstMate itself

- In the firstmate repository, run the suites for the scripts and files you touch as a detached job, and say which you ran; the whole suite runs on Saturday night.
- A FirstMate suite that fails: look it up in [docs/verification/known-test-failures.md](../docs/verification/known-test-failures.md) before re-running it on the old code; a listed suite failing with its listed line is known, so say so and move on.
- Merging upstream: the suites to run are those for the files the merge changes, upstream's changed tests included, not those for the fork's code beside them.
