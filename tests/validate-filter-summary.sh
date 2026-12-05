#!/usr/bin/env bash
# validate-filter-summary.sh - the run's line accounting as the funnel it
# passed through, observed on -V filter-summary (Issue #503).
#
# Every line read is exactly one of: unmatched by any format, excluded by a
# criterion after matching (counted per cause), or included. One scenario per
# cause proves its counter against a fixture whose drop count is known by
# construction; the identities lines_read = lines_unmatched + lines_excluded +
# lines_included and lines_excluded = sum of the five causes hold on every
# scenario; the same counters are read back from the two other surfaces that
# print them (-V format-detection / classification and -V benchmark-data); and
# the run summary table carries no new row.
#
# Contract: features/503-yaml-aggregate-export.md section
# "-V filter-summary section contract"; tests/HARNESS-DESIGN.md.
#
# Invocation shape (HARNESS-DESIGN.md section Invocation coherence): every
# assertion reads a -V section or the run summary, so each run takes the
# coarsest bucket, no empty buckets, the smallest table and no index
# (-bs 1440 -oe -n 1 -ni); -osum is dropped only where the summary is read.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
LTL="${LTL:-$REPO_DIR/ltl}"
FIXTURES="$REPO_DIR/tests/fixtures"

# shellcheck source=lib/runtime-warnings.sh
source "$SCRIPT_DIR/lib/runtime-warnings.sh"
# shellcheck source=lib/colour-env.sh
source "$SCRIPT_DIR/lib/colour-env.sh"
# shellcheck source=lib/scenario-select.sh
source "$SCRIPT_DIR/lib/scenario-select.sh"
# shellcheck source=lib/notices.sh
source "$SCRIPT_DIR/lib/notices.sh"
neutralize_colour_env

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ ! -x "$LTL" ]]; then
    echo "ERROR: ltl not found or not executable at $LTL"
    exit 1
fi

pass=0
fail=0
failures=()
current_scenario=""

CONTRACT='features/503-yaml-aggregate-export.md section -V filter-summary section contract - key names and the funnel identities are stability-contracted (HARNESS-DESIGN.md section Stability contract)'
PRODUCER='emit_filter_summary_verbose() in ltl'

# Self-documenting assertion: a line matching `pattern` must be present.
assert_line() {
    local outfile="$1"
    shift
    local pattern asserts produced_by contract
    while [[ $# -gt 0 ]]; do
        case "$1" in
            pattern)     pattern="$2";     shift 2 ;;
            asserts)     asserts="$2";     shift 2 ;;
            produced_by) produced_by="$2"; shift 2 ;;
            contract)    contract="$2";    shift 2 ;;
            *) echo "assert_line: unknown field '$1'"; exit 2 ;;
        esac
    done
    : "${pattern:?assert_line requires pattern}"
    : "${asserts:?assert_line requires asserts}"
    : "${produced_by:?assert_line requires produced_by}"
    : "${contract:?assert_line requires contract}"

    if grep -qE "$pattern" "$outfile"; then
        echo "  PASS  $current_scenario :: $pattern"
        pass=$((pass + 1))
    else
        echo "  FAIL  $current_scenario"
        echo "        pattern:     $pattern"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        echo "        (not found in $outfile)"
        fail=$((fail + 1))
        failures+=("$current_scenario :: $pattern")
    fi
}

# Contracted absence: a line matching `pattern` must NOT be present. A
# missing capture is a hard failure, never a pass, and so is a notices file
# holding MISSING-SECTION (notice_lines found no notices section): the run
# wrote nothing to read the absence against (tests/HARNESS-DESIGN.md Trap 13).
assert_absent() {
    local outfile="$1"
    shift
    local pattern asserts produced_by contract
    while [[ $# -gt 0 ]]; do
        case "$1" in
            pattern)     pattern="$2";     shift 2 ;;
            asserts)     asserts="$2";     shift 2 ;;
            produced_by) produced_by="$2"; shift 2 ;;
            contract)    contract="$2";    shift 2 ;;
            *) echo "assert_absent: unknown field '$1'"; exit 2 ;;
        esac
    done
    : "${pattern:?assert_absent requires pattern}"
    : "${asserts:?assert_absent requires asserts}"
    : "${produced_by:?assert_absent requires produced_by}"
    : "${contract:?assert_absent requires contract}"

    if [[ ! -f "$outfile" ]]; then
        echo "  FAIL  $current_scenario :: capture file missing: $outfile" >&2
        fail=$((fail + 1))
        failures+=("$current_scenario :: missing capture for absence check")
        return
    fi
    if grep -qx 'MISSING-SECTION' "$outfile"; then
        echo "  FAIL  $current_scenario"
        echo "        pattern:     $pattern (contracted ABSENT; nothing to read it against: the run printed no notices section)"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        fail=$((fail + 1))
        failures+=("$current_scenario :: absent: $pattern (no notices section)")
        return
    fi
    if grep -qE "$pattern" "$outfile"; then
        echo "  FAIL  $current_scenario"
        echo "        pattern:     $pattern (contracted ABSENT, but found)"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        fail=$((fail + 1))
        failures+=("$current_scenario :: absent-pattern found: $pattern")
    else
        echo "  PASS  $current_scenario :: absent: $pattern"
        pass=$((pass + 1))
    fi
}

