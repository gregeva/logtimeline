# #773 — Lines of a file whose name proves it a Connection Server log are read by the ThingWorx RAC client format

Sub-issue of #730 (next-up bug fixes). Owning area: format selection,
`features/log-format-registry.md`. Found during #771
(`features/771-cxs-ir-class-logger.md` § Hand-forward). Branch
`773-rac-client-claims-cxs-lines` from `release/0.20.0`.

## Status

Specification. The approach is the architect's decision; options below.

## Requirement

The architect, at filing (2026-12-06): "if the connection server - which should also
be validated by filename proof - has the format wrong, then yes, that's a bug". The
issue's Expected: "A line in a file whose name proves its format is not read by
another format whose line shape it only resembles."

## Surfaces and their contracts

| Surface | Contract | Record |
|---|---|---|
| File-name evidence | "Any absent component is simply no signal … a missing or different one (renamed file) withholds that signal and leaves confidence lower — it never contradicts." | `features/log-format-registry.md` D45 |
| Variant groups | "one member per identical pattern enters the scan per file, selected per file from the accumulated evidence" | same, D47 |
| Detection | "Every signal raises or lowers the confidence of the candidates; the current best candidate is what the file is read with … ltl never claims certainty — the claim is *matched*." | same, D44 |
| Files that change format | "Detect once, fall back to per-line on low-confidence. Skipped/non-matching lines must be re-testable." | same, Open Questions 4 (D13) |
| The scan | each line is tried against the entries in move-to-front order; "Lines matching nothing (continuation lines) pay the full scan under any ordering" | same, D20 |
| Spring Boot lines | "Spring Boot lines are never claimed by `thingworx_rac_client` (#696). A requirement only" | same, D68 |

**How the design reads a line** (`features/58-format-registry-staged-detection.md`
§ R2, D20 and D26, all locked; `features/log-format-registry.md` D45, D47):

1. At startup, every entry's samples are tried against every other entry's pattern;
   an entry whose pattern also matches another's samples is the more general one and
   is pinned behind it (D26, "Unconstrained MTF is forbidden (misclassifies)"). The
   RAC client entry is pinned behind the ThingWorx entries and the Connection Server
   group.
2. Before a file's first line, its name and a sample of its lines are read. The name
   and the sample choose the member of a group of formats sharing one pattern
   (Connection Server or Integration Runtime: D47); `confidence` is the confidence of
   that choice. The format that matched most sampled lines goes to the front of the
   scan order, with the entries pinned ahead of it.
3. Each line is tried against the entries in that order; the first match reads it,
   and moves to the front with the entries pinned ahead of it (D20, D26). R2: "D13's
   multi-format/fallback contract falls out of the structure: no separate fallback
   path — a line failing the front pattern scans deeper".

On the issue's `cxserver.1-98.log`, `-V format-detection` shows the order
`mt10,mt1std,mt16,mt1gen,mt2,…`: the middle line fails the Connection Server
pattern, then the three ThingWorx and Workgroup Manager patterns, and the RAC client
pattern is the first to match. This is the design working as recorded. D26 keeps a
general pattern from taking a line a specific one matches; no record covers a line
the specific one rejects, and the file name is not part of the scan: it chooses
between same-pattern members and weights confidence (D45: "it never contradicts").
#512 (WGM lines read by another format) met the same behaviour: "The filename
evidence points at the right entry; the pattern that matches wins anyway."


## Findings (0.20.0-773, before any change)

- **What a file name does today.** It selects the variant group member and moves
  the sample's winner to the front of the scan order. It removes no entry from the
  scan; every line is still tried against every entry. The only restriction that
  exists is `-lf`, run-wide.
- **Who is exposed.** The ThingWorx RAC client entry (`thingworx_rac_client`) takes
  any line beginning with an ISO timestamp with dot milliseconds and carrying a
  `[...]` anywhere after it, reading the bracket's content as the level. Measured on
  small files, each named so the name proves its format, with one line that format
  rejects:

  | File | The rejected line | Read by | Result |
  |---|---|---|---|
  | `cxserver.1-98.log` | logger followed by `:` rather than ` - ` | RAC client, level = thread | left out; unrecognised-level notice naming `connection_server_standard` |
  | `IntegrationRuntime-<uuid>.log` | the same | RAC client | the same |
  | `uwgm_client.log.1` | area with spaces, message holding `[AutoCAD]` | RAC client, level `AutoCAD` | left out |
  | `MethodServer-…-log4j.log` | three tokens before ` - `, dot milliseconds | RAC client, level `main` | left out |
  | the same file | the same, comma milliseconds (the method server's own form) | nothing | unmatched; the dated-unmatched-line notice |
  | `ApplicationLog.log` | the offset missing | RAC client, level `ERROR` | **included**, with no logger and no message |
  | `localhost_access_log.2025-03-21.txt` | an extra trailing field | nothing | unmatched, no notice |

- **Corpus** (all 34,426 files, `-V format-detection`). 875 files are proven by
  their name; every one that bound a format bound the format its name names, and
  none lists a second format. The RAC client entry read 0 lines in the corpus. Five
  files carry two formats, none proven by its name: access logs whose name carries
  an infix the stem does not match, each changing from one access shape to another
  part way through (in one, at line 66,986 of 85,182), the case the multi-format
  fallback was written for.
- **Cost of restricting the scan**, measured with `-lf connection_server_standard`
  as a stand-in on `cxserver.1-16.log`, 3 runs each: median 6.25 s to 4.19 s, the
  same counts (999,883 read, 497,750 included). Lines no format matches stop paying
  the full scan.

## Options

| Option | What it does | What it does not do | Records it changes |
|---|---|---|---|
| O1: a file proven by its name is read only by the entries its name proves | Fixes every row of the table above and any later permissive entry; rejected lines are unmatched, the dated ones reported by the dated-unmatched-line notice | Nothing for files whose name proves nothing (renamed files, Spring Boot); a rejected access line stays silent (it does not begin with a timestamp) | Adds a rule the design does not have: the name restricts the scan, which D45 and D47 do not give it, and R2's fallback no longer reaches other formats for a proven file |
| O2: narrow the RAC client pattern | Stops it reading a thread or a message token as a level, in every file | The general case: the next permissive entry repeats it; the corpus holds no RAC client line to say what its real shape is | A decision on the RAC client's line shape |
| O3: report only | The unrecognised-level notice names the format that read the line | Lines are still left out; does not meet the issue's Expected | none |

O1 needs two further choices: which entries a name proves (some entries sharing a
producer declare no name today: the Connection Server JSON entry, the G1 GC
time-decoration entries, the generic ThingWorx entry, and every access shape but
two), and whether the restriction is released when the file's content matches none
of those entries but matches another.
