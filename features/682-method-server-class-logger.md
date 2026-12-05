# #682 — Method server lines whose logger is written `class <name>` are dropped with no notice

Sub-issue of #730 (next-up bug fixes). Owning area: the `windchill_method_server`
registry entry, `features/396-windchill-method-server-log4j-format.md`.
Branch `682-method-server-class-logger` from `release/0.20.0`.

## Status

Specification. The surfaces' contracts are confirmed (architect, 2026-12-05);
D1, D2 and D3 are locked; the acceptance criteria are next.

## Requirement

From the issue, in the architect's words: "A line in the method server's layout
whose logger is written `class <name>` is read as a line of that format, with its
level, logger and message, and counted like any other. Until then, lines read but
matched by no format should be reported, so a count that leaves them out says so."

## Surfaces and their contracts (confirmed by the architect, 2026-12-05)

| Surface | Contract | Record |
|---|---|---|
| The `windchill_method_server` line shape | the logger is "dotted Java category — the same mapping the Connection Server entry uses"; "**Every timestamped line in the corpus matches the pattern**" | `features/396-windchill-method-server-log4j-format.md` § Format contract, § Verification against the sample sets |
| Lines no format matched | "no strict mode in Drop 1 — permissive behavior stays byte-identical; unmatched-line visibility comes from the `-V format-detection` scan telemetry. Available as a small follow-on if ever wanted." | `features/log-format-registry.md` § Open Questions, Q5 (D36) |
| A notice for them (planned, not built) | "#682 lines no format matched — lines read but matched by no format are reported — after read — data anomaly"; that table's categories are Claude's placements, not confirmed | `features/412-notice-surfaces.md` § Planned producers |

## Findings

- **The pattern.** `^(timestamp) (\w+) +\[(.*?)\] (\S+) (\S*) - (.*)` expects one
  token for the logger and one (possibly empty) for the user before ` - `. A line
  `… ERROR [DataSource Task Executor-1] class com.example.builders.DataUtility user01 - getDataValue(): Error`
  has three tokens there, and the same line with no user has two and an empty slot;
  both fail, and no other format takes them. Measured on a six-line file of the
  issue's lines plus one `class` line with no user: `LINES READ 6`,
  `LINES INCLUDED 3`, the bucket `ERROR: 1 WARN: 1 INFO: 1`; `-V format-detection`
  `unmatched_lines` and `-V filter-summary` `lines_unmatched` count the three;
  `-V notices` `count: 0`.
- **The corpus.** Of 648 method-server-family log4j files, only the two-node,
  two-week Windchill set on JDK 17 carries `class` loggers: 187,968 of its
  3,047,726 timestamp-led lines, every one an ERROR line with a user token from one
  application class, and every timestamp-led line of that set the pattern rejects.
  On its 24 August, 28,172 of 48,016 ERROR lines. Every other set: none.
- **The same shape in two other formats** is #771 (Connection Server and
  Integration Runtime lines whose logger is written `class <name>` are dropped with
  no notice); there another format takes the line and it is excluded rather than
  counted as unmatched.

## Where D2's notice would fire (measured 2026-12-05, current code)

A scan applying every registry pattern to the corpus and counting the unmatched
lines that begin with an ISO date-time (optionally bracketed) or a bracketed
asctime, the `class` lines the D1 fix absorbs counted apart:

| Log family | Files | Files where it fires | Timestamp-led unmatched lines |
|---|---|---|---|
| GC logs, `GC/` | 46 | 46 | 1,077,525, exactly the concurrent-cycle lines (#382 D41) |
| GC logs in the environment sets | 33 | 33 | 3,259,753 of 3,512,538 lines (heap, phase, worker lines) |
| ServerManager logs in the sets | 93 | 93 | 255,291 (no format reads them: #675) |
| Method server, `MethodServer/` and the sets | 731 | 1 (a GC file in that directory) | 0 once the D1 fix lands; 187,968 `class` lines before it |
| ThingWorx, WGM, access logs, mod_jk | about 630, sampled | 0 | 0 |
| A metrics CSV read without `-udm` | 1 | 1 | 118 of 119 lines (confirmed in `ltl`: `lines_unmatched: 119`, format `-`) |

Digit-led lines that are not a date (an access request opening with an IP
address) do not begin with a timestamp. The scan does not apply the read path's
guards; the counts in `ltl` are confirmed on the GC and method server fixtures.

## Decisions

- **D1 — The logger of a `class <name>` line is the class name (architect,
  2026-12-05).** For `class com.example.builders.DataUtility` the logger field
  holds `com.example.builders.DataUtility`; the word `class` is not part of it.
  Rationale: the format's contract makes the logger a dotted Java category, and
  the line then groups with lines from the same class written without `class`;
  the word is an artefact of how the application writes the logger name, not part
  of its identity.
  This holds for #771 as well (architect, 2026-12-05): a Connection Server or
  Integration Runtime line whose logger is written `class <name>` carries the
  class name as its logger. #771 takes this issue and this record as its
  reference.

- **D2 — Unmatched lines that begin with a timestamp are reported in a notice
  (architect, 2026-12-05).** A line read that no format matched and that begins
  with a timestamp is counted, and the run reports the count in a notice in its
  normal output, so a total that leaves such lines out says so. Lines with no
  leading timestamp, such as the stack-trace frames and `Caused by:` lines that
  continue a record, are not counted by it: they are unmatched by design
  (`features/396-windchill-method-server-log4j-format.md` § Continuation lines:
  "they are counted as unmatched lines"), 12% to 98% of a method server file, and
  a notice on them would fire on nearly every run. Rationale: it reports the loss
  this issue found, a dated line dropped silently, without firing where nothing
  is lost. Rejected: no notice (a later unrecognised line shape would again be
  dropped silently); a notice on every unmatched line (noise).

- **D3 — The notice is shown on GC logs as well (architect, 2026-12-05).** D2's
  notice counts every unmatched line that begins with a timestamp, whatever the
  file's format, including the lines a GC format leaves unread on purpose (the
  concurrent-cycle lines, `features/382-gc-log-g1-format-coverage.md` D41: "Concurrent-cycle
  lines are deliberately not recognized", and the heap, phase and worker lines).
  Rationale: the notice is accurate there, and it tells the analyst that a large
  part of the GC log is not processed. Rejected: a per-format declaration of
  reading every timestamped line or only selected events; a per-format list of
  the shapes left out on purpose. D41 is unchanged: those lines stay unread, and
  are now reported as not counted.

## Open items

- None open; the acceptance criteria are next.

## Acceptance criteria

To be agreed before code.