# Equality between two integers read from surfaces, with the same triple.
assert_equal() {
    local label="$1" left="$2" right="$3"
    shift 3
    local asserts produced_by contract
    while [[ $# -gt 0 ]]; do
        case "$1" in
            asserts)     asserts="$2";     shift 2 ;;
            produced_by) produced_by="$2"; shift 2 ;;
            contract)    contract="$2";    shift 2 ;;
            *) echo "assert_equal: unknown field '$1'"; exit 2 ;;
        esac
    done
    : "${asserts:?assert_equal requires asserts}"
    : "${produced_by:?assert_equal requires produced_by}"
    : "${contract:?assert_equal requires contract}"
    if [[ -n "$left" && -n "$right" && "$left" -eq "$right" ]]; then
        echo "  PASS  $current_scenario :: $label ($left == $right)"
        pass=$((pass + 1))
    else
        echo "  FAIL  $current_scenario :: $label ('$left' != '$right')"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        fail=$((fail + 1))
        failures+=("$current_scenario :: $label")
    fi
}

# Read `key: N` from a captured section into the variable named by the third
# argument. A key that is absent is a hard failure here (a lookup that matches
# nothing is never a pass), reported through the same accounting so the run
# continues to the summary. Called directly, never inside $( ), so the
# failure is counted (HARNESS-DESIGN.md Trap 12).
section_value() {
    local outfile="$1" key="$2" var="$3"
    local v
    printf -v "$var" '%s' ""
    v=$(grep -E "^${key}: [0-9]+$" "$outfile" | head -1 | sed -E 's/^[^:]+: //') || v=""
    if [[ -z "$v" ]]; then
        echo "  FAIL  $current_scenario :: key '$key' absent from $outfile" >&2
        fail=$((fail + 1))
        failures+=("$current_scenario :: key $key absent")
        return
    fi
    printf -v "$var" '%s' "$v"
}

# Read a benchmark-data TSV row (`key<TAB>N`).
benchmark_value() {
    local outfile="$1" key="$2" var="$3"
    local v
    printf -v "$var" '%s' ""
    v=$(grep -E "^${key}	[0-9]+$" "$outfile" | head -1 | cut -f2) || v=""
    if [[ -z "$v" ]]; then
        echo "  FAIL  $current_scenario :: benchmark-data row '$key' absent from $outfile" >&2
        fail=$((fail + 1))
        failures+=("$current_scenario :: benchmark-data row $key absent")
        return
    fi
    printf -v "$var" '%s' "$v"
}

# A scenario's run failed: count it once, name the scenario in $runs_failed,
# and leave the checks that read its capture to be skipped (HARNESS-DESIGN.md
# Trap 13). Usage: run_failed <what> [stderr-file]
runs_failed=" "
run_failed() {
    {
        echo "  FAIL  $current_scenario :: $1"
        echo "        asserts:     the scenario's ltl run exits 0 and writes the section or table its checks read"
        echo "        produced_by: emit_filter_summary_verbose() and print_summary_table() in ltl"
        echo "        contract:    tests/HARNESS-DESIGN.md Trap 13 - a check made against a run that did not happen is skipped, its cause counted once"
        if [[ -n "${2:-}" ]]; then sed 's/^/        | /' "$2"; fi
    } >&2
    fail=$((fail + 1)); failures+=("$current_scenario :: $1")
    runs_failed+="$current_scenario "
}
skip_checks() {
    echo "  SKIP  $current_scenario :: the checks reading that run's capture (the run gave nothing to read)"
}
run_ok() { [[ "$runs_failed" != *" $1 "* ]]; }

