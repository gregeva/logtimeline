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

**How the design reads a file** (read 2026-12-07 from `features/log-format-registry.md`
D20, D26, D44 to D53, D60, I1, N1 to N9, F1, F10;
`features/58-format-registry-staged-detection.md` § R2; `docs/architecture-patterns.md`
§ Declarative format registry, § Generated code compiled from source strings,
§ Timestamp acceptance, § Hot-loop discipline (the whole file read 2026-12-07); D70 to D72; checked against `-V format-registry` and
`-V format-detection` on the issue's `cxserver.1-98.log`):

1. **Startup: the ordering constraints.** Every entry's sample lines are tried
   against every other entry's pattern. An entry whose pattern also matches another
   group's samples is the more general one and is pinned behind it, permanently, in
   every scan order (D26: "Unconstrained MTF is forbidden (misclassifies)"; F1: the
   group, not the member, is the unit). `-V format-registry` shows
   `ancestors: mt2 <- mt1std,connection_server,mt16,mt1gen`: the RAC client entry
   always sits behind the ThingWorx, Connection Server and Workgroup Manager
   entries. Nothing is compiled at startup (D60).
2. **Before a file's first line: the sampling pass** (D53). A few kilobytes are read
   from the front, middle and end of the file through a separate handle, and each
   sampled line is classified. From these lines and the file name:
   - **Variant selection** (D47, I1): within a group of entries sharing one pattern
     (Connection Server or Integration Runtime), the file name (stem 3.0, extension
     1.0, …), the content probes (an impossible date under a layout, timestamps out
     of order) and the standing credit of the default decide which member fills
     the group's slot for this file. `confidence` is that member's share of the
     group's scores: it measures the choice between the members, not whether the
     file is in this format.
   - **Election** (D60, F10): the group that matched the most sampled lines goes to
     the front of the scan order, together with the groups it is pinned behind, and
     the scan sub for that order is compiled (or taken from the cache).
3. **Each line: move-to-front scan** (D20, D26). The generated scan sub tries the
   entries in the current order; the first that matches reads the line, and moves to
   the front with the groups it is pinned behind. A line matching nothing is
   unmatched, having paid the full scan. R2: "a line failing the front pattern scans
   deeper; a format shift reorders the array", which is how a file that changes
   format part way through is read with no separate fallback; the console lists
   every format found in a file (D50).
4. **During the read: the probes.** When a line's timestamp differs from the
   previous line's, the probes run in the generated block's timestamp memo-miss
   branch. In a group whose members read different day/month orders (Connection
   Server and Integration Runtime), only D72 changes the member: each line valid
   only in the other order adds to a bucket that fades as lines are read, and at
   5 such lines the file switches order and the line is re-read; below it the line
   is not matched and counted (D71). In every other group a probe signal re-ranks
   the members (N5). `docs/architecture-patterns.md` § Timestamp acceptance.
5. **The override:** `-lf` restricts the scan, for every file in the run, to the
   entries carrying the named format; no sample, no selection, no move-to-front
   (D49, N9).

On `cxserver.1-98.log`: the name selects `mt10` for the Connection Server group;
election puts that group first; the order is `mt10,mt1std,mt16,mt1gen,mt2,…`. Line 2
fails the first four and the RAC client entry is the first to match, as step 3
provides. D26 keeps a general pattern from taking a line a specific one matches; no
record covers a line the specific one rejects, and the file name takes part in
selecting a group's member and in election only, never in which entries a line is
tried against (D45: "it never contradicts"). #512 (WGM lines read by another format)
met the same behaviour: "The filename evidence points at the right entry; the
pattern that matches wins anyway."



## Findings (0.20.0-773, before any change)

- **What a file name does today.** It weighs in selecting a group's member
  (step 2); election, which fronts a group, counts sampled lines and does not read the
  name. Neither removes an entry from the scan: a line any entry rejects goes on to
  the next (step 3). The only restriction that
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
