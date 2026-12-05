# #771 — Connection Server and Integration Runtime lines whose logger is written `class <name>` are read by the wrong format

Sub-issue of #730 (next-up bug fixes). Owning area: the `connection_server_standard`
(mt10) and `integration_runtime_standard` (mt10ir) registry entries,
`features/log-format-registry.md`. Reference: `features/682-method-server-class-logger.md`
(the same defect in `windchill_method_server`). Branch `771-cxs-ir-class-logger` from
`release/0.20.0`.

## Status

Merged. Drop 1 (27e9d877); every criterion met; completion gate passed on e3bd0547. Acceptance criteria agreed by the architect (2026-12-06).

## Requirement

From the issue: "a line in the format's layout whose logger is written `class <name>`
is read as a line of that format, with its level, logger and message, and counted
like any other." The logger is the class name, without the word `class`: #682 D1,
which the architect said holds for #771 too (2026-12-05).

## Findings (0.20.0-771, before any change)

- **Why the two entries reject the line.** Both share the pattern
  `'^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) \[([^\]]*)\] ([^ ]*)\s+([^ ]*) - (.*)'`.
  In `… ERROR class c.t.c.a.AbstractClientEndpoint - …` the logger slot takes `class`,
  then ` - ` is expected and ` c.t…` is found.
- **Who takes it instead.** The per-line scan falls through to `thingworx_rac_client`
  (mt2), whose `.*? \[` reaches the thread bracket and reads the thread name as the
  level. The category gate then excludes the line (`excluded_other`) and records the
  thread name as an unrecognised level.
- **The issue's "no notice" is not accurate.** The unrecognised-level notice
  (`level-not-recognised`, `features/476-per-format-log-level-declarations.md`
  § The report contract) fires, but says the wrong thing. On the issue's three-line
  file it reads "connection_server_standard lines carried 1 level ltl does not
  recognise, so 1 line was not counted / vert.x-eventloop-thread-2 (1 line)": the
  "level" is the thread name. The issue body is trued up to say so.
- **Observation, outside this issue.** That notice names the file's bound format
  (`$format_detection{$in_file}{slug}`), not mt2, which read the line. The report
  contract says "Each line names the format, and each unregistered token it
  produced". Raised as a question to the architect.
- **Worse when a file opens with such a line.** A five-line Connection Server file
  opening with a `class` line binds the whole file to `thingworx_rac_client`:
  `lines_included 2`, `excluded_other 3`. The Integration Runtime equivalent reads the
  first line month-first under mt2, so `2023-14-06` "cannot exist":
  `lines_unmatched 1`, a `date-cannot-exist` notice, `excluded_other 2`.
- **The fix.** `(?:class )?` before the logger capture in both patterns, as #682 did.
  mt2 declares the `connection_server` group as its ancestor, so the group is always
  scanned ahead of mt2 and takes its own lines. Both patterns must change together:
  changing mt10 alone still sends Integration Runtime `class` lines to mt2.
- **Measured with a patched copy.** The issue's fixtures: 3 of 3 included, no
  exclusion, no notice; the message table shows the logger without `class`. The
  five-line fixtures: their own format bound, 5 of 5 included, 2 failures, no notice.
- **Corpus.** No line in the corpus has the shape (a search over all 34,444 files). On
  the 5 CXS files (5,000,856 lines read) and the Integration Runtime file (5,416), the
  output before and after is identical apart from source line numbers and timing;
  `cxserver.1-16.log` median 6.35 s before, 6.42 s after, ranges overlapping (3 runs each).

## Acceptance criteria (agreed by the architect, 2026-12-06)

- [x] AC1 (assertable): a Connection Server line and an Integration Runtime line whose
  logger is written `class <name>` are read with their level, thread, message and the
  class name as logger (#682 D1). Proven by each entry's samples and expect rows (the
  load-time gate) and `tests/validate-format-detection.sh`.