# Run ltl with the four sections the scenarios read. Extra args precede the
# log. Names the capture path in $sections_out; stderr sits beside it as
# <capture>.stderr. A run that exits non-zero or lacks the filter-summary
# section is counted by run_failed and returns 1. Called directly, never inside
# $( ), so the failures it counts are kept (HARNESS-DESIGN.md Trap 12).
sections_out=""
run_sections() {
    local log="$1"
    shift
    local outfile="$TMP_DIR/$current_scenario.out"
    sections_out=""
    set +e
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 -osum \
        -V filter-summary,format-detection,benchmark-data,profile,notices "$@" "$log" \
        > "$outfile" 2>"$outfile.stderr"
    local ec=$?
    set -e
    if [[ "$ec" -ne 0 ]]; then
        run_failed "ltl exited $ec" "$outfile.stderr"
        return 1
    fi
    if ! grep -qE '^=== filter-summary ===$' "$outfile"; then
        run_failed "filter-summary section header not found in $outfile"
        return 1
    fi
    notice_lines "$outfile" > "$outfile.notices"
    if ! assert_no_runtime_warnings "$outfile.stderr" "$current_scenario"; then
        fail=$((fail + 1))
        failures+=("$current_scenario :: perl-runtime-warnings-on-stderr")
    fi
    sections_out="$outfile"
}

# The identities every scenario must satisfy, plus the two cross-surface
# read-backs: format-detection / classification prints the run's unmatched
# total from the same counter, benchmark-data re-emits read / excluded /
# included (HARNESS-DESIGN.md: one source, two surfaces).
assert_funnel_identities() {
    local out="$1"
    local read unmatched excluded included tw pr fi nu ot
    section_value "$out" lines_read read
    section_value "$out" lines_unmatched unmatched
    section_value "$out" lines_excluded excluded
    section_value "$out" lines_included included
    section_value "$out" excluded_time_window tw
    section_value "$out" excluded_profile pr
    section_value "$out" excluded_filter fi
    section_value "$out" excluded_numeric nu
    section_value "$out" excluded_other ot
    [[ -z "$read$unmatched$excluded$included$tw$pr$fi$nu$ot" ]] && return
    assert_equal "read = unmatched + excluded + included" "$read" $((unmatched + excluded + included)) \
        asserts 'Every line read is exactly one of unmatched, excluded or included; the three stages partition lines_read' \
        produced_by "$PRODUCER" \
        contract "$CONTRACT - the funnel identity"
    assert_equal "excluded = sum of causes" "$excluded" $((tw + pr + fi + nu + ot)) \
        asserts 'lines_excluded is the sum of the five per-cause counters, nothing more' \
        produced_by 'lines_excluded_total() in ltl' \
        contract "$CONTRACT - lines_excluded definition"
    local fd_unmatched bd_read bd_excluded bd_included
    section_value "$out" unmatched_lines fd_unmatched
    assert_equal "format-detection unmatched_lines" "$fd_unmatched" "$unmatched" \
        asserts 'The classification sub-section of -V format-detection prints the run unmatched total from the same counter' \
        produced_by 'emit_format_detection_verbose() in ltl (classification sub-section, unmatched_lines)' \
        contract "$CONTRACT - lines_unmatched is the value format-detection / classification prints as unmatched_lines"
    benchmark_value "$out" lines_read bd_read
    benchmark_value "$out" lines_excluded bd_excluded
    benchmark_value "$out" lines_included bd_included
    assert_equal "benchmark-data lines_read" "$bd_read" "$read" \
        asserts 'benchmark-data re-emits lines_read from the same variable' \
        produced_by 'print_verbose_output() in ltl (benchmark-data lines_read row)' \
        contract 'tests/HARNESS-DESIGN.md section one source, two surfaces'
    assert_equal "benchmark-data lines_excluded" "$bd_excluded" "$excluded" \
        asserts 'benchmark-data re-emits lines_excluded through the one sum lines_excluded_total()' \
        produced_by 'print_verbose_output() in ltl (benchmark-data lines_excluded row)' \
        contract 'tests/HARNESS-DESIGN.md section one source, two surfaces; features/503-yaml-aggregate-export.md D12'
    assert_equal "benchmark-data lines_included" "$bd_included" "$included" \
        asserts 'benchmark-data re-emits lines_included from the same variable' \
        produced_by 'print_verbose_output() in ltl (benchmark-data lines_included row)' \
        contract 'tests/HARNESS-DESIGN.md section one source, two surfaces'
}

