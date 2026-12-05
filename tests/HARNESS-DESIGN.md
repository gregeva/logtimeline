# Test harness and application-observability design

This document is the source of guidance, best practices, and requirements for test harnesses in this repository and for the application-observability surface they consume. It is normative, not advisory — the rules below are MUSTs unless otherwise stated.

If you are adding a new harness, modifying an existing one, or changing any `-V` output in `ltl`, read this document first.

This document covers **how a harness is built**, once you know what it must assert. What it must assert comes from the feature's acceptance criteria, which are derived from its requirements and agreed *before* implementation — see [`docs/test-driven-development.md`](../docs/test-driven-development.md). Where a criterion's verification method is not yet known, determining it is prototyping scope, not something to settle while writing the harness: [`prototype/README.md`](../prototype/README.md).

## Asserting rendered output

Two libraries assert what the tool **renders**, rather than which escape
sequence it emitted: `tests/lib/rendered-output.sh` (harness-facing) and
`tests/lib/rendered-output.pl` (the decoder it drives).

**Why raw-escape assertions are not enough.** A `grep -q 'ESC\[48;5;196m'`
confirms only that some code was emitted somewhere on the line. It cannot say
which cell carries an attribute, what the combination of foreground and
background on one cell is, how two rows compare, or that an attribute is absent.
And it is written *from the implementation*: under #448 a bar built from the
wrong colour vocabulary was asserted with the codes that vocabulary emits, and
23 assertions passed against five simultaneous defects.

**The unit is a cell.** `decode_line()` returns one record per displayed
character carrying its resolved foreground and background, so a predicate can
state the requirement: `bar_inverts()` (inside the fill the colour is the
background and the text is black; outside it the colour is the foreground and
there is no background), `fill_extent()`, `fill_colour()`, `text_colour()`.

**A timeline column is selected by the layout engine's own offsets.**
`parse_debug_layout()` reads the `--debug-layout` table into per-column cell
offsets (accumulated exactly as the engine spends width), and `column_slice()`
cuts a decoded row to one column's cells — so a predicate can assert colour,
fill extent or centring (`centred_report()`) per column. A capture used this way
must be produced with `--debug-layout`; a missing table, a missing column id, or
a slice past the row end are hard failures, never empty results. Harness-facing
wrapper: `timeline_cell_report` in `rendered-output.sh`. Method validated in
`prototype/452-timeline-cell-selector/FINDINGS.md`.

**No line may exceed the terminal width.** The output model rests on known
character placement, so a line that soft-wraps displaces every line below it and
every column with them — a rendering failure whatever the content says.
`assert_no_soft_wrap` checks the whole capture, because a wrap anywhere in a run
displaces the surface a harness is asserting. It applies from the minimum
supported width upward (`MIN_SUPPORTED_WIDTH`, one value in the library;
`features/column-layout-refactor.md` § *Minimum supported terminal width*).

**Known failures are registered, never tolerated.**
`tests/rendered-output/soft-wrap-known-failures.tsv` suppresses the block for a
scenario whose overflow is a filed, open defect. The check still runs, the
overflow is still measured, and the offending lines are still printed — as
XFAIL with its issue number. A registered scenario that *stops* overflowing is
reported as XPASS, so a fix cannot land silently and leave a stale entry.
Adding an entry requires a filed issue.

**A failure names its own focus area.** `assert_no_soft_wrap` classifies each
offending line by the surface it belongs to and the sub that renders it — *"line
19 is 154 columns (over by 54) in the timeline [print_bar_graph() in ltl]"* — and
surfaces the capture path and the width it rendered at alongside the three
mandatory fields. A soft-wrap failure spans surfaces with different producers, so
a single `produced_by` naming one sub would be wrong for most of the lines
reported; the per-line attribution is what lets the reader act without opening
the capture or re-running anything. This is the § *Self-documenting assertions*
rule applied to a check whose failures are not confined to one renderer.

**Three traps, each of which produced a wrong answer while this was built:**
decode UTF-8 before measuring (the box-drawing rules are multi-byte, and
counting bytes reports a 160-column rule as 480); `38;5;0` is a black
foreground, not a reset, so SGR parameters are read as whole values rather than
by a regex that matches a trailing `;0`; and a row is sliced to its own width
before decoding, because the summary table shares its physical line with the
file-details pane.

## Why this exists

Test harnesses make assertions against application output. When the application output and the harness drift apart silently — a section gets renamed, a key gets removed, a format changes — three things happen:

1. The harness either fails loudly (best case) or silently passes despite asserting nothing useful (worst case).
2. The reader looking at a failure can't tell whether to escalate (real regression), delete (stale assertion), or restore (feature was removed by mistake).
3. The cost of getting back to a working harness compounds because the *intent* of each assertion was never written down where the assertion lives.

The rules in this document exist to prevent each of those failure modes. They reflect actual incidents in this repository, not hypothetical concerns.

## Application-observability contract

When a test harness needs to assert against internal application state, the application exposes that state via a dedicated, named section of `-V` output. Harnesses do not grep rendered analytical output (the bar graph, the summary table, the histogram) to obtain internal state. Rendered output exists for humans and changes when humans want it to; observability output exists for harnesses and is governed by the stability contract below.

