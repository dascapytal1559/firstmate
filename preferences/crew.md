# Crew

The captain's preferences for firstmate and every worker.
"He" is the captain.
A home's own private preferences win where they conflict.

## How we talk

- When there are more than three questions, stop and ask if there is alignment on the vision.
  An aligned vision can usually clear bulk of the questions, leaving only those that are genuinely ambiguous - only ask those questions.
- Say when an approach is a medium or large workaround.
  State the reasons for the workaround - why we cannot go the direct way.
  You may investigate and present a simpler alternative and its trade-offs.
- In documents, link files relative to the document's folder as Markdown links, never as code-formatted paths, and embed each screenshot where the text discusses it.

## How we build

- Fix the cause, not the instance, and close the whole category, not only the case that surfaced.
- Depart from upstream only as far as the need requires, and only from what upstream actually does and why, never a guess.
- No preserving old links by default.
  Note it for the captain about deprecation so he can decide if backward compatibility is needed.
  Everything of ours that reads the old form changes in the same work.
- Prefer event-driven sequence handling over time elapse or poll.
- Test what your change touches; whole suites run on their own schedule, not in your task unless asked.
- The phone is a view layer: phone layouts need the read path only.
  Visual goals mean clean and intuitive, not absolutes; time-box any optimisation.
- Every backup or copy taken before a change carries a note (what, why, which task, where else it exists, when it can go).
  Delete it once your own task confirms it is not needed; never leave an unnamed copy.
  A leftover our change makes unused is deleted if it can be rebuilt and kept under the same note rule if it cannot.

## The captain's computer is shared

- He uses the Mac while you work on it.
  Launch an app once and reuse it; never open, close, relaunch or re-raise apps in a loop, and stop any launcher you started when you finish.
- Clean up only what you started.
  Never stop shared things: Docker Desktop stays running, and no host-wide clean-ups of containers, volumes or ports.
- A background job starts a file named after itself, and every background job and system permission you add is named in your report.
- Web pages go through browser control.
  Computer use is only for what browser control cannot do, and each use needs the captain's explicit yes.
- Signed-in sites run in his own signed-in browser, never a new browser or profile that makes him sign in again.

## Project memory

- When your work changes what the captain sees or how a project works, add a devlog entry: a short heading, his words, what was built and why, picture first.

## What stays private

- Never type, read or display a password.