# One per-cause scenario: run, assert the counter, assert the identities.
# Arguments: name, fixture, key, expected, asserts-text, then ltl options.
cause_scenario() {
    local name="$1" fixture="$2" key="$3" expected="$4" asserts="$5"
    shift 5
    scenario_wanted "$name" || return 0
    current_scenario="$name"
    local out
    run_sections "$fixture" "$@" || { skip_checks; return 0; }
    out="$sections_out"
    assert_line "$out" pattern "^${key}: ${expected}\$" \
        asserts "$asserts" \
        produced_by "$PRODUCER" \
        contract "$CONTRACT"
    assert_funnel_identities "$out"
}

# Scenario selector (tests/HARNESS-DESIGN.md section The scenario selector).
scenario_register unmatched \
                  time-window-absolute \
                  time-window-time-of-day \
                  profile-fold \
                  content-filter \
                  outcome-filter \
                  numeric-threshold \
                  vocabulary-rejection \
                  csv-unparseable-row \
                  highlight \
                  combined-causes \
                  impossible-date \
                  timestamped-unmatched \
                  continuation-unmatched \
                  gc-unread-lines \
                  time-window-forms \
                  summary-table-unchanged
scenario_parse_args "$@"

echo "Validating -V filter-summary line accounting (Issue #503)"
echo ""

# --- no filter: nothing excluded, the one unrecognised line is unmatched ---
cause_scenario unmatched "$FIXTURES/message-control-characters-unmatched.txt" \
    lines_unmatched 1 \
    'The space-led continuation line no format recognises is the one unmatched line; the two matched lines are included'
if scenario_wanted unmatched && run_ok unmatched; then
    out="$TMP_DIR/unmatched.out"
    assert_line "$out" pattern '^lines_excluded: 0$' \
        asserts 'With no criterion in force nothing is excluded: unmatched is not excluded' \
        produced_by "$PRODUCER" contract "$CONTRACT"
    assert_line "$out" pattern '^lines_included: 2$' \
        asserts 'The two matched lines pass every gate' \
        produced_by "$PRODUCER" contract "$CONTRACT"
fi

# --- time window: absolute bound, and time-of-day bound ---
# tomcat-access-duration-spread.txt: 434 lines over 14.5 h from 00:00 on
# 2025-05-07; 360 fall before noon, 74 at or after it.
cause_scenario time-window-absolute "$FIXTURES/tomcat-access-duration-spread.txt" \
    excluded_time_window 360 \
    'An absolute -st drops every line before the bound: 360 of the 434 lines precede 12:00 on the fixture day' \
    -st "2025-05-07 12:00:00"
cause_scenario time-window-time-of-day "$FIXTURES/tomcat-access-duration-spread.txt" \
    excluded_time_window 360 \
    'A time-of-day -st drops the same 360 lines through the repeating daily window' \
    -st "12:00"

# --- profile fold: five daily lines Wed..Sun, -pr workday drops Sat and Sun ---
cause_scenario profile-fold "$FIXTURES/profile-weekend-fold.txt" \
    excluded_profile 2 \
    'The two weekend lines fold to no day under -pr workday and are counted as profile drops' \
    -pr workday
if scenario_wanted profile-fold && run_ok profile-fold; then
    out="$TMP_DIR/profile-fold.out"
    assert_line "$out" pattern '^samples_dropped: 2$' \
        asserts 'excluded_profile reads the same counter -V profile prints as samples_dropped' \
        produced_by 'emit_profile_verbose() in ltl' \
        contract 'features/451-weekday-weekend-profile-modes.md section -V profile section contract; features/503-yaml-aggregate-export.md D12 (the fold is its own cause, read from $profile_dropped_samples)'
fi

# --- content filter: five /store/catalog lines of the ten ---
cause_scenario content-filter "$FIXTURES/http-status-families.txt" \
    excluded_filter 5 \
    '-e drops the five lines whose request path matches; the content and outcome filters share one cause' \
    -e catalog

# --- outcome filter: the four 4xx/5xx lines are the failures ---
cause_scenario outcome-filter "$FIXTURES/http-status-families.txt" \
    excluded_filter 4 \
    '-ef drops the four lines the access-log rule classifies as failures (two 4xx, two 5xx)' \
    -ef

# --- numeric thresholds: 19 lines, 4 carry a duration inside [100,200] ---
cause_scenario numeric-threshold "$FIXTURES/numeric-highlight-boundary.txt" \
    excluded_numeric 15 \
    '-dmin 100 -dmax 200 keeps at-min, inside, at-max and cross-both; the other 15 lines, the one with no duration among them, are numeric drops' \
    -dmin 100 -dmax 200