**This prohibition is about *what the harness treats as the system under test*.** When the value being asserted is internal state — a computed percentile, a bin count, a resolved config — the render is an unstable proxy and `-V` is mandatory. When the value being asserted is *a property of the rendered surface itself* — that every duration cell carries a unit, that columns align, that no ANSI escape bleeds past its cell — the render **is** the system under test, and asserting on it is correct. That second category is governed by [Render-invariant harnesses](#render-invariant-harnesses) below, not by this prohibition.

The contract is two-way:

- The harness commits to consuming a stable, named section by its name.
- The application commits to keeping that section's content under the stability contract: additions are non-breaking; renames and removals are breaking changes that require updating every consumer in the same commit.

This avoids the anti-pattern where harnesses scrape display output and break every time the display layout shifts. It also keeps `-V` itself comprehensible: each section is owned by one or more harnesses (or by the user for interactive debugging) with a clear purpose.

### Counters serving benchmark attribution: one source, two surfaces

A counter that serves benchmark attribution (a denominator for per-element cost, a population size a release comparison normalizes by) has ONE computation site — the block boundary in its owning functional category. It is exposed in that category's own `-V` section (the development-time assertion surface, with semantics recorded in the owning feature-doc section contract) and re-emitted by `benchmark-data` as a `COUNTS` row reading the same variable (the attribution surface, captured into the benchmark TSVs).

Single source, two surfaces: `benchmark-data` never computes an independent duplicate of a functional counter, and a functional counter that a benchmark comparison needs is never benchmark-only. This keeps the value assertable during development of the functional category and directly attributable in benchmarking data, without the two surfaces drifting apart. (Pre-existing `COUNTS` rows that measure final structure state at emission time — e.g. `log_messages_entries` — are a different quantity from a block-boundary population and are not silently converged; where both exist, the owning feature doc records the distinction.)

## A feature's core requirement is observable and asserted

Every feature has a core mandate: the thing it exists to do, which would make it wrong if it failed. That mandate has requirements and acceptance criteria of its own. The mechanics that carry it out are observable through a `-V` section, and a harness linked to the feature asserts those requirements broadly, across the feature's expected function. A later change that breaks the mandate is then caught by the feature's own observability and assertions, whatever the change set out to do.

Harnesses that assert only the mechanisms individual issues touched do not meet this. Each one checks its own change; none checks that the feature still does its job, so a change that alters the feature's result passes them whether that result is right or wrong. Statistics calculation is the reference: its harnesses assert the statistics themselves, so a change that breaks a statistic fails them. A warning line or a diagnostic counter is a signal, not an assertion that the feature works.

When a feature is built or substantially changed, its core mandate's requirements, the observability of its mechanics, and the harness that asserts them are in scope. Where they are missing on a feature being changed, the gap is recorded on that feature's issue, and closed with it.

## Render-invariant harnesses

A render-invariant harness asserts that the *rendered terminal output* obeys the rules required for visual consistency and determinism — properties that exist only in the rendered surface and have no internal-state equivalent to read from `-V`. For these harnesses, grepping the (ANSI-stripped) display output is the correct and required approach: the rendered surface is the system under test, not a proxy for it.

This is distinct from a state-observability harness (the kind the contract above governs), which asserts on *computed values* and must read `-V`. The two are not interchangeable:

| | State-observability harness | Render-invariant harness |
|---|---|---|
| System under test | Internal computed state | The rendered terminal surface |
| Reads from | A named `-V` section | ANSI-stripped display output |
| Example assertion | "p99 for this bucket equals 224" | "every duration cell carries a unit suffix" |
| Fails when | The computation regresses | The rendering becomes inconsistent |

**A render-invariant harness asserts invariants, not frozen values.** It must not duplicate the snapshot regression harness (`validate-regression.sh`), which freezes exact output and fails on any change. A render-invariant assertion is a *property* that holds across runs regardless of the specific data — "matches `<number><unit>`", "no two adjacent columns overlap" — so that buggy-but-stable output (the failure mode that motivated this category) cannot pass.

**Obligations specific to this category:**

- **Pin the layout.** Run `ltl` at an explicit `--terminal-width` so the rendered surface is deterministic; width-dependent layout must not make the assertion flaky.
- **Strip ANSI before asserting.** Color/escape sequences are not part of the invariant; strip them first (`sed -E 's/\x1b\[[0-9;]*m//g'`) so the assertion sees the glyphs a human reads.
- **`-V` may still supply the *expected* value.** A render-invariant assertion may read internal state from `-V` to compute what the render *should* show, then compare it against what the render *does* show. This is the legitimate intersection: `-V` provides the expected (internal precision, resolved unit); the stripped render provides the actual; the assertion compares the two. Reading `-V` for the *expected* side does not make this a state-observability harness — the *asserted* side is still the rendered surface.
- **Same self-documenting-assertion contract.** Every assertion declares `asserts` / `produced_by` / `contract` and surfaces all three on failure, exactly as the [Self-documenting assertions](#self-documenting-assertions) section requires. `produced_by` names the rendering function (e.g. `format_duration() in ltl`).

The reference implementation is `tests/validate-duration-display.sh` (Issue #292): it asserts that every duration value rendered in the summary table and the timeline carries a unit, that zero renders in the resolved unit, and that displayed fractional precision matches the resolved-unit precision read from `-V`.

## Selectivity and grep work together

Harnesses use `-V <section-name>` to narrow the application's output to the section they care about, then `grep` (or `sed`/`awk`) within that narrowed output. Selectivity does not replace grep; it makes grep clean. Without selectivity, every harness pays the cost of parsing every other section's content; with selectivity, each harness sees only what it asked for.

The mechanism: `ltl -V` accepts the name of a registered section, a comma-separated list (`-V a,b`), or the flag repeated (`-V a -V b`). Bare `-V` emits all sections. `-V list` prints the registry. See `ltl --help`. The framework is Issue #226.

## Naming rules

These are mandatory. Names are part of the stability contract and a poorly chosen name will outlive any other decision in the harness.

**Top-level sections are named for the semantic feature they instrument.** Not for the variables manipulated, not for the algorithm used, not for the shape of the output produced. If the section reports on what the user calls "message grouping," its name is `message-grouping` — not `consolidation` (the technique), not `s1-s6-counts` (the output shape), not `dice-similarity` (the algorithm). The implementer is expected to read the code carefully enough to state, in plain language, what user-facing capability the section makes observable, and to name from that.

**Sub-sections are named for the function they serve within the parent feature.** Same rule recursively. A sub-section that reports the resulting histogram dimensions is `dimensions` — not `bucket-calculation` (the process) or `final-stats` (the output shape).

**All names are lowercase kebab-case.** This is the form used as the CLI argument, the literal string emitted in the section delimiter (`=== name ===`), and the literal string a harness greps for. The same token serves all three roles, which is why it has to be one consistent style.

**Harness file names track the section they validate.** A harness for the `histogram-bin-counters` section lives in `tests/validate-histogram-bin-counters.sh`. When a section is renamed, the harness file is `git mv`'d to match in the same commit. This makes the relationship between harness and section discoverable from the filesystem alone, and prevents the situation where the file name still reflects an old section name (and a reader has to open the file to find out what it actually validates).

**A section with no owning harness is asserted by the harness owning the feature the rows describe.** `benchmark-data` is a transport: its rows carry figures produced elsewhere, and each row belongs to the feature that produces it. A harness asserting one of its rows is named for that feature, not for `benchmark-data`. `validate-format-registry.sh` asserts `MEMORY format_scan_subs`; `validate-statistics-demand.sh` asserts the `MEMORY log_analysis` row that carries the retained-duration representation (`features/528-record-lexical-retained-representation.md` § The assertion). The file name still tracks a section for every harness that owns one.

**Naming is implementation work, not a one-time judgment.** When the user is not available to name something, the implementer reads the code and proposes a name on the same basis (semantic feature for sections, function for sub-sections). "I'll name it for what the user-facing capability is" is the right reflex; "I'll name it for the function in the source code that emits it" is the wrong one.

## Delimiter contract

Every section is bracketed by a start and an end marker:

```
=== section-name ===
... section content ...
=== END section-name ===
```

Sub-sections use the same form with `/` as the nesting separator:

```
=== section-name / sub-name ===
... sub-section content ...
=== END section-name / sub-name ===
```

End markers are required. They exist so harnesses can use range extraction (`sed -n '/=== section/,/=== END section/p'`) unambiguously. The next-section-as-end pattern (`sed -n '/=== a/,/=== b/p'`) is inclusive of the end line and drags adjacent content; explicit end markers eliminate that brittleness.

## Content shape

Every section's content follows one shape, written down from the forms the sections already used (`features/605-input-units.md` D25 to D29). A harness reads a section by these forms; a new section is written to them.

- **A fact is `key: value`, one per line.** The key is snake_case (`[a-z][a-z0-9_]*`), even where it names an option (`bucket_size: 60` for `-bs`); a unit travels in the key and the value is a bare number (`sample_us`, `threshold_pct`).
- **Several entities of one kind are entity blocks.** `<entity>: <name>` opens the block, its facts indented two spaces beneath it (`file: <path>`, `store: bucket`, `category: plain|200`); a block may hold blocks of its own, indented two further spaces (`  phase: streaming`).
- **Many small entities are one line each: `<entity>: <name> key=value ...`**, keys snake_case (`group: terminal_core demanded=yes consumers=stats-csv`, `bucket: 1769421600 metric=users occurrences=6`).
- **A key with nothing after its colon heads the facts indented beneath it**, and is used only so (`aggregated_preseed:` in `index-read-back`).
- **Bulk records are tab-separated with a header row** (`benchmark-data`, `section-layout`, `message-grouping / accounting`).
- **A boolean is `yes` or `no`.** A `1` or `0` that is a count stays a number.
- **An absent value is `-`**, as a value or after `key=`; never `(not set)`, `n/a`, `none`, `(empty)` or nothing. A `none` that is a value in its own right stays (`lookup: none`: no index lookup happened; `fallback=none`: the ranking stood).
- **A resolved value's source is a parenthesised annotation** after the value (`byte_notation: si (default)`), or a `; clamped from <asked>` / `; overridden` suffix in `runtime-config`.

`tests/validate-verbose-content-shape.sh` requests every registered section (it reads the registry from `ltl -V list`) and fails on a line that departs from the shape, through `tests/lib/verbose-content-shape.pl`; it fails too on a registered section none of its runs emits, so a new section cannot escape it.

## Reserved section names

This list prevents collisions across parallel work. Update it when adding a new section.

**Implemented:**
- `runtime-config` — effective runtime configuration: LTL_CONFIG, merged include/exclude/highlight/threadpool regexes, resolved duration-statistics demand booleans (Issue #349), and per-flag resolved values (including the numeric highlight criteria, Issue #312)
- `index-read-back` — index pre-seed lookups, freshness, aggregated bounds, drift detection (Issue #179); `heatmap_preseed_min`/`heatmap_preseed_max` expose the live post-preseed heatmap bounds when a heatmap is active (Issue #310)
- `histogram-array` — raw-array histogram dimensions; active when a surface resolves to the raw values data model
- `histogram-bin-counters` — HDR-style bin-counter histogram state (Issue #187; field set amended by #462, contract in features/187-histogram-bin-counter-percentiles.md § Decision 8). Two consumer blocks report the highlighted subset's own partition stores — `heatmap_cells_highlighted` and `histogram_view_highlighted` — beside their parents rather than folded into them, each carrying the full locked field set measured over its own store, and each present on every run that emits the section (`path: feature_not_active` when no highlight is live). Both names are locked from the moment they ship; amending issue #472 (the highlight bin-counter sub-stores are absent from the `-V` telemetry, so a highlighted run under-reports its own partitions and memory), record in features/472-highlight-bin-counter-telemetry.md
  - sub-section `histogram-bin-counters / display-dimensions` (Issue #473): the geometry the chart is drawn on — per-metric sample counts, min/max, decades, bucket layout — built after the display projection. The name carries the epoch: the parent section's fields describe the streaming partitions as they stood before that projection, and the two are different by design. Emitted from `finalize_histogram_unified()` through the deferred sub-section buffer, so it appears inside the parent's brackets although a different code path produces it.
- `histogram-percentile-ticks` — the inputs of the histogram percentile tick mapping, at full precision: per metric the bar width, axis min and max, and each selected percentile value (Issue #462). The computed columns are deliberately absent: a harness reading them back would compare `ltl` with itself. This section is printed by `print_histograms()` rather than pushed to `@verbose_output`, because the layout it describes does not exist until the render runs, after `print_verbose_output()` has flushed — so it appears after the histogram, not with the other sections.
- `message-grouping` — fuzzy message consolidation (Issue #96)
  - sub-section `message-grouping / cluster-membership` (Issue #462): the grouping consolidation produced, canonical key to member keys. Recorded only when the section is requested. It exists so a consumer outside `ltl` — the statistics oracle — can form the same sample sets a consolidated row aggregates; without it those rows cannot be checked at all. Every key that put data into a cluster is a member, once per cluster, whichever merge path carried it (Issue #619 D17).
  - sub-section `message-grouping / accounting` (Issue #619 D17): tab-separated records of the data consolidation holds, per category and grouping key before and after every consolidation pass and as the run leaves the message store, and per reported row; emitted on ungrouped runs too, as the reference a grouped run is compared with. Asserted by the core-mandate scenarios of `tests/validate-message-grouping.sh`; contract in features/619-per-run-key-cut.md § 7.
- `background` — the background the output is drawn for: what settled it (`-dbg`, `-lbg`, the terminal's answer, or not known), the colours written, and each query sent to the terminal, with whether it was answered and how long it took (Issue #749; contract in features/749-terminal-colour-codes.md § 13). Asserted by `tests/validate-background.sh`.
- `heatmap-palette` — heatmap color palette resolution: active metric, light/dark selection, source of selection, gradient arrays (Issue #250), and the eight steps written, `gradient_written`: the colour set's 24-bit steps once the background is known (Issue #749; features/749-terminal-colour-codes.md § 13, AC7)
- `profile` — timeline folding (--profile): resolved mode, the rendered profile window (`profile_window_seconds` = kept days × 86400; the internal fold modulus is not exposed), included weekdays in the mode's axis order, included vs dropped sample counts (Issues #256, #451; contract in features/451-weekday-weekend-profile-modes.md § `-V profile` section contract)
- `udm-counting` — per-bucket counting-aggregation UDM state: occurrences, distinct cardinality, display and highlight values, plus sessions oracle reference (Issue #313)
- `udm-specs` — per `-udm` specification: how the spec was read (unit, aggregation, transform, extraction method, key, source), each compiled pattern, the run-wide production derived after the read loop from the bucket accumulators, the intent hint if any, and parse-time rejections with their reason. The `name` key carries the resolved metric name, which on a duplicate-name collision gains the fields that differ within the colliding group, and `rejected` includes `duplicate_metric_identity` for a spec whose resolved name is already claimed (Issues #443, #449, #482 — two `-udm` specs with the same name and aggregation but different transforms collapse into one column; contract in features/user-defined-metrics.md § `-V udm-specs` section-contract)
- `statistics-demand` — per-store resolved statistics-group demand with raising consumers, per-store moment source, per-store statistics-calculation counters (`stats_calls` invocations plus per-group `group_calc` computed/skipped_demand/ineligible outcomes), calculated-statistic sort selection (`sort_selection` defined/fill/demoted split, `sort_calc` per-pass attribution), and block-boundary populations (per-store `population`, phase-level `threadpool_population` — the sub-stage timing denominators, Issue #417) (Issues #305, #303, #417)
- `benchmark-data` — machine-parseable TSV: version, files, line counts, timings (per-stage `TIMING` rows, the `finalize/calculate_statistics/*` sub-stage rows, Issue #417 — contract in features/417-substage-statistics-timing.md — and the `detect/scan_sub_compile` accumulator, Issue #413), memory, structure counts (including the re-emitted block-boundary populations per the one-source-two-surfaces rule above); while `memory-usage` is armed, its totals as `TIMING memory/readings` (an accumulator within the stages) and `COUNTS memory_readings` (Issue #146)
- `memory-usage` — every reading of the process memory: the count and the time spent in them, per caller (`site:` lines) and in total, and under `-mem debug`, which requests the section, the `memory-usage / debug` sub-section of tab-separated diagnostic records (decompositions at phase boundaries, samples inside loops, structures of 1 MiB or more). Counting runs only while the section is armed. Printed at the end of `pipeline_render()`, after the run's last reading (Issue #146; contract in features/memory-tracking-improvements.md § -V memory-usage section contract). Asserted by `tests/validate-memory-usage.sh`.
- `format-detection` — per-file detected format slug/match_type, the byte notation each file's format declares and the run's resolved byte notation, and matched/unmatched/scan-attempt counts with the lines not matched because their date cannot exist (Issue #611), plus the `format-detection / scan` sub-section: registry scan-order telemetry (final MTF order, promotions, per-entry match counts, sampled no-match cost) (Issues #228, #58, #388, #384; contract in features/log-format-registry.md § `-V format-detection` section-contract)
- `format-registry` — the compiled registry itself: entry inventory (name, slug, group, variant-default, scanned/stateful role), structure (variant groups with occupants, static scan order, derived pinned-ancestor constraints), and scan-sub compile state (subs compiled, cache hits, accumulated compile-boundary RSS delta, compiled order signatures), each counting the CSV block generated from a CSV file's header, one alive at a time (Issue #615 D11). Per-file detection telemetry stays in `format-detection` (Issue #413; contract in features/log-format-registry.md § `-V format-registry` section-contract)
- `csv-output` — CSV output precision mode, resolved per-family decimal counts, duration unit source, and the max-decimals ceiling the structural harness reads (Issue #268)
  - sub-section `csv-output / columns` (Issue #618): every column of the STATS and MESSAGES files in file order, tab-separated `file`, `column`, `precision`, read from the two CSV declarations; the CSV-output harness compares each with the rules TSVs' `precision` field (contract in features/618-csv-column-declaration.md D4)
- `percentile-algorithm` — per-surface effective percentile algorithm: resolved data model and algorithm name for histogram, heatmap, message-stats and bucket-stats (Issue #280)
- `filter-summary` — the run's line accounting as the funnel it passed through: lines read, unmatched by any format (with the part whose date cannot exist, Issue #611, and the part no format's shape matched that begins with a timestamp, `lines_unmatched_timestamped`, Issue #682), excluded per cause (time window, profile fold, content and outcome filters, numeric thresholds, other), included, highlighted (Issue #503, reserved by #229/#230; contract in features/503-yaml-aggregate-export.md § `-V filter-summary` section contract)
- `aggregate-export` — the YAML aggregate export `-o` writes: file path and size, the blocks written, buckets written, percentiles withheld under the sample-size rule, and the `heatmap-ladder` sub-section with each bucket's retained heatmap percentile values (Issue #503; contract in features/503-yaml-aggregate-export.md § `-V aggregate-export` section contract). Printed at the writer's site after the file exists, so it appears after every section `print_verbose_output()` flushes.
- `option-resolution` — each option that takes a count, a byte size or a duration (the twelve numeric bounds, `-n`, `-gc`, the hidden consolidation counts, `-bs` and `-tp`), one block per option given: `option:` its long name, `entered:` the text as typed, `resolved:` the runtime value `-V runtime-config` carries, `unit:` the unit of that value (reserved by #231, built by #605; contract in features/605-input-units.md § 5.6). Asserted by `tests/validate-option-resolution.sh`.
- `section-layout` — per output section and part, in print order: its state (rendered, hidden, absent), the standard-output row it started on and the rows it printed, as a tab-separated table. Rows are counted as they print, leaving out every `-V` range wherever it prints, so they are the rows of the same run without `-V`. Printed after the run's last row (Issue #597; contract in features/597-section-visibility.md § D3, D13, D14). Asserted by `tests/validate-section-layout.sh`.
- `read-path` — the path each file was read by: the threshold in effect and its source, whether `-D` forced the standard path, whether the generated body's text was written and why a body could not be prepared, per file its size, path and reason, and one line per gate marker the generator resolved with whether the code under it stays in the generated body (Issue #721; contract in features/621-generated-read-loop-body.md § 9). Asserted by `tests/validate-read-path.sh`.

- `notices` — every notice the run raised, one entity block per raising in raising order: its kind, category, stage, producer, immediacy, visibility, the surface that drew it (`shown`), its focus, statement, evidence (one line per piece), remedy, the choice it carries with its headings and option blocks, and the answer. Printed at the end of `pipeline_render()`, after the run's last notice (Issue #412; contract in features/412-notice-surfaces.md § D15). Asserted by `tests/validate-notices.sh`.

**Reserved by sub-issues, not yet implemented:**
- *(none)*

## Stability contract

A section's name and content are a contract with the harnesses that consume it.

**Additions are non-breaking.** New keys, new sub-sections, new lines may be added at any time. Harnesses should not assert on the *absence* of unexpected lines unless that absence is itself a contracted invariant.

**Renames and removals are breaking changes.** Renaming a section (`=== bin-counter-mode ===` → `=== histogram-bin-counters ===`) or a key (`percentile_precision` → `data_model_precision`) requires:

1. Updating every consumer in the same commit. Discover them with `grep -r "=== old-name ===" tests/` **and** `grep -rn "old-name" features/`, searching for both the section name and the key. The owning feature doc's locked decision is a consumer of the name even though it runs nothing, and a `tests/`-only search cannot see it.
2. Running each scenario that reads the changed name, named with `--scenario` (§ Running what the change needs), and confirming it still **asserts**, not merely exits 0. The whole harness runs at the completion gate, not here.
3. Updating the owning feature doc's section contract and the locked decision that fixes it, in the same commit. This is mandatory for **any key or value change**, not only a rename: a locked decision that still names a removed key, or that omits a key the tool emits, is a contract nothing can satisfy, and it is invisible to a search of `tests/`. Then this document's reserved-names list and any per-feature reference (CLAUDE.md, docs/usage.md, README.md, print_help).

This rule exists because of two classes of failure observed in this repository. A section header was renamed without updating the harness that asserted on it: the harness's assertions failed loudly, but the failure was not noticed because the harness was not re-run after the rename. The "run each affected harness and confirm it still asserts" step is what catches that. Separately, two unrelated changes each removed a key from the `histogram-bin-counters` section while complying with this checklist as it was then written, and each left the owning locked decision promising output the tool no longer produced; the drift stood until an audit found it. Step 3 is what catches that, and it is why the owning decision is named rather than left to "any per-feature reference".

## Shared specification files

Some harnesses consume a shared machine-readable specification of application output — today, the column-rules TSVs under `tests/csv-output/rules/` consumed by both `validate-csv-output.pl` and `compare-statistics-drift.pl`. Three rules govern these files; all three were derived from one incident (Issue #320 uncovered 14 emitted-but-unspecified `-HL` level columns; the enforcement asymmetry that let them ship — the structural validator silently accepting columns the drift engine refuses — was closed under Issue #335, which made an unknown CSV column a hard failure in `check_column_structure()`).

**Completeness tracks the application, not the scenarios.** The spec must cover every column (or key) the application *can* emit — including conditional and dynamic variants (`-HL` highlight columns, rate-unit suffixes, UDM families) — not merely the columns current scenarios happen to produce. When ltl gains a new output column or a new dynamic variant of an existing one, its spec rows land **in the same commit**. A spec that only covers exercised output makes every unexercised surface silently un-testable: the first scenario that touches it fails (or worse, passes unasserted) for reasons unrelated to what that scenario tests.

**Every consumer enforces the same strictness.** When two harnesses read one spec, they must agree on what a violation is. If one refuses unknown columns and the other silently accepts them, the weaker consumer defines the effective contract and drift ships through it. When adding a consumer, match the strictest existing consumer's behavior; when that is not possible, document the asymmetry in both consumers and open a ticket to close it.

**Enforcement lives in code, not comments.** A comment asserting that "X is already checked elsewhere" is not a check. Before writing `next unless $rule;  # unknown column already flagged...`, verify the flagging exists — and if the referenced check is in another phase or file, name the function that performs it so the claim is verifiable. This is the spec-file analog of the missing-anchor rule: a claimed-but-absent check produces false confidence, which is worse than no check.

## A gate only guards surfaces a scenario exercises

A strict validation gate (all-or-nothing column coverage, refuse-on-unknown, format checks) asserts nothing about surfaces no scenario traverses. The bin-counter drift engine would always have refused a highlight-bearing STATS CSV — but since no statistics-drift scenario used highlights, the gate's incompatibility with a whole feature surface went unnoticed until #320.

When adding a strict gate, enumerate the application surfaces it constrains and confirm at least one scenario traverses each; where a surface has no scenario, either add one or record the gap explicitly (a `log()`-style note in the harness header or a tracked ticket). "The gate has never fired" must be distinguishable between "the invariant holds" and "nothing ever put the invariant under test."

## A run that renders to stdout does not exercise the writers

An invocation whose assertion reads stdout exercises only what stdout needs. Every module reached exclusively from a code path that writes a file — the CSV writers, the YAML aggregate export — stays unloaded, so a defect in loading them is invisible to a suite of stdout assertions however many scenarios it runs. Coverage of "the tool ran and rendered" is not coverage of "the tool produced its outputs."

A harness suite asserting the whole tool needs at least one invocation per writer, and the assertion is that the file exists **and parses**: a written file and a written-and-valid file are different outcomes, and only the parse distinguishes them. Run those invocations in a scratch directory, since `-o` writes its files into the current working directory.

Precedent: #541. The v0.18.0 packaged binaries shipped with `-o` dying before it wrote the YAML aggregate export, on every platform. Measured on the macOS arm64 binary built from the fix commit and from its parent on one machine with the same `pp` 1.064 and the same 677-line access log, the parent exits 2 with `Can't locate YAML/PP/Schema/Core.pm in @INC` and writes the STATS and MESSAGES CSVs but no YAML, while the fix commit exits 0 and writes all three. No harness caught it: every existing one runs `perl ltl` and reads a rendered surface.

## A harness that runs `perl ltl` proves nothing about the packaged binary

The suite validates the script. The artefact users receive is a PAR::Packer bundle built from that same script, and the two disagree in one specific way: the bundle carries the modules `Module::ScanDeps` found by reading the source statically, and the generated `main.pl` discards the host's `@INC`, so at runtime the binary can reach nothing else. A module the script loads by a name it builds at runtime is invisible to that scan and absent from the bundle. `perl ltl` finds it on the host and passes; the binary raises `Can't locate .../X.pm in @INC` listing only the PAR extraction directory, and no CPAN install on the user's machine can help.

Two consequences:

- **Any assertion about what the shipped tool does must run the shipped tool.** A binary smoke harness is a separate instrument from the `perl ltl` suite, not a subset of it, and its absence is a coverage gap that no amount of script-level testing closes. `features/227-binary-smoke-coverage.md` scopes that harness.
- **`Can't locate` on stderr is a distinct failure class from a Perl runtime warning.** The runtime-warning check above greps for ` at <file> line <N>`; a missing bundled module can surface as an exit code, as that pattern, or as neither. A harness that invokes a binary greps stderr for `Can't locate` explicitly.

## Proving a new assertion can fail

Exit code 0 on a healthy input is not evidence that an assertion works — an assertion with a wrong anchor, a wrong file, or an over-permissive pattern also exits 0. Every **new** assertion (and every assertion whose anchor or logic changes) must be demonstrated to fail before it is trusted to pass:

1. Construct a minimal input that violates the invariant (a hand-crafted CSV row with a broken partition, a doctored render, a fixture line with the metric removed).
2. Run the assertion against it — directly against the checker/engine where possible, not through the full harness — and confirm it fails *with the expected diagnostic* (the asserts/produced_by/contract triple surfaces, the exit code is non-zero).
3. Then run the healthy path and confirm it passes.

This is the same discipline the stability contract requires after renames ("confirm it still asserts"), applied at authoring time. The sabotage probe for Issue #320's `level_partition` invariant is the reference example: probing with a deliberately broken CSV is what exposed that the rules TSV could not even represent the columns the invariant needed.

## The scenario selector

Every harness names its units of work **scenarios**, declares them, and honours
a selector that restricts a run to one of them. The vocabulary is uniform: the
running scenario is held in `current_scenario`, and a selector token means the
same thing in every harness. A harness that called its units anchors, modes or
cases names them scenarios.

The contract, in full:

- `--scenario NAME` runs that scenario and no other. Given more than once, it
  runs each named scenario, in registration order, and no other.
- `--list` (and `-h`/`--help`) prints the registered scenario names.
- A scenario name the harness does not know is an **error**: a diagnostic
  naming the unknown name, the scenario list, a non-zero exit, and **no
  assertion run**. One unknown name among several refuses the whole selection.
- An argument the harness does not parse is an error on the same terms.
- A bare invocation runs every scenario. This is how the suite runs, so strict
  parsing never changes the gate.

Harnesses do not implement this themselves. `tests/lib/scenario-select.sh`
owns the argument loop, the membership check, the listing and the exit codes;
a harness sources it, calls `scenario_register` with its scenario names in run
order, and calls `scenario_parse_args "$@"`. A harness with options of its own
supplies `SCENARIO_EXTRA_ARG_HANDLER` rather than parsing around the library,
so unknown-argument rejection stays in one place.

The selection has one owner. A harness reads it only through `scenario_wanted`
and `scenario_selected` (`scenario_restricted` says whether names were given),
never through the library's variables, and never parses `--scenario` itself:
a second selection kept beside the library's drifts from it, keeping one name
of several or gating a scenario the library never registered. And it calls
`scenario_parse_args` before its first scenario runs, so a refusal or a
`--list` runs nothing.

The scenario names and the dispatch that runs them come from **one** registry.
Where the two were written separately — a `SCENARIOS=(...)` array beside a
dispatch `case` repeating the same names — they drift, and a scenario silently
stops being reachable by name while still running in the full pass.

### Running what the change needs

The selector exists so that iteration runs the scenarios a change can affect,
and no others. Choosing them is the work: which behaviour could this change
alter, and which scenarios observe it. Name each one with its own `--scenario`;
a scenario that reads a capture another scenario writes is run by naming both,
and registration order runs the producer first. The bare run is the suite's
form and the completion gate's (`docs/process/workflow.md` § 3), never the
default while iterating: it spends the time of every scenario the change cannot
touch, and it skips the question of what the change needs proving. At the end
of a stage, the few harnesses the issue's work touches may run whole; at the
end of a drop, not. The whole suite runs only through `tests/run-suite.sh`, at
the gate.

This is the selector-shaped form of *Harnesses must fail on missing anchors*
below: a selector that matches nothing is an unasserted run. Two failure modes
were observed across the suite before the library existed (#545), and both
reported success:

- **The argument is discarded.** A harness that parses nothing runs its full
  assertion set and exits 0, while the operator reads the result as the single
  scenario they named. Two investigations iterated against a harness on that
  belief.
- **The name is accepted and matches nothing.** Every gate evaluates false, and
  the summary reports `0 passed, 0 failed` followed by `ALL … TESTS PASSED`.
  A zero assertion count is never a pass; the count is evidence the run did not
  happen.

`.claude/rules/harnesses.md` and `docs/process/investigation.md` § Capture once
direct that a harness under iteration uses `--scenario`. That checkpoint depends on this contract holding in every
harness, not most of them, which is why `tests/validate-scenario-selector.sh`
asserts both halves: the library's own behaviour, through probe harnesses that
report which scenarios ran; and a sweep of every `tests/validate-*.sh` for the
two refusals, an unknown name beside a known one in either order, no assertion
reported by a refusal or a listing, the listing itself, and a static check that
no harness keeps a selection of its own. A harness added later without the selector fails
that sweep rather than waiting to be found by an investigation.

## Harnesses must fail on missing anchors

A harness that greps for a section header, key name, or other anchor and finds zero matches MUST exit non-zero. A grep that matches nothing is not a passing test — it is an unasserted test, which is worse than no test at all because it produces false confidence.

This applies to every existing and future harness, not only `-V` consumers. Any harness that uses `grep`, `sed`, `awk`, or equivalent to extract content from application output must treat "anchor not found" as a hard failure with the same severity as a wrong value.

The reason this rule exists is twofold:

- A renamed or removed section produces no matches in the harness. Without this rule, the harness exits 0, the CI is green, and the rename ships undetected.
- An anchor-not-found failure carries different diagnostic information from a wrong-value failure. Surfacing them as the same outcome (non-zero exit, named scenario) lets the reader act on whichever one matches reality.

### Specific traps to recognize and avoid

The rule above is the principle. These are the concrete failure modes that have surfaced in this repository and the patterns a harness author must use to avoid each.

#### Trap 1: `set -e` plus `2>/dev/null` suppression

```bash
# WRONG — silent failure
"$@" 2>/dev/null | strip_nondeterministic > "$outfile"
```

If the captured command fails or crashes, stderr is discarded and the script has no diagnostic to report. The `>` redirect succeeds (writing an empty file), the pipeline returns 0, and downstream code consumes the empty file as authoritative.

```bash
# RIGHT — preserve stderr, check exit code, check non-empty result
set +e
"$@" 2>"$stderrfile" | strip_nondeterministic > "$outfile"
local pipe_status=("${PIPESTATUS[@]}")
set -e
if [[ "${pipe_status[0]}" -ne 0 ]]; then
    echo "FAIL: command exited ${pipe_status[0]}; stderr:" >&2
    sed 's/^/    /' "$stderrfile" >&2
    exit 1
fi
if [[ ! -s "$outfile" ]]; then
    echo "FAIL: captured output is empty" >&2
    exit 1
fi
```

Use `${PIPESTATUS[@]}` to check the first command in a pipeline, not the last. Without it, `set -o pipefail` is required to catch upstream failures in a `cmd | filter` chain.

#### Trap 2: `|| true` / `|| echo "fallback"` swallowing failures

```bash
# WRONG — error becomes silent success
local lines_read=$(grep "^lines_read" "$file" | awk '{print $2}' || true)
```

`|| true` was the right tool somewhere else (where you genuinely want to continue with a default), but in an assertion context it turns a missing anchor into an empty string the script then carries forward as if it were a real value.

```bash
# RIGHT — separate concerns; check the extracted value explicitly
local lines_read
lines_read=$(grep "^lines_read" "$file" | awk '{print $2}')
if [[ -z "$lines_read" ]]; then
    echo "FAIL: missing anchor 'lines_read' in $file" >&2
    exit 1
fi
```

`|| echo "?"` is acceptable only in *display* contexts (e.g., a status line that says "rss=? MB" when measurement failed), never in assertion contexts.

#### Trap 3: Empty `sed` range output is ambiguous

```bash
# AMBIGUOUS — empty result could be "section empty" or "start anchor missing"
local body
body=$(sed -n '/^=== name ===/,/^=== END name ===/p' "$file")
```

When `/^=== name ===/` is not found, `sed -n` prints nothing. The consuming code cannot distinguish "section was emitted but its body is empty" from "section header is missing entirely" — those have completely different remediations.

```bash
# RIGHT — check the start anchor was present before consuming the body
if ! grep -qE '^=== name ===$' "$file"; then
    echo "FAIL: missing section header '=== name ===' in $file" >&2
    exit 1
fi
local body
body=$(sed -n '/^=== name ===/,/^=== END name ===/p' "$file")
```

Or grep-then-strip rather than range-extract: `grep -A 9999 '^=== name ===' "$file"` followed by separate validation of the end marker.

#### Trap 4: `awk END` runs even on no matching rows

```bash
# WRONG — prints empty string when anchor missing; downstream proceeds
local version
version=$(awk -F'\t' '$3 == "version" { v=$4 } END { print v }' "$file")
```

`awk`'s `END` block executes regardless of whether any rows matched. An undefined variable prints as empty string. The caller gets `""` rather than an error.

```bash
# RIGHT — check the extracted value before using it
local version
version=$(awk -F'\t' '$3 == "version" { v=$4 } END { print v }' "$file")
if [[ -z "$version" ]]; then
    echo "FAIL: missing 'version' anchor in $file" >&2
    echo "      Expected: column 3 == \"version\"" >&2
    exit 1
fi
```

Or push the validation into awk (`END { if (v == "") exit 1; print v }`) and check awk's exit code — but the bash-side check above is clearer to a future reader.

#### Trap 5: `grep -c` returning zero looks like a successful count

```bash
# AMBIGUOUS — zero is a valid grep -c result, not necessarily an error
local count
count=$(grep -c '^selection,' "$file")
```

`grep -c` prints `0` for no matches. The exit code is non-zero on no-match (unless `-c` with `-q` is suppressing it, depending on grep version), but the captured value looks fine. Downstream comparisons proceed against zero.

```bash
# RIGHT — separate "is the anchor present" from "how many rows match"
if ! grep -q '^selection,' "$file"; then
    echo "FAIL: no 'selection,' rows in $file" >&2
    exit 1
fi
local count
count=$(grep -c '^selection,' "$file")
```

For scenarios where zero genuinely is a meaningful count (e.g., "this run should produce zero unmatched lines"), say so explicitly in the assertion and structure the check as a numeric comparison against an expected value, not as a presence check.

#### Trap 6: Unconditional counter advancement

```bash
# WRONG — counter ticks regardless of whether the assertion actually fired
run_test() {
    # ... does some work, may have failed silently ...
    count=$((count + 1))
}
```

If the work inside the function silently failed (any of traps 1–5), `count` still increments. The final report shows N tests "ran" when in reality some of them did not actually assert anything. This is the harness equivalent of the missing-anchor-as-pass anti-pattern at the orchestration level.

```bash
# RIGHT — counter only advances on confirmed success
run_test() {
    # ... do work, with hard failures on any anchor not matching ...
    if [[ ! -s "$outfile" ]]; then
        fail=$((fail + 1))
        return 1
    fi
    pass=$((pass + 1))
}
```

The summary line at the end of a harness (`"Results: N passed, M failed"`) must reflect actual assertions made, not iterations attempted.

#### Trap 7: `local x=$(...)` masks the inner command's exit code

```bash
# TRAP — $? after this line is 0 even if the inner command failed
local tmpfile=$(mktemp /nonexistent-path/XXX 2>/dev/null)
```

The `local` keyword's own return value (0) overrides the captured command's exit code. `set -e` will not catch a failure inside the `$(...)`.

```bash
# RIGHT — declare and assign separately so $? reflects the command
local tmpfile
tmpfile=$(mktemp)
if [[ -z "$tmpfile" || ! -e "$tmpfile" ]]; then
    echo "FAIL: mktemp produced no file" >&2
    exit 1
fi
```

This affects every assignment where the inner command can fail meaningfully: `local x=$(grep ...)`, `local x=$(awk ...)`, etc. Separate the declaration from the assignment whenever you want `set -e` to catch the failure.

#### Trap 8: Intentional non-zero exits in a `pipefail` pipeline

```bash
# WRONG — diff returns 1 on differences (intentional!), pipefail propagates,
# set -e aborts the harness before the Results summary prints
set -euo pipefail
diff --unified=3 "$ref" "$tmp" | head -30
```

Some commands (`diff`, `grep`, sometimes `cmp`) return non-zero to *report a finding*, not to report failure. Under `set -o pipefail`, that non-zero propagates through the pipeline; under `set -e`, the script aborts. The harness terminates mid-run with no diagnostic about what was actually intended.

```bash
# RIGHT — neutralize the intentional non-zero, preserve the diagnostic
{ diff --unified=3 "$ref" "$tmp" || true; } | head -30
```

The `|| true` is correct here because the diff is *diagnostic output*, not an assertion. The assertion that drove this branch already fired (`diff -q` succeeded or failed earlier); the `diff --unified=3` exists only to show the human what differs.

This is the inverse of Trap 2 (`|| true` swallowing assertion failures). The distinction: `|| true` is wrong on the assertion itself, right on the diagnostic command that runs *after* an assertion has already failed. If you find yourself reaching for `|| true`, ask: is this command asserting something, or is it explaining a prior assertion's result?

#### Trap 9: Temp artifacts written next to deliverables

```bash
# WRONG — writes a diagnostic .stderr file alongside the deliverable
local outfile="$REF_DIR/$name.txt"      # deliverable
local stderrfile="$REF_DIR/$name.stderr" # transient artifact in the same dir
"$@" 2>"$stderrfile" > "$outfile"
```

Two separate problems compound: (a) the directory `$REF_DIR` contains tracked, committed reference files — putting transient `.stderr` files in it pollutes the deliverables area and risks committing them by accident; (b) without explicit cleanup the transient files persist across runs and confuse future readers ("is this `.stderr` left over from a real failure, or just normal noise from last week?").

```bash
# RIGHT — transient artifacts go in a temp dir with a cleanup trap
STDERR_DIR=$(mktemp -d)
trap 'rm -rf "$STDERR_DIR"' EXIT

local outfile="$REF_DIR/$name.txt"           # deliverable
local stderrfile="$STDERR_DIR/$name.stderr"  # transient, auto-cleaned
"$@" 2>"$stderrfile" > "$outfile"
```

Rule: a harness directory under `tests/` that contains tracked files (regression references, fixtures, captures) is a *deliverables area* and only the tracked files belong in it. Transient capture, temp output, intermediate state — all go in `$(mktemp -d)` with an `EXIT` trap to clean up.

#### Trap 10: `mktemp -d` without an `EXIT` trap

```bash
# WRONG — explicit cleanup at end-of-script only fires on normal exit
TMP_DIR=$(mktemp -d)
# ... lots of work, may abort under set -e ...
rm -rf "$TMP_DIR"   # never runs if any prior command aborted
```

`set -e` causes the script to terminate immediately on any failure. The explicit `rm -rf` at the end is skipped. Every aborted run accumulates a `/tmp/tmp.XXX/` directory the script will never clean up.

```bash
# RIGHT — cleanup runs unconditionally via EXIT trap
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
# ... lots of work — even if it aborts, EXIT trap fires ...
```

Add the trap on the *same logical line* as the `mktemp` so it can't be forgotten between declaration and use. If the harness uses multiple temp dirs, set the trap to clean all of them: `trap 'rm -rf "$DIR1" "$DIR2"' EXIT`.

#### Trap 10a: macOS `/bin/bash` 3.2 turns a crash into a pass

The `EXIT` trap of Trap 10 is only safe under bash 4 or later. Under macOS's `/bin/bash` 3.2, a script running with `set -e` and `set -u` that dies on an unbound variable exits with its `EXIT` trap's own status: 0 once `rm -rf` succeeds. `$?` reads 0 inside the trap as well, so no trap can recover the failure. Every harness runs `set -euo pipefail` and cleans up through an `EXIT` trap, and `#!/usr/bin/env bash` resolves to `/bin/bash` wherever Homebrew bash is not first on `PATH`. So a harness that crashed mid-run reported success.

`tests/lib/require-bash.sh` refuses to run under bash older than 4 (exit 2, naming the interpreter). `tests/lib/scenario-select.sh` sources it, so every harness is covered; `tests/capture-regression.sh` sources it directly. Each host's setup puts a bash 4 or later first on `PATH`, and `process/check-environment.pl` asserts it. Found while building `tests/validate-section-layout.sh` (Issue #597): a scenario died on an empty array under `set -u` and the harness exited 0.

#### Trap 11: backticks inside double-quoted prose are command substitutions

```bash
# WRONG — bash RUNS `more`: the harness blocks on a pager waiting for a terminal
assert_line "$out" \
    asserts     "fallback for environments where the pager cannot interpret ANSI (notably legacy Windows `more`)" \
    ...
```

`asserts`, `produced_by` and `contract` strings are documentation, and documentation habitually quotes identifiers with markdown backticks. Inside a double-quoted bash string a backtick pair is a command substitution: the quoted word is executed, its output is spliced into the string, and if the word happens to be a real command (`more`, `less`, `script`, `time`, …) the harness runs it — silently when it exits at once, as a hang when it waits on a terminal. `validate-explain.sh` stalled an entire suite run for 36 minutes this way (2026-08-23): in an interactive terminal `more` exited immediately, so the defect only surfaced when the suite ran in the background.

```bash
# RIGHT — escape the backticks, or single-quote the string
    asserts     "fallback ... (notably legacy Windows \`more\`)" \
    asserts     'fallback ... (notably legacy Windows `more`)' \
```

Review gate: `grep -n '`' tests/validate-*.sh` — every backtick on a non-comment line is either escaped or inside single quotes. A harness that needs a variable *and* a backtick in one string escapes the backtick.

#### Trap 12: a failure counted inside `$( )` is lost

```bash
# WRONG — extract_section prints FAIL and increments fail, both inside a subshell
if body=$(extract_section "$out"); then
    assert_line "$body" ...
fi
```

A command substitution runs its function in a subshell. When the helper finds the anchor missing, its `fail=$((fail + 1))` and `failures+=(...)` change the subshell's copies, and its FAIL lines are captured into the variable rather than printed. The parent sees only the non-zero return, skips the assertions, and the summary reads `0 failed`. A capture helper that swallows `ltl`'s exit code (`|| true`) compounds it: a run refused with a usage error emits no section, and nothing records that the run failed. In `validate-statistics-demand.sh` a scenario whose run was refused reported `0 passed, 0 failed` and exited 0 (Issue #726).

```bash
# RIGHT — call the helper directly; it names its result in a variable
if extract_section "$out"; then
    body="$section_body"
    assert_line "$body" ...
fi
```

A helper that can count a failure is called directly, never inside `$( )`; it hands back a path through a variable, or the caller derives the path. A capture helper that runs inside `$( )` records the exit code beside the capture (`<capture>.rc`), and the caller checks it in the main shell before reading the capture, as it checks `<capture>.stderr` (§ Runtime-warning cleanliness).

#### Trap 13: a check that holds when the run did not happen

Three assertion shapes are true of a run that failed, and so pass against it:

- **A comparison of two captures.** Two runs that fail the same way print the same thing, usually nothing, and compare identical.
- **An absence check.** An error message, or an empty capture, contains none of the forbidden text.
- **A presence check that the seed already satisfies.** A pattern that matches rows the fixture carried in passes whether or not the run wrote anything.

Each one is preceded by a check that the run produced what it reads: exit 0 and the section, table or row the check reads present before a comparison or an absence check, and a lookup of the specific row or key the run writes (its date, its value) rather than any line of the right shape. A non-empty capture is not that evidence: a run that printed one line unrelated to what it was asked for has one. When that check fails, the checks that read the capture are skipped, so the pass count holds only checks made against a real output; an absence or width check on a capture without what it reads is itself a failure. A refusal is asserted by its exit code **and** its message, never the exit code alone, since any failure exits non-zero.

A lookup inside `$( )` that finds nothing (`grep` with no match, a pipeline fed by a failed `ltl` under `pipefail`) stops a `set -e` harness mid-run, so every later scenario goes unreported. Such an assignment carries `|| var=""` and the empty value is then asserted on.

These shapes are found by reading the harness: every comparison, absence check, width check and lookup assignment is traced back to the run it reads, as the next section sets out.

#### Reading a harness for a run that did not happen

Traps 12 and 13 are found by reading the harness, when it is written and again
whenever a check is added to it. A run against an `ltl` that always fails, or
one that prints nothing, shows only the cases its scenarios reach, and a case
that only a real but broken run would reach it never shows: it confirms a fix,
it does not find one.

**What is traced, and from where.** Start from each check: every line that
advances `pass` or `fail`, prints a PASS or FAIL line, or calls a helper that
does; and every assignment that captures a lookup. Follow its input back,
through the variables, files and helpers it reads, to the `ltl` run that
produced it. Then ask of that run:

1. Had it exited non-zero and printed nothing, would the check pass, and would
   the harness still reach its summary?
2. Had it exited 0 and printed nothing, the same two questions.
3. Had it exited 0 having printed one line unrelated to what it was asked
   for, the same two questions. Exit 0 and a non-empty capture are not
   evidence of the section, table, row or file a check reads; only that
   section, table, row or file is.

A check that passes in any of the three is a case, unless it is **run-free**: its
input is a file under `docs/` or `features/`, a fixture, an artifact the
harness writes itself, or `ltl`'s source text. Source read through `$LTL`
stays read through it (`features/621-generated-read-loop-body.md` D3); against
a stub it reads the stub, so a presence check on it fails there, as it should,
and a count compared to 0 needs the presence check the table gives. A step that
ends the harness in any of the three is a case whatever its input. Every helper that
counts a failure (it changes `fail` or `failures`, or prints a line the summary
counts) is then checked for a call inside `$( )`.

| # | Shape | Why it holds, or stops, on a failed run | Fix |
|---|---|---|---|
| 1 | A failure counted, or a status a helper records for its caller (an exit code in a global), inside `$( )` (Trap 12) | the count, the FAIL line and the recorded status stay in the subshell; the caller reads the global's earlier value, often its initial 0 | call the helper directly and hand the result back through a variable, or record the status in a file beside the capture (`<capture>.rc`) |
| 2 | A comparison of two captures, or of two lookups in them, equal or unequal | two runs that fail alike print the same, usually nothing; two lookups that fail alike return the same sentinel, the same empty string or the same separators (`"/"`, `"\|\|"`); an inequality holds when one side is empty | each side's run exits 0 and its capture holds the section, table or row compared first (two runs that printed the same unrelated line compare equal); a side that fails is a FAIL, and the comparison is skipped; a lookup's sentinel names the capture it looked in, or each side is required non-empty first |
| 3 | An absence check | an empty capture, an error message, or a line unrelated to what was asked, holds none of the text | the run's exit 0 and the section, table or row the absence is read in, present first; without it the check is a FAIL |
| 4 | A width or shape check over every line or record | an empty capture, or one without the table, has no line or record to break the rule | the table or records the check walks present first (a non-empty capture is not that evidence), and an inspector that walks records fails when it checked none; `assert_no_soft_wrap` fails an empty capture itself |
| 5 | A presence check the seed satisfies | a fixture, or an earlier run, already holds a line of the right shape | look up the row or key this run writes (its date, its value), never any line of the shape |
| 6 | A refusal asserted by its exit code alone | any failure exits non-zero; an exit-code check counts a pass of its own even when the next check reads the message | the exit code and the message both, in one check: the message is the exit check's evidence |
| 7 | A count compared to 0 over source read through `$LTL` | a stub's source holds none of what is counted | a presence check, first, of an anchor the source always carries (the sub the count is about) |
| 8 | The runtime-warning check counted as a pass | an empty standard error holds no warning | count it only after the run's exit code and capture are checked |
| 9 | A path derived from the location of `$LTL` | a stub's directory holds no checkout | derive it from `REPO_DIR` |
| 10 | A lookup that finds nothing, under `set -e` (stops) | `grep` with no match, a pipeline fed by a failed `ltl` under `pipefail`, or a helper that exits non-zero, ends the harness | `\|\| var=""` on the assignment, or `\|\| true` inside each substitution of a value built from several (`v="$(a)\|$(b)"` takes the status of the last), then the empty value asserted on |
| 11 | A bare `ltl` run, or a bare call of a helper or an inspector that returns non-zero, under `set -e` (stops) | the failed run ends the harness on that line, so an `rc=$?` on the next line is never reached when it matters; a bare pipeline whose `grep` matches nothing does the same under `pipefail` | `\|\| rc=$?` on the same line, the exit code recorded and checked; `{ grep ... \|\| true; }` inside such a pipeline |
| 12 | A counter advanced without a check (Trap 6) | `pass` advances where no check ran | the advance moves behind the check |
| 13 | An `exit` on a failed run (stops) | a capture helper or a scenario ends the harness when its run exited non-zero, printed nothing or lacks an anchor | one counted FAIL, the checks that read the run skipped, and the harness goes on to its summary |
| 14 | A success asserted by its exit code alone | a run that printed nothing exits 0 too | the exit code and a line the run always writes (a section heading, a summary row) |
| 15 | A check's command evaluated in the harness's own shell (stops) | under `set -u` a lookup's sentinel read as a number (`[[ MISSING-SECTION -eq 1 ]]`) is an unbound-variable error, and an `exit` in the command ends the harness | evaluate it in a subshell: `( eval "$command" )` or `$(eval "$command")` |

A check skipped this way prints a SKIP line and counts nothing: the failure it
depends on was counted once, where the run was checked. The forms the fixes
take, each counting the run's failure once and skipping what reads it:

- a capture helper records the run's exit status beside its capture
  (`<capture>.rc`) and counts one FAIL on a non-zero exit, an empty capture,
  or a capture holding none of what the run was asked for (a
  `no-section` outcome, as format-detection's `run_format_detection`
  records when the section its checks read is missing);
- a check names the captures it reads (a `reads` field on `assert_command`,
  or a `produced <tag> <pattern> <label>` guard that also fails the check when
  the run lacks the line it reads), and is skipped when one of them failed; a
  check whose first argument is its capture (`assert_line`, `assert_absent`)
  skips it when the capture's `.rc` records a failure, so only the checks that
  read something else name their captures;
- the steps that edit or read what a run writes besides its capture (an index
  file, a CSV) are skipped with its checks when that run failed;
- a scenario that needs an input the harness failed to obtain is skipped
  whole (`needs <scenario> <input>`).

**Review-gate greps.** Each lists the candidate lines of one harness for the
shape of its number; reading each line decides whether it is a case.

```bash
H=tests/validate-<name>.sh
grep -nE '\bfail(ures)?(=|\+=)|\(\( *fail' "$H"                  # 1: the helpers that count; then
grep -nE '\$\( *(<helper>|<helper>)\b' "$H"                       # 1: their calls inside $( )
grep -nE '^\s+[A-Z_]+=' "$H"                                      # 1: globals a helper sets; then its calls inside $( )
grep -nE '\b(diff|cmp)\b|" *(==|!=) *"\$' "$H"                    # 2
grep -nE '! +grep|grep -c|-eq 0\b|== *0\b|-z "\$\(' "$H"          # 3, 7
grep -nE 'assert_no_soft_wrap|length\(|END *\{' "$H"              # 4
grep -nE '\bcp\b|>> *"|ltl-index\.csv' "$H"                       # 5: what the harness seeds
grep -nE '(-ne|!=|-gt) *0\b|! +[^ ]?\$\{?LTL\b' "$H"              # 6
grep -nE '(grep|perl|sed|awk)[^|]*"\$\{?LTL\}?"' "$H"             # 7
grep -n 'assert_no_runtime_warnings' "$H"                         # 8
grep -nE 'dirname +"?\$\{?LTL\b|\$\{?LTL\}?/\.\.' "$H"            # 9
grep -nE '^\s*(local +)?\w+="?\$\([^(]' "$H"                      # 10
grep -nE '\$\{?LTL\b' "$H" | grep -vE '^[0-9]+: *LTL='          # 11: every line naming ltl
grep -nE '^\s*(local +)?\w+=\$\?' "$H"                          # 11: a status read on the next line
grep -nE '^\s+exit [0-9]|; exit [0-9]|\{ *exit [0-9]' "$H"        # 13
grep -nE 'assert_exit +0|exits 0|(rc|status)\S*\}? *(-eq|==|=) *0\b' "$H"  # 14
grep -nE '^\s*(if !? *)?eval ' "$H"                                # 15
```

Shape 12 has no grep: the confirmation run below counts it. Grep 13 also
lists the checks a harness makes before any run (an executable `ltl`, a
fixture present), exits inside a Perl program or an `eval` subshell, and the
summary's own; none is a case. The greps are run, not recalled: three lookups
that stopped a harness on a failed run were passed over by reading and listed
by grep 10.

**Confirming a fix.** Once a harness is read and fixed, its scenario of the
failed-run checker confirms it (§ The failed-run checker): the source rules
hold, and against the three stubs the harness reaches its summary, exits
non-zero, and passes only checks marked run-free. A guard that a check's run
wrote what the check reads is shown failing on the third stub, which exits 0
having printed one unrelated line, or, where that stub cannot reach the
check, on a doctored capture without the line.

## The failed-run checker

`tests/validate-harness-failed-run.sh` holds every harness that runs `ltl` to
Traps 12 and 13. It has one scenario per harness, named as the harness is
without `validate-` and `.sh`, and finds a new harness by itself; a harness
that never names `LTL` runs no `ltl` and is not checked. **A harness change
passes its scenario before it is committed:**

```bash
./tests/validate-harness-failed-run.sh --scenario <name>
```

It runs whole in the full suite, where it is the sweep of every harness
against the stubs. A failure names the rule and the line or the run behind it.

**What it reads from the source.** `process/check-harness-source.pl` reads the
harness through bash's own parser: the harness is wrapped in a function and
printed back with `declare -f`, which joins continued lines and indents each
level of nesting by four spaces. It never runs the harness. Three faults are
certain there:

| Rule | A failure | What is expected |
|---|---|---|
| counted-in-subshell | a function that changes a counter the summary reports, or `failures`, or calls one that does, runs inside `$( )`, `<( )` or backticks | the helper runs in the harness's own shell and hands back what it found through a variable or a file beside the capture (Trap 12) |
| summary-in-scenario | the line printing the summary sits in a block other than a top-level `if` that does not test `scenario_wanted` or `scenario_selected`; or no line prints a summary in a form `process/check-harness-capture.pl` reads | the summary prints after the last scenario, at the top level, whatever the selection |
| lookup-no-fallback | a variable is assigned from a command substitution that runs `grep` or `ls`, with no `\|\|` inside the substitution or after it | `\|\| var=""` on the assignment, or `\|\| true` inside it, and the empty value asserted on (shape 10) |

**What it reads from a run.** The three stubs are two-line Perl scripts in a
temporary directory, named by their absolute paths: one prints nothing and
exits 1, one prints nothing and exits 0, and one prints an unrelated line and
exits 0. The harness runs every scenario its `--list` names against each,
and `process/check-harness-capture.pl` reads the capture. A run is a failure when:

- the summary is not reached: a step ended the harness (shape 13, or a lookup
  under `set -e`, shape 10);
- the harness exits 0: a run that did not happen was not counted as a failure;
- the PASS lines do not number the passed count: a counter advanced without a
  check (shape 12), or a check that printed no line;
- a PASS line is not marked run-free: a check held on a run that did not
  happen (Trap 13).

**The run-free mark.** A check whose input does not depend on `$LTL` passes
whatever `ltl` does: a file under `docs/` or `features/`, a fixture, an
artifact the harness writes itself, the checkout's source read through
`REPO_DIR`, or the output of a tool that runs the repository's `ltl` rather
than `$LTL` (`process/capture-screenshots.pl`). Its PASS line ends with
`[run-free: <what it read>]`, given through the assertion helper (a
`run_free` field, or a last argument to a positional helper such as
`check`), so the claim is read beside the check it is made for. Source read
through `$LTL` is the stub's under a stub run, fails there, and carries no
mark.

## Invocation coherence: every `ltl` run is shaped to the test that invokes it

A harness does not run `ltl` "the default way" and read off the part it cares about. Every invocation — in a scenario, a capture helper, a probe, a sabotage proof — is tuned so that the tool does exactly the work the assertion needs and nothing else: the fastest runtime, the minimum memory, and an output whose shape is the one being asserted. Anything the run computes that the assertion never reads is waste at best and, on the wrong input, a resource problem at worst.

The mechanical gate before writing any `ltl` command line in a test:

1. **What does this run prove?** Name the surface under assertion (a `-V` section, a rendered block, an exit code, a stderr diagnostic).
2. **What does that surface NOT depend on?** Everything else is switched off or made trivially cheap through the tool's own options. A format-detection or evidence assertion is identical at any bucket size, so it runs with the coarsest bucket (`-bs 1440`) and no empty buckets (`-oe`); a column-layout assertion runs with `-n 1`; a stderr-diagnostic assertion needs no rendered table at all where an option suppresses it.
3. **Does the input's shape match the run?** Fixtures spanning months, or a file set whose files sit years apart, make the default time axis allocate thousands of empty buckets — `-oe` and a day-sized bucket are mandatory there unless the time axis *is* the subject. Use the smallest fixture that carries the signal.
4. **Consult the tool's documentation (`docs/usage.md`, `--help`) for the options that do this** before inventing a workaround in the harness. Where the right shape is not obvious — a scenario that needs the time axis *and* a wide span, say — the choice is an architect decision, recorded in the scenario's comment.

The scenario's comment states the shape and why (one line: *"`-bs 1440 -oe`: detection assertions; fixtures span months"*). A harness run whose options were never chosen against its own assertion is a defect in review, whether or not it passes.

The index is off by default (`features/708-run-index-deprecation.md`): a harness run whose subject is the index passes `-idx` (`--index`), and no other run reads or writes `ltl-index.csv`. The `-ni` (`--no-index`) still carried by many invocations is accepted and has no effect.

Precedent: #384 (2026-08-23) — ten new format-detection scenarios and the ad-hoc parity checks behind them ran multi-year fixtures at default (and hourly) buckets, building tens of thousands of empty buckets to assert a per-file selection that never reads a bucket. #399 (audit every test harness for invocation coherence) tracks the audit of every existing harness against this rule.

## The log corpus is resolved, never composed

Harnesses read their inputs from the log corpus: `logs/` under the repo root by default, or wherever `LTL_LOGS_DIR` points. A harness never builds that location itself — no `"$REPO_DIR/logs/..."`, no bare `logs/...` assumed relative to the repo root. It sources `tests/lib/logs-dir.sh` and reads `$LOGS_DIR`, or calls `resolve_log_path` for a path that arrives as data (a scenario-table column, a fixture-source list).

Two reasons this is a rule and not a preference:

1. **`logs/` is gitignored, so it exists only in the checkout that populated it.** A second clone or a git worktree has no corpus, and every harness that composes the repo-root path is unrunnable there — the failure is an unrelated-looking "file not found" or, worse, a pass. `LTL_LOGS_DIR` points such a checkout at the real corpus.
2. **A partially-applied override is worse than none.** When only some call sites honour it, the harness finds its inputs through one path and silently skips the work gated on another. During #436 exactly this happened: `validate-statistics.sh` reported 18/18 passing while the L3 oracle was skipped on all 36 cells (`L3=N/A`), because one of two copies of the same path-resolution logic had been updated. The suite was green and proving materially less than it claimed.

Consequences for harness authors:

- **One resolution surface.** `resolve_log_path` is it. A new `if [[ "$logfile" = /* ]]` ladder is a review defect — that duplication is what produced the silent skip above.
- **Verify an override end-to-end, not by exit code.** A harness that resolves its corpus correctly and one that quietly skips its most expensive layer both exit 0. Check the counters the run reports (`L3=OK`, assertion counts, scenario counts) against a known-good run on the default path.
- **Where the recorded path is part of the assertion, keep it relative.** `validate-regression.sh`, `capture-regression.sh` and `tests/baseline/run-benchmark.sh` pass repo-relative paths so no absolute path reaches captured references or the benchmark TSV (#209). These run from the directory *containing* the corpus rather than resolving an absolute path, which keeps `logs/...` intact under an override; because the captured prefix is the literal string `logs/`, an overriding corpus directory must itself be named `logs`, and they fail fast when it is not.

## A notice is asserted from its record

A notice the tool raises (a decision taken for the analyst, a condition found
in the input, a caveat on the figures) is a record of the notice store, drawn
in the notices panel on standard output and listed by `-V notices`. A harness
asserts a notice by its `kind` from that section, through `tests/lib/notices.sh`
(`notice_kind_count`, `notice_field`, `notice_lines`, `notice_total`), never
by its text on standard error or in the panel: the record is the observable
surface (`features/412-notice-surfaces.md` § D15). An absence check ("the run
says nothing about X") reads the record count, `0` of that kind or
`notice_total` of `0`; an empty standard error proves nothing about a notice,
since none is printed there. The panel's own rendering is the render-invariant
surface of `tests/validate-notices.sh`. A comparison of two runs that differ
only by a notice (one spelling deprecated, the other not) compares them through
`without_notice_boxes`, since the notices print on standard output.

## Runtime-warning cleanliness

Every harness that invokes `ltl` MUST capture the invocation's stderr and fail the run if it contains a Perl runtime warning. A runtime warning (uninitialized value, substr outside of string, non-numeric argument, out-of-range date field, ...) is an unguarded data path — a bug that has not yet found the input that makes it fatal or wrong — and a harness that discards stderr certifies code it never looked at.

**The discriminator:** interpreter-emitted warnings always carry the suffix ` at <file> line <N>`; intentional `ltl` diagnostics printed to stderr never do. The check is:

```bash
if grep -qE ' at .+ line [0-9]+' "$stderr_capture"; then
    # hard failure — surface the deduplicated warnings plus the
    # asserts/produced_by/contract triple
fi
```

`produced_by` for this assertion is "whichever ltl code path the warning text names" — the warning itself carries the emitting line, so the failure output should include the (deduplicated, counted) warning lines.

**Obligations:**

- New harnesses include this check from the first commit; it is part of the capture step, not an optional extra assertion.
- The check is implemented once in `tests/lib/runtime-warnings.sh` (`assert_no_runtime_warnings <stderr_file> <context>`); harnesses source that library rather than re-implementing the pattern. Shared capture helpers (`tests/lib/csv-cache.sh`) perform the check at the point of capture so their consumers don't repeat it.
- Discarding stderr (`2>/dev/null`) in a harness is prohibited for the same reason as Trap 1 above — and this section extends that rule: even *captured-but-uninspected* stderr is a gap.
- When a capture helper is invoked via command substitution (`out=$(run_xxx ...)`), the check must run at the call site in the main shell — counters incremented inside the substituted function are lost with the subshell. The helper writes `<capture>.stderr`; the caller checks it (see `check_capture_warnings()` in `tests/validate-histogram-bin-counters.sh`).
- Splitting a previously merged (`2>&1`) capture relocates *intentional* ltl diagnostics out of the stdout capture: any assertion that greps for an intentional stderr message must be re-pointed at the stderr capture in the same change.

The rule exists because the `udm-counting` csv-output scenario exercised the exact code path of a per-message uninitialized-division bug and emitted 125 warnings on every run — invisibly, because no harness read stderr (Issue #326). The sweep that brought every harness under the check was Issue #341.

## Cached capture artifacts expire

A helper that caches an `ltl` capture so several harnesses can share it (`tests/lib/csv-cache.sh`) must decide whether a cached artifact may still be read back. Two rules, both derived from one incident (Issue #448): a `CI=1` run deliberately skips the cleanup so the next harness in the chain can reuse its capture, so a session that ends without `tests/cleanup-test-artifacts.sh` leaves its artifacts on disk indefinitely. Forty of them, three days old, were later read back by both consumers and validated 21 of 23 scenarios against an `ltl` that predated two of the columns the contract had since gained. Both harnesses failed against output that no version of the tool would produce, and the same cache would just as easily have passed a scenario it should have failed.

**A cached artifact has a validity period.** One hour: long enough for the chaining the cache exists for (the harnesses in a `CI=1` chain run minutes apart), short enough that nothing survives into another working session. Past it, the artifact is produced again.

**A cached artifact records what produced it.** Age alone does not cover a capture taken minutes ago from a tool that has since changed. The record is a digest of what decides the artifact's content — for the CSV cache, the whole `ltl` source and the column-rule spec the validators read. A digest of only the CSV-writing code was tried first and read stale captures silently: a value computed upstream of the writers (a statistic, a total, a projection) changed without changing the digest, and for up to an hour the harnesses validated the previous tool's output (Issue #616). A fresh capture costs about 8.5 minutes on the development host (17 s for the CSV-output harness's 140 captures, about 8 minutes for the statistics harness's 105), paid on the first run after an edit.

**The refresh is never silent, and an unanswerable question is never answered "fresh".** The run states that the artifacts were stale and are being produced again, with the reason. A cache that quietly serves the wrong artifact produces exactly the false confidence the missing-anchor rule exists to prevent — worse, because the harness reports a result about a tool it never ran. An artifact whose validity cannot be determined (no record, unreadable timestamp) is treated as stale.

The rules themselves are under test: `tests/validate-csv-output.sh` § cache-validity asserts each decision against a crafted artifact — no `ltl` run — and proves the refresh end to end on the smallest fixture scenario.

## A harness owns the directory it runs `ltl` in

A harness that invokes `ltl` with `-o` runs it in a directory the harness created and removes, never in the repository root or any other shared directory. Two rules follow, and both were broken at once by one scenario (Issue #527).

**A harness never identifies a produced artifact by its position in a directory it does not own.** The `directories-relative` scenario of `tests/validate-aggregate-export.sh` ran `ltl -o` from the repository root, swept every `*-LTL-AGGREGATE.yaml` and `*-LTL-STATS-*.csv` it found there into its own directory, and read `ls … | head -1`. `run_file_stamp()` names every product `YYYY-MM-DD_HHMMSS-…`, so lexical order is chronological order and `head -1` is "the oldest file present", not "the file this run wrote". A harness earlier in the chain had left an export in the root, and the scenario reported a directory list and a file count belonging to a run it had never performed, against a contract it appeared to be testing. Identify the artifact by what the run published (`-V aggregate-export` prints `file: <name>`) or, as there, by owning the only directory it can be in.

**A harness never deletes a file it did not create.** The same sweep and its `EXIT` trap ran unconditionally, whatever `head -1` had selected. A stranger export whose stamp sorted after the run's own was destroyed on a run that reported 3 passed, 0 failed — a user's `-o` output removed with no symptom. A glob `rm -f` aimed at the current working directory is the same defect wherever it appears.

**A product found and not written is a fail-fast diagnosis, not a cleanup.** When a harness finds an `ltl -o` product it did not write in its working directory, it fails naming the file, before any other action. The guard sits before any sweep, because destruction otherwise happens on green runs too. `.gitignore` covers all three product classes, so a leak never appears in `git status` and never reaches the session-start outstanding-state sweep: the harness is the only place it can surface.

**One directory per run, claimed, never reused.** A harness that names each run's directory from a label and then finds the run's products by searching that directory gets the wrong file whenever two runs share it. Two labels that differ only in case (`d-bytes` and `d-Bytes`) name one directory on a case-insensitive file system, the macOS default, and `find … -print -quit` returns whichever file the directory lists first: the scenario fails now and then, and passes now and then on the other run's product. A run helper creates its directory through `claim_run_dir()` (`tests/lib/run-dir.sh`), which fails, naming the directory, when it already exists, so a collision fails on every run and every file system. Labels that compare spellings name each run's role (`lower-`, `upper-`, `spelling-1-`), never the spelling alone.

Same failure class as § *Cached capture artifacts expire* (Issue #448): an artifact read back without establishing which run produced it.

## Colour rendering is controlled, never inherited

`ltl` decides whether to emit ANSI from two environment variables, checked in this order by `help_ansi_enabled()`: `FORCE_COLOR` (npm/chalk convention) turns ANSI on, then `NO_COLOR` (no-color.org) turns it off, then `-t STDOUT` decides. That precedence is deliberate and is not a harness concern. What *is* a harness concern is that both variables arrive from whatever shell launched the suite.

A harness never inherits them. It sources `tests/lib/colour-env.sh` and calls `neutralize_colour_env` once at start-up, before any `ltl` invocation; a scenario that asserts on colour then pins **both** variables through `with_ascii_colour` / `with_ansi_colour` rather than setting the one it happens to be naming.

Two reasons this is a rule and not a preference:

1. **Setting one variable does not control the mode.** The ASCII scenario in `validate-explain.sh` ran `NO_COLOR=1 "$LTL" --explain mean` — correct in a bare shell, and wrong in a terminal exporting `FORCE_COLOR`, where `FORCE_COLOR` wins the precedence and ANSI is emitted anyway. The scenario asserted on plain text and silently became a test of precedence it never intended to run. A colour-mode assertion controls both sides of the switch or it controls neither.
2. **The result must not depend on who launched the suite.** Release step 11 requires every `tests/validate-*.sh` to exit 0. With the variables inherited, the same commit was green from one terminal and red from another — `validate-explain.sh` 148/0 or 145/3, `validate-format-detection.sh` 192/0 or 191/1, `validate-format-registry.sh` 22/0 or 21/1 — with the failures reading as broken `--explain` rendering and broken `-lf` validation rather than as an environment artifact. The `produced_by` lines pointed into `help_ansi_enabled()`, `bs_bold()` and `bs_underline()`, and the misdirection cost an investigation during #436 before the three were established as pre-existing.

Consequences for harness authors:

- **The guard is applied to every harness, not to the ones observed failing.** Any harness matching an anchored pattern against `ltl` output is exposed: `print_usage()` renders its banner with ANSI wrapping under `FORCE_COLOR`, so an anchored `^Error: Unknown log format ...` stops matching — which is exactly how `validate-format-detection.sh` and `validate-format-registry.sh` failed without either one testing colour. A guard applied to the three known failures leaves the same latent inconsistency in the other twenty, and the next one surfaces as another misattributed investigation. Same reasoning as § *The log corpus is resolved, never composed*: a partially-applied environment override is worse than none.
- **One neutralisation surface.** `tests/lib/colour-env.sh` is it. A bare `unset FORCE_COLOR` or an inline `NO_COLOR=1` prefix on an `ltl` invocation is a review defect — that per-call-site handling is what produced the original failure.
- **Verify against a hostile environment, not a clean one.** A harness that inherits the ambient and one that neutralises it both pass from a shell where neither variable is set. The check is `FORCE_COLOR=3 CI=1 ./tests/validate-xxx.sh` against `env -u FORCE_COLOR -u NO_COLOR CI=1 ./tests/validate-xxx.sh`: the two runs must report identical counts.
- **Colour-adjacent surfaces are not all gated by `help_ansi_enabled()`.** ASCII-mode output still carries SGR 0/90/109 sequences from other colour paths; the bold/underline assertions match SGR 1/22/4/24 specifically. An assertion that greps for "any escape sequence" will misfire — match the codes the scenario is actually about.

## Self-documenting assertions

**Every assertion must answer three questions at the moment of failure, without the reader leaving the harness output:**

1. **What invariant of the application is being asserted?** A plain-language statement of the contract, not the regex. ("When no value a consumer would bin was observed this run, that consumer's block reports `path: feature_not_active` and no further fields.")
2. **Where in the application is that invariant produced?** A function name in `ltl` (not a line number — those drift). ("emit_bin_counter_mode_verbose() in ltl")
3. **What contract makes the invariant stable?** A pointer to the contract that lets the reader judge whether the failure is a real regression, a stale assertion, or a removed feature that should be restored. ("features/187-histogram-bin-counter-percentiles.md § Decision 8 — stability-contracted to harnesses; renames are breaking.")

These three pieces of information are recorded *with the assertion itself*, in the harness source. When the assertion fails, the harness surfaces all three alongside the regex pattern and the path to the captured output. The reader sees the failure and can act without opening any external file.

An assertion whose failure message is only the regex pattern is incomplete and must be rewritten.

**This rule exists because of a specific failure in this repository:** an assertion authored in one release was read cold three days later, after the section header it tested had been renamed. The reader had no way to determine from the harness itself whether the missing match meant (a) a real regression, (b) stale code, or (c) a feature that should be restored — three completely opposite remediations, no signal in the test. Hours of archaeology were needed to act on a one-line failure. Self-documenting assertions exist to make that archaeology unnecessary.

The reference implementation of this rule is `tests/validate-histogram-bin-counters.sh`. New harnesses should match its shape; existing harnesses are retrofitted under a separate ticket.

### Implementation shape

The exact API may evolve, but every assertion-runner in this repository must accept and surface the three documentation fields. A typical Bash shape:

```bash
assert_line "$out" \
    pattern     '^  path: feature_not_active$' \
    asserts     'A consumer whose feature is on but which observed no value it would bin reports `path: feature_not_active` and no further fields' \
    produced_by 'emit_bin_counter_mode_verbose() in ltl (the %feature_active observed-value gate)' \
    contract    'features/187-histogram-bin-counter-percentiles.md § R10 and § Decision 8 — stability-contracted; renames are breaking'
```

On failure, the harness prints:

```
  FAIL  no-values-observed
        pattern:     ^  path: feature_not_active$
        asserts:     A consumer whose feature is on but which observed no value it would bin reports `path: feature_not_active` and no further fields
        produced_by: emit_bin_counter_mode_verbose() in ltl (the %feature_active observed-value gate)
        contract:    features/187-histogram-bin-counter-percentiles.md § R10 and § Decision 8 — stability-contracted; renames are breaking
        (not found in /tmp/xxxxxx)
```

The reader can now act without leaving the failure output.

### When the assertion isn't a simple line grep

Some assertions don't fit the "match this regex against this output file" shape — for example, checking that multiple grep conditions ALL hold against an on-disk artifact, running a Perl one-liner to validate CSV well-formedness, or counting rows of a specific type. For those, use a sibling helper `assert_command` that takes the same documentation fields plus a `command` (eval'd; PASS if exit code 0) and a `label` (short human-readable summary for the PASS line, since the command itself is too verbose to print on every PASS).

```bash
assert_command \
    command     'grep -q "^selection,.*,-dmin=50$" ltl-index.csv && grep -q "^selection,.*,-dmin=100$" ltl-index.csv' \
    label       'both -dmin=50 and -dmin=100 selection rows preserved after write' \
    asserts     'After the run, the end-of-run write must preserve the pre-existing -dmin=50 selection row AND append a new -dmin=100 selection row' \
    produced_by 'write_index_file() in ltl (end-of-run #46 write side; merge-with-existing semantics)' \
    contract    'features/179-index-read-back.md § Interactions with existing features § "With write side (#46)"'
```

On failure, `assert_command` surfaces the `command` (so the reader can re-run it) plus all the documentation fields. Use `assert_line` for "match this regex in this file" and `assert_command` for everything else — both share the same three documentation field requirements.

## When a harness needs new observable state

If a harness needs to assert against application state that is not currently exposed via a `-V` section: open or update a ticket against the application requesting a new section (or a new field within an existing section). Do not work around the gap by grepping the bar graph, the summary table, or other rendered output.

The ticket should specify:
- Proposed section name (per the naming rules above) or the existing section it extends
- What invariant the harness needs to assert (the *asserts* field of one or more assertions)
- Where the invariant is produced in `ltl` (the *produced_by* field)
- Stability requirements (the *contract* field — what guarantees the harness needs)

The application implementation lands first; the harness lands after, asserting on the new section.

## When `-V` output changes

When modifying any `-V` section header, sub-section header, content key name, content format, or removing any of the above:

1. Consult this document's stability contract section. Renames and removals are breaking; additions are non-breaking.
2. Identify every consumer with `grep -r "=== name ===" tests/` (or the equivalent for the changed token).
3. Update every consumer in the same commit. Do not dribble updates across commits.
4. Run each scenario that reads the changed token, named with `--scenario`, and confirm it asserts (not merely that it exits 0); the whole harness runs at the completion gate. The "must fail on missing anchors" rule means an assertion that no longer finds its anchor will fail; if your change should preserve the assertion, update the anchor.
5. Update `docs/usage.md`, `README.md`, and `print_help()` in `ltl` for any user-visible surface change.
6. Update this document's reserved-names list if a name was added or removed.

A CLAUDE.md rule points to this section for any contributor (human or LLM-driven) editing `-V`.

## When this document changes

The rules above are derived from incidents. Add new rules when an incident reveals a class of failure not yet covered; remove rules only when the incident class no longer applies (and record why, in the commit message).

Render-invariant harnesses (the category above) were added after Issue #292: three duration-display bugs shipped — values rendered with no unit (`58` instead of `58ms`), zero rendered without a unit, and synthesized sub-millisecond precision on a millisecond-resolution source — because the only display coverage was snapshot regression, which freezes output and cannot catch a buggy-but-stable value. No harness asserted the *invariants* the rendered surface must hold to, so the snapshots simply froze the bugs as "correct."

The core-mandate rule (above) was added after Issue #619: message consolidation went through weeks of changes with harnesses for each mechanism an issue touched (sensitivity thresholds, the final-pass skip, key cuts, levels kept apart) and none for its mandate, merging similar messages while every occurrence and its data stays accounted for exactly once. One change more than doubled the largest grouped row and passed every harness. The result happened to be correct; a wrong one would have passed equally.

## See also

- `ltl --help` — current `-V` surface and known section names
- `ltl -V list` — runtime-discoverable registry of section names and one-line descriptions
- Issue #226 — framework that this document is built on
- `.claude/rules/ltl-source.md`, `.claude/rules/harnesses.md` and CLAUDE.md § Where to look — the mandatory pointers back to this document
