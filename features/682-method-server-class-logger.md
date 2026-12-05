# #682 — Method server lines whose logger is written `class <name>` are dropped with no notice

Sub-issue of #730 (next-up bug fixes). Owning area: the `windchill_method_server`
registry entry, `features/396-windchill-method-server-log4j-format.md`.
Branch `682-method-server-class-logger` from `release/0.20.0`.

## Status

Implementation. Drops 1 to 3 are done on branch `682-method-server-class-logger`; the
completion gate is next.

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

## Progress

- **Drop 1, 8c9fdcb4.** The pattern gains an optional `(?:class )?` before the
  logger capture; D56's lazy thread capture is unchanged. Two samples and their
  expected records added (a `class` line with a user, one with the slot empty);
  the three earlier samples unchanged. Measured before (release/0.20.0) and after,
  from captured `-V`: the issue's five lines plus a `class` line with no user go
  from 3 included, 3 unmatched, ERROR 1 to 6 included, 0 unmatched, ERROR 4
  (AC3); the committed method server fixture stays 21 included, 30 unmatched
  (AC2); three ordinary method server files read identically; on the two-node
  JDK 17 set's 24 August (28 rolled files), ERROR goes from 19,844 to 48,016 and
  lines included from 333,500 to 361,672, exactly the 28,172 `class` lines a
  `grep` counts (AC7). Timing on that day's 2,064,425 lines, three runs each:
  median 5.18 s before, 5.13 s after. The method server scenarios of
  `tests/validate-format-detection.sh` pass (27), and the changed scenario fails
  against the release `ltl`.
- **Drop 2, a6612d41.** "Begins with a timestamp" is one pattern built once with
  the registry: for every scanned entry whose first capture is its timestamp, the
  entry's pattern up to the end of that capture, each piece proven on its own
  entry's samples at load (21 entries, 10 distinct heads). Its coverage equals
  the measured scan file by file (GC, the sets' GC and ServerManager logs, the
  metrics CSV; 0 on method server continuation lines). The test runs only where a
  line reaches the no-match site because no format's shape matched; a line whose
  shape matched and was rejected afterwards (an impossible date, flagged where
  that check fires; a confirmed CSV row that cannot be placed, counted at the CSV
  sites) is not counted (architect, 2026-12-05: these are different conditions,
  each with its own notice). New `-V filter-summary` key
  `lines_unmatched_timestamped`; notice kind `line-not-matched`, data anomaly, the
  evidence naming the path as given on the command line. Measured before and
  after: the impossible-date fixtures 0 counted and only their `date-cannot-exist`
  notices; one dated unmatched line 1 (AC4); the method server fixture 0, no
  notice (AC5); a GC fixture 199 (AC6); a ServerManager file 46; the metrics CSV
  without `-udm` 118; an access log, the application log and a script error log
  0, output otherwise identical. `validate-notices.sh` (195),
  `validate-filter-summary.sh` (146) and the GC and method server scenarios of
  `validate-format-detection.sh` (132) pass. Cost: 0.56 s to 0.59 s on a script
  error log with 84,533 unmatched continuation lines.
- **Drop 3, acce29e8 and 4195a4df.** Scenarios: `windchill-method-server-class-logger`
  in `tests/validate-format-detection.sh` (AC3; the ERROR count read as
  `failures: 4`, no `-V` section carrying per-level counts); `timestamped-unmatched`
  (AC4), `continuation-unmatched` (AC5) and `gc-unread-lines` (AC6, a new GC
  fixture of four pause and four concurrent-cycle lines) in
  `tests/validate-filter-summary.sh`, and two assertions added to its
  `impossible-date` scenario (the new key 0, no `line-not-matched`). Each fails
  against the release `ltl` or a copy broken for it. Documentation:
  `docs/architecture-patterns.md` § Timestamp acceptance, `docs/usage.md`,
  `--help formats`, `tests/HARNESS-DESIGN.md`'s `filter-summary` entry.
  `validate-filter-summary.sh` (175), `validate-format-detection.sh` (478),
  `validate-help-content.sh` (114) and `validate-help-layout.sh` (6) pass.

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

Agreed by the architect, 2026-12-05.

- [x] **AC1** (assertable). A method server line whose logger is written
      `class <name>`, with a user and without one, is read with its level, the
      logger as the class name without `class` (D1), the user (or the empty
      string) and the message. Read from the entry's own samples and expected
      records (the load-time gate) and `tests/validate-format-detection.sh`.
- [x] **AC2** (assertable). The entry's existing sample lines give the same
      records as before, and the committed method server fixture still reads 21
      matched and 30 unmatched lines. Read from the existing method server
      scenarios of `tests/validate-format-detection.sh`.
- [x] **AC3** (assertable). The issue's five lines plus a `class` line with no
      user give `LINES READ 6`, `LINES INCLUDED 6`, ERROR 4 and 0 unmatched lines.
      A new fixture; read from `-V format-detection` and `-V filter-summary`.
- [x] **AC4** (assertable). A file with one line that begins with a timestamp
      and that no format matches raises one notice (D2), and a new count of such
      lines reads 1. Read from `-V notices` and `-V filter-summary`; a new scenario
      in `tests/validate-filter-summary.sh`.
- [x] **AC5** (assertable). A file whose only unmatched lines are continuation
      lines raises no such notice, and the new count reads 0. The method server
      fixture, same harness.
- [x] **AC6** (assertable). A GC log raises the notice, counting its
      concurrent-cycle lines (D3). A GC fixture, same harness.
- [x] **AC7** (unassertable in a harness: `logs/` is untracked; proven by the
      developer's runs before and after, recorded here). On the two-node,
      two-week Windchill set on JDK 17, 24 August's ERROR count goes from 19,844
      to 48,016.
- [x] **AC8** (assertable by reading). `docs/architecture-patterns.md` § Timestamp
      acceptance no longer states that a shape not accepted is a line not matched
      silently; `docs/notice-surfaces.md` lists the new notice; `docs/usage.md`
      describes it. `docs/notice-surfaces.md` holds no per-kind list; the
      shipped notices are listed in `features/412-notice-surfaces.md` § Inventory
      of current notices, row 37, and the harness copy is the kind list of
      `tests/validate-notices.sh`.

### The notice's wording (architect, 2026-12-05)

Category data anomaly; one evidence line per file; no remedy. The lines are
counted in `LINES READ`, so the statement says they are not included, never that
they are not counted. The count is stated once: an evidence line names the file
and the first such line, and carries the file's own count only when the notice
covers more than one file:

```
118 lines begin with a timestamp but match no format, so they are not included
  connection-server-custom-metrics.csv (first at line 2)
```

Covering two files:

```
130 lines begin with a timestamp but match no format, so they are not included
  gc-a.log (100 lines, first at line 12)
  gc-b.log (30 lines, first at line 4)
```