if scenario_wanted numeric-threshold && run_ok numeric-threshold; then
    out="$TMP_DIR/numeric-threshold.out"
    assert_line "$out" pattern '^lines_included: 4$' \
        asserts 'Exactly the four in-range lines survive' \
        produced_by "$PRODUCER" contract "$CONTRACT"
fi

# --- other: a level outside the vocabulary ---
cause_scenario vocabulary-rejection "$FIXTURES/log-level-outside-vocabulary.txt" \
    excluded_other 1 \
    'A matched line whose level is not in the log-level vocabulary is dropped at the category gate and counted as other'

# --- unmatched: a CSV row whose timestamp cannot be placed, beside the CSV metadata line (D22) ---
if scenario_wanted csv-unparseable-row; then
    current_scenario="csv-unparseable-row"
    printf 'timestamp,latency\n2026-06-01 10:00:05,12\nnot-a-timestamp,34\n2026-06-01 10:02:05,56\n' > "$TMP_DIR/bad-row.csv"
    if run_sections "$TMP_DIR/bad-row.csv" -udm latency:ms:mean; then
        out="$sections_out"
        assert_line "$out" pattern '^excluded_other: 0$' \
            asserts 'A CSV row whose timestamp is neither epoch nor ISO is never matched, so no exclusion cause counts it' \
            produced_by 'the shape test of the CSV block csv_block_src() generates, before the csv row counts as a match in read_and_process_logs() in ltl' \
            contract 'features/640-csv-unplaced-rows-silent.md D1 (a CSV row without a parsable timestamp is read and not matched)'
        assert_line "$out" pattern '^lines_unmatched: 2$' \
            asserts 'The CSV header line (metadata, D22) and the row whose timestamp cannot be placed (640 D1) both count as unmatched' \
            produced_by 'note_unmatched_line() in ltl, called at the CSV header stash and for a csv row its block does not place' \
            contract 'features/503-yaml-aggregate-export.md D22 (a CSV file first line is metadata and counts as unmatched); features/640-csv-unplaced-rows-silent.md D1'
        assert_line "$out" pattern '^lines_included: 2$' \
            asserts 'The two well-formed rows are included' \
            produced_by "$PRODUCER" contract "$CONTRACT"
        assert_funnel_identities "$out"
    else
        skip_checks
    fi
fi

# --- highlight: never a drop; the sister row counts the highlighted subset ---
cause_scenario highlight "$FIXTURES/http-status-families.txt" \
    lines_highlighted 3 \
    'A highlight marks the three /store/orders lines without excluding anything' \
    -h orders
if scenario_wanted highlight && run_ok highlight; then
    out="$TMP_DIR/highlight.out"
    assert_line "$out" pattern '^lines_excluded: 0$' \
        asserts 'A highlight criterion drops no line' \
        produced_by "$PRODUCER" contract "$CONTRACT"
fi

# --- every cause at once: the sum identity across causes ---
cause_scenario combined-causes "$FIXTURES/http-status-families.txt" \
    lines_excluded 8 \
    '-e catalog drops the five catalog lines first, then -ef drops the three failures among the rest (403 and 500 on /store/orders, 404 on /store/missing); lines_excluded is their sum' \
    -e catalog -ef

# --- the run summary table is unchanged: no accounting row is added ---

TIMESTAMPED_CONTRACT='features/682-method-server-class-logger.md D2, D3 and the notice wording; features/503-yaml-aggregate-export.md section -V filter-summary section contract (lines_unmatched_timestamped)'