- [x] AC2 (assertable): the entries' existing samples give the same records; the
  existing Connection Server and Integration Runtime scenarios still pass (the
  Connection Server registry-sample count moves from 2 to 3).
- [x] AC3 (assertable): a five-line Connection Server fixture opening with a `class`
  line, named `cxserver.1-99.log`, binds `connection_server_standard`: 5 read, 5
  included, 0 unmatched, 2 failures, no other format used. New scenario.
- [x] AC4 (assertable): the same for a five-line Integration Runtime fixture under
  `integration_runtime_standard`, dates day-first. New scenario; it also fails if only
  one of the two patterns is changed.
- [x] AC5 (unassertable: `logs/` is untracked): on the CXS and Integration Runtime
  corpus logs, `-V filter-summary` and `-V format-detection` are the same before and
  after; proven by before and after runs, recorded here.

## Hand-forward

- To #695 (a generic `java_ttll_datetime` entry; `features/log-format-registry.md`
  D65 replaces these two entries with file-name-selected members): the replacing
  members keep the `class <name>` tolerance and #682 D1.

## Progress

- **Drop 1 (27e9d877).** Both patterns accept `(?:class )?` before the logger, with
  #682 D1 (logger = class name) named in the comment. mt10 gains an ERROR `class`
  sample and an `INFO  class` sample (two-space padding); mt10ir an ERROR `class`
  sample with a day-first date; each with its expect row, the logger without
  `class`. `tests/validate-format-detection.sh`: the `connection-server-standard`
  sample count moves from 2 to 4; new scenarios `connection-server-class-logger` and
  `integration-runtime-class-logger` over fixtures
  `tests/fixtures/format-detection/{connection-server,integration-runtime}-class-logger.txt`,
  listed in `docs/test-logs.md`.
  - On the unchanged `ltl` the Connection Server scenario fails 5 of 8 assertions (the
    file binds `thingworx_rac_client`, `lines_included` 2 not 5) and the Integration
    Runtime scenario 6 of 8 (`unmatched_lines` 1, `lines_included` 2); after the
    change all 8 pass in each. The whole harness passes, 494 passed, 0 failed.
  - The load-time gate holds AC1: an expect row with `class` in the logger dies with
    "extraction parity failure for entry 'mt10' sample 4 field 'object'", exit 22.
  - AC5: bare `-V` of `release/0.20.0`'s `ltl` against the branch's, on the 5 CXS
    files (5,000,856 lines read, 2,486,928 included, `excluded_other` 0) and the
    Integration Runtime file (5,416 read, 2,205 included): identical apart from
    source line numbers, timing, memory and the version banner.
- Filed as #773 (architect, 2026-12-06), under #730 and taken next: any other line of
  a Connection Server file that the Connection Server format rejects is still read by
  `thingworx_rac_client`, the thread taken for an unrecognised level, although the
  file name proves the format. Measured on a three-line `cxserver.1-98.log` whose
  middle line ends the logger with `:`: `filename_evidence: stem=mt10`,
  `match_counts … mt2=1`, `excluded_other: 1`, `lines_included: 2`.

## Completion gate (e3bd0547, 2026-12-06)

- Full suite: 56 harnesses, 56 passed, 0 failed.
- `single-day-access-log-standard`, 3 before/after pairs: total median 4.9 s before
  (4.9 to 5.1), 4.9 s after (4.9 to 5.0); `calculate_statistics` 75 ms before
  (75 to 75), 75 ms after (74 to 78); `rss_peak` median 104.1 MB before (103.8 to
  104.9), 105.2 MB after (104.7 to 105.2), +1.0%, the ranges overlapping, all of it
  in the unattributed remainder and no named structure growing; an access log
  reaches neither changed entry.
- `single-day-application-log-standard`, 1 pair: total 2.7 s to 2.7 s (-0.9%),
  `rss_peak` 49.4 MB to 49.4 MB.