# --- unmatched: a line whose date cannot exist, on every per-line arm ---
# The scanned ISO arm (month 13 and 30 February), the Apache common log date
# (31 June), the asctime date (30 February) in one run, then a CSV row dated
# 30 February. Each such line is read and not matched; the run continues and
# says so once per format after the read.
if scenario_wanted impossible-date; then
    current_scenario="impossible-date"
    IMPOSSIBLE_CONTRACT='features/611-timestamp-acceptance.md C3, C4, C5 (a line whose date cannot exist is not matched, counted, and noted once per run per format); AC1, AC2, AC4'
    if run_sections "$FIXTURES/impossible-date-application.txt" "$FIXTURES/impossible-date-access.txt" "$FIXTURES/impossible-date-connector.txt"; then
        out="$sections_out"
        assert_line "$out" pattern '^lines_unmatched_impossible_date: 4$' \
            asserts 'Month 13 and 30 February on the scanned ISO arm, 31 June on the Apache date and 30 February on the asctime date: four lines not matched because their date cannot exist, and the run continues' \
            produced_by 'the impossible-date branch format_timestamp_src() emits into each scan block; timestamp_impossible_total() in ltl' \
            contract "$IMPOSSIBLE_CONTRACT"
        assert_line "$out" pattern '^lines_unmatched: 4$' \
            asserts 'The four lines are unmatched, nothing else is' \
            produced_by 'note_unmatched_line() in ltl, for a line the scan sub returns no entry for' \
            contract "$IMPOSSIBLE_CONTRACT"
        assert_line "$out" pattern '^lines_included: 7$' \
            asserts 'The seven valid lines are included and none is placed at another line time: an impossible line contributes nothing' \
            produced_by "$PRODUCER" contract "$IMPOSSIBLE_CONTRACT"
        assert_funnel_identities "$out"
        assert_line "$out.notices" pattern "^date-cannot-exist \\| thingworx_standard \\| 2 of 5 lines of this format were not matched because their date cannot exist under its date layout \\| " \
            asserts 'One note per format after the read, with the count and no file name, line number or value' \
            produced_by 'defer_timestamp_impossible_notes() in ltl' \
            contract "$IMPOSSIBLE_CONTRACT"
        assert_line "$out.notices" pattern "^date-cannot-exist \\| access_common_duration_thread_session \\| 1 of 3 lines of this format were not matched because their date cannot exist under its date layout \\| " \
            asserts 'The Apache common log date has the same outcome and note as the ISO arm' \
            produced_by 'defer_timestamp_impossible_notes() in ltl' \
            contract "$IMPOSSIBLE_CONTRACT"
        assert_line "$out.notices" pattern "^date-cannot-exist \\| apache_mod_jk \\| 1 of 3 lines of this format were not matched because their date cannot exist under its date layout \\| " \
            asserts 'The asctime date has the same outcome and note as the ISO arm' \
            produced_by 'defer_timestamp_impossible_notes() in ltl' \
            contract "$IMPOSSIBLE_CONTRACT"
        assert_absent "$out.notices" pattern 'line [0-9]+|previous line' \
            asserts 'No note per line or per file, and no line is kept at the previous line time' \
            produced_by 'format_probe_signal() in ltl' \
            contract 'features/log-format-registry.md D52 as amended 2026-09-30; features/611-timestamp-acceptance.md C5'
        assert_line "$out" pattern '^lines_unmatched_timestamped: 0$' \
            asserts 'A line whose date cannot exist matched its format shape before it was rejected, so it is not among the lines no format matched, though it begins with a timestamp' \
            produced_by 'the shape-rejected mark the impossible-date branch sets, read at the no-match site of read_and_process_logs() in ltl' \
            contract "$TIMESTAMPED_CONTRACT"
        assert_absent "$out.notices" pattern '^line-not-matched ' \
            asserts 'The lines whose date cannot exist are reported by their own notice only' \
            produced_by 'the line-not-matched producer in read_and_process_logs() in ltl' \
            contract "$TIMESTAMPED_CONTRACT"
    else
        skip_checks
    fi
    if current_scenario=impossible-date-csv run_sections "$FIXTURES/impossible-date-csv.txt" -udm value::max; then
        csv_out="$sections_out"
        assert_line "$csv_out" pattern '^lines_unmatched_impossible_date: 1$' \
            asserts 'A CSV row dated 30 February under the order its file is read in is not matched, and the run continues' \
            produced_by 'the impossible-date branch format_timestamp_src() emits into the CSV block csv_block_src() generates' \
            contract "$IMPOSSIBLE_CONTRACT; supersedes features/615-csv-registry-entry.md D7"
        assert_line "$csv_out" pattern '^lines_included: 2$' \
            asserts 'The two valid rows are included' \
            produced_by "$PRODUCER" contract "$IMPOSSIBLE_CONTRACT"
        assert_funnel_identities "$csv_out"
        assert_line "$csv_out.notices" pattern "^date-cannot-exist \\| csv \\| 1 of 3 lines of this format were not matched because their date cannot exist under its date layout \\| " \
            asserts 'A CSV row has the same outcome and note as a scanned line' \
            produced_by 'defer_timestamp_impossible_notes() in ltl' \
            contract "$IMPOSSIBLE_CONTRACT"
    else
        current_scenario=impossible-date-csv skip_checks
    fi
fi

# --- unmatched lines that begin with a timestamp (D2, D3) ---
# unmatched-timestamped-line.txt: four method-server lines, one tab-led
# stack frame (line 3) and one dated line in no layout ltl reads (line 4).
cause_scenario timestamped-unmatched "$FIXTURES/unmatched-timestamped-line.txt" \
    lines_unmatched_timestamped 1 \
    'The dated line in no known layout is the one unmatched line that begins with a timestamp; the stack frame is unmatched and not counted here'
if scenario_wanted timestamped-unmatched && run_ok timestamped-unmatched; then
    out="$TMP_DIR/timestamped-unmatched.out"
    assert_line "$out" pattern '^lines_unmatched: 2$' \
        asserts 'Both the dated line and the stack frame are unmatched' \
        produced_by "$PRODUCER" contract "$CONTRACT"
    assert_equal "one line-not-matched notice" "$(notice_kind_count "$out" line-not-matched)" 1 \
        asserts 'The run raises one notice for the dated line no format matched' \
        produced_by 'the line-not-matched producer in read_and_process_logs() in ltl' \
        contract "$TIMESTAMPED_CONTRACT"
    assert_line "$out.notices" pattern '^line-not-matched \| - \| 1 line begins with a timestamp but matches no format, so it is not included \| [^|]*unmatched-timestamped-line\.txt \(first at line 4\) \| -$' \
        asserts 'The notice states the count once and names the file and its first such line; one file, so no per-file count; no remedy' \
        produced_by 'the line-not-matched producer in read_and_process_logs() in ltl' \
        contract "$TIMESTAMPED_CONTRACT"
fi

# The committed method-server fixture: 21 records and 30 continuation lines,
# none of which begins with a timestamp.
cause_scenario continuation-unmatched "$FIXTURES/format-detection/windchill-method-server.txt" \
    lines_unmatched_timestamped 0 \
    'Continuation lines (stack frames, Caused by:, property dumps, blank lines) carry no timestamp and are not counted'
if scenario_wanted continuation-unmatched && run_ok continuation-unmatched; then
    out="$TMP_DIR/continuation-unmatched.out"
    assert_line "$out" pattern '^lines_unmatched: 30$' \
        asserts 'The 30 continuation lines are unmatched' \
        produced_by "$PRODUCER" contract "$CONTRACT"
    assert_absent "$out.notices" pattern '^line-not-matched ' \
        asserts 'A file whose only unmatched lines are continuation lines raises no line-not-matched notice' \
        produced_by 'the line-not-matched producer in read_and_process_logs() in ltl' \
        contract "$TIMESTAMPED_CONTRACT"
fi

# gc-concurrent-cycle.txt: four pause lines and two concurrent cycles, each
# written as a start and an end line (lines 3, 6, 7, 8), which the G1
# format leaves unread on purpose.
cause_scenario gc-unread-lines "$FIXTURES/gc-concurrent-cycle.txt" \
    lines_unmatched_timestamped 4 \
    'The four concurrent-cycle lines begin with a timestamp and no format reads them'
if scenario_wanted gc-unread-lines && run_ok gc-unread-lines; then
    out="$TMP_DIR/gc-unread-lines.out"
    assert_line "$out.notices" pattern '^line-not-matched \| - \| 4 lines begin with a timestamp but match no format, so they are not included \| [^|]*gc-concurrent-cycle\.txt \(first at line 3\) \| -$' \
        asserts 'A GC log raises the notice for the lines its format leaves unread on purpose' \
        produced_by 'the line-not-matched producer in read_and_process_logs() in ltl' \
        contract "$TIMESTAMPED_CONTRACT; features/382-gc-log-g1-format-coverage.md D41"
fi

# --- time window: the accepted forms of a bound, and a bound in none of them ---
# The same 360 lines precede 12:00 on the fixture day whichever separator the
# bound is written with; a value in no accepted form, or naming a date that
# cannot exist, is refused before any file is read.
if scenario_wanted time-window-forms; then
    current_scenario="time-window-forms"
    FORMS_CONTRACT='features/611-timestamp-acceptance.md C6, C7 (one parser for -st and -et, either separator, a usage error naming the forms); AC6, AC7'
    for bound in "2025-05-07T12:00:00" "2025-05-07T12:00" "2025-05-07T11:59:59.999"; do
        if current_scenario="time-window-forms-$bound" run_sections "$FIXTURES/tomcat-access-duration-spread.txt" -st "$bound"; then
            out="$sections_out"
            assert_line "$out" pattern '^excluded_time_window: 360$' \
                asserts "-st $bound drops the same 360 lines as the space form: the T separator, a bound without seconds and a fraction are read whole" \
                produced_by 'iso_timestamp_parts() through the -st/-et settlement in adapt_to_command_line_options() in ltl' \
                contract "$FORMS_CONTRACT"
            assert_funnel_identities "$out"
        else
            current_scenario="time-window-forms-$bound" skip_checks
        fi
    done
    for bad in "-st:2025-13-01 00:00:00" "-et:2025-02-30" "-st:yesterday" "-et:25:00"; do
        flag=${bad%%:*}; value=${bad#*:}
        err="$TMP_DIR/time-window-forms-bad.stderr"
        set +e
        "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 "$flag" "$value" "$FIXTURES/tomcat-access-duration-spread.txt" > "$TMP_DIR/time-window-forms-bad.out" 2> "$err"
        ec=$?
        set -e
        refusal="^.*Error: Invalid $flag timestamp '$value'\\. Accepted forms: YYYY-MM-DD, optionally followed by a space or T and HH:MM\\[:SS\\[\\.fraction\\]\\] \\(an absolute bound\\), or HH:MM\\[:SS\\[\\.fraction\\]\\] alone"
        assert_line "$err" pattern "$refusal" \
            asserts 'The usage error names the value and the accepted forms' \
            produced_by 'adapt_to_command_line_options() in ltl (the -st/-et settlement)' \
            contract "$FORMS_CONTRACT"
        # The exit code and the absences read a refused run: any failure exits
        # non-zero, and a run that printed nothing holds no forbidden text.
        if ! grep -qE "$refusal" "$err"; then
            echo "  SKIP  $current_scenario :: $flag '$value' exit code and absences (the run printed no refusal)"
            continue
        fi
        assert_equal "$flag '$value' exits 1" "$ec" 1 \
            asserts "A $flag value in no accepted form, or naming a date or time that cannot exist, is a usage error" \
            produced_by 'adapt_to_command_line_options() in ltl (the -st/-et settlement)' \
            contract "$FORMS_CONTRACT"
        assert_absent "$err" pattern 'Time/Piece|strptime| at .* line [0-9]+' \
            asserts 'No Perl module text reaches the user' \
            produced_by 'adapt_to_command_line_options() in ltl' \
            contract "$FORMS_CONTRACT"
        assert_absent "$TMP_DIR/time-window-forms-bad.out" pattern 'LINES READ' \
            asserts 'Nothing is read: the bound is refused before the first file' \
            produced_by 'adapt_to_command_line_options() in ltl' \
            contract "$FORMS_CONTRACT"
    done
fi

if scenario_wanted summary-table-unchanged; then
    current_scenario="summary-table-unchanged"
    out="$TMP_DIR/summary.out"
    set +e
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 -e catalog "$FIXTURES/http-status-families.txt" > "$out" 2>"$out.stderr"
    ec=$?
    set -e
    if [[ "$ec" -ne 0 ]]; then
        run_failed "ltl exited $ec" "$out.stderr"
    elif ! grep -qE 'LINES READ' "$out"; then
        run_failed "the run summary table not found in $out"
    fi
    if run_ok "$current_scenario"; then
        if ! assert_no_runtime_warnings "$out.stderr" "$current_scenario"; then
            fail=$((fail + 1)); failures+=("$current_scenario :: perl-runtime-warnings-on-stderr")
        fi
        assert_line "$out" pattern 'LINES READ +10' \
            asserts 'The run summary keeps its LINES READ row' \
            produced_by 'print_summary_table() in ltl' \
            contract 'features/503-yaml-aggregate-export.md D12 - the run summary table does not change'
        assert_line "$out" pattern 'LINES INCLUDED +5' \
            asserts 'The run summary keeps its LINES INCLUDED row' \
            produced_by 'print_summary_table() in ltl' \
            contract 'features/503-yaml-aggregate-export.md D12 - the run summary table does not change'
        assert_absent "$out" pattern 'LINES (EXCLUDED|UNMATCHED)' \
            asserts 'No excluded or unmatched row joins the run summary; the accounting lives on -V filter-summary and in the aggregate export' \
            produced_by 'print_summary_table() in ltl' \
            contract 'features/503-yaml-aggregate-export.md D12 - the summary stays exactly as it is'
    else
        skip_checks
    fi
fi


echo ""
echo "Results: $pass passed, $fail failed"
if [[ "$fail" -gt 0 ]]; then
    echo "Failures:"
    for f in "${failures[@]}"; do echo "  - $f"; done
    exit 1
fi
echo "ALL FILTER-SUMMARY TESTS PASSED"
