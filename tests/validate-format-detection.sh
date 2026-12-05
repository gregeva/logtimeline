#!/usr/bin/env bash
# validate-format-detection.sh — Validate the `format-detection` `-V`
# section emits the locked slug + match_type per fixture log.
# Usage: ./tests/validate-format-detection.sh
#
# Asserts ltl's log-format auto-detection cascade against representative
# fixtures already committed under logs/. Each scenario invokes ltl with
# -V format-detection on a specific log, parses the resulting section,
# and asserts the expected slug, match_type, and matched_lines.
#
# Scope: slugs with fixtures under logs/ are asserted directly;
# access_common is asserted against a fixture derived on the fly
# from the Tomcat 9 log (duration field stripped, issue #345), and
# jboss_access against a fixture derived from the same log (quoted
# referrer/user-agent + trailing duration appended, issue #365). The
# remaining slugs (thingworx_rac_client, connection_server_json,
# java_gc_g1, tw_analytics_v2, tw_analytics_worker,
# connection_server_standard, windchill_method_server) are asserted against fixtures derived from
# the format registry's own sample lines (issue #58) — the same lines the
# D24 load-time gates validate, so fixture and registry cannot drift.
# windchill_workgroup_manager is asserted against the committed wgm-client.txt fixture
# staged under each of its three producer-true names (issue #395).
# The six Apache mod_jk connector shapes are asserted against committed
# fixtures staged as mod_jk.log: one scrubbed slice of the held shape and five
# synthetic rewrites of it, plus a composed access log for the shared-timeline
# windows (issue #655).
# The `format-detection / scan` sub-section (registry scan telemetry,
# issue #58) is asserted by the scan-telemetry scenarios, and the
# `format-detection / classification` sub-section (per-line success/failure
# classification, issue #453) by the classification scenarios, which also
# reconcile the per-message success/failure CSV columns across a
# consolidated run.
#
# Implements the self-documenting-assertion design from
# tests/HARNESS-DESIGN.md. Reference: tests/validate-histogram-bin-counters.sh.
#
# Sub-task of issue #225. Issue #228.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=lib/logs-dir.sh
source "$SCRIPT_DIR/lib/logs-dir.sh"
LTL="${LTL:-$REPO_DIR/ltl}"

# shellcheck source=lib/runtime-warnings.sh
source "$SCRIPT_DIR/lib/runtime-warnings.sh"
# shellcheck source=lib/colour-env.sh
source "$SCRIPT_DIR/lib/colour-env.sh"
# shellcheck source=lib/scenario-select.sh
source "$SCRIPT_DIR/lib/scenario-select.sh"
# shellcheck source=lib/notices.sh
source "$SCRIPT_DIR/lib/notices.sh"

# Ambient FORCE_COLOR/NO_COLOR must not decide what this harness asserts
# against (tests/HARNESS-DESIGN.md section Colour rendering is controlled,
# never inherited; issue #438).
neutralize_colour_env


# Temp dir for captured outputs; cleaned up on EXIT per HARNESS-DESIGN.md Trap 10.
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

# Self-documenting assertion: a line matching `pattern` must be present.
# Required fields: pattern, asserts, produced_by, contract.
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

    if failed_run "$outfile"; then
        echo "  SKIP  $current_scenario :: $pattern (its run failed)"
        return
    fi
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

# Contracted-absence assertion: a line matching `pattern` must NOT be
# present (HARNESS-DESIGN.md: absence asserted only when it is itself a
# contracted invariant, stated explicitly in `asserts`). A missing capture
# file is a hard failure, never a pass.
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
    if failed_run "$outfile"; then
        echo "  SKIP  $current_scenario :: absent: $pattern (its run failed)"
        return
    fi
    # A notices file holding MISSING-SECTION (notice_lines found no notices
    # section) gives the absence nothing to be read against (Trap 13).
    if grep -qx 'MISSING-SECTION' "$outfile"; then
        echo "  FAIL  $current_scenario"
        echo "        pattern:     $pattern (contracted ABSENT; nothing to read it against: the run printed no notices section)"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        echo "        (read in $outfile)"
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
        echo "        (found in $outfile)"
        fail=$((fail + 1))
        failures+=("$current_scenario :: absent-pattern found: $pattern")
    else
        echo "  PASS  $current_scenario :: absent: $pattern"
        pass=$((pass + 1))
    fi
}

# The run helpers execute inside $( ), where a failure they counted would be
# lost (HARNESS-DESIGN.md Trap 12), so each records its run's outcome beside
# the capture as <capture>.rc: the exit code, "empty" when it exited 0 having
# printed nothing, or "no-section" when the section its checks read is
# missing. record_run CAPTURE RC [ANCHOR] writes it; ANCHOR is a pattern for
# a line its checks read, missing from a capture that printed something else.
record_run() {
    local capture="$1" rc="$2" anchor="${3:-}"
    if [[ "$rc" == 0 && ! -s "$capture" ]]; then
        rc=empty
    elif [[ "$rc" == 0 && -n "$anchor" ]] && ! grep -qE -- "$anchor" "$capture"; then
        rc=no-section
    fi
    echo "$rc" > "$capture.rc"
}

# failed_run FILE: the run that wrote FILE (or FILE minus .notices) recorded
# an outcome other than 0. The checks that read it are skipped and count
# nothing; check_run counted the failure once (HARNESS-DESIGN.md Trap 13).
failed_run() {
    local capture="${1%.notices}"
    [[ -f "$capture.rc" && "$(cat "$capture.rc")" != 0 ]]
}

# Called in the main shell after each run, so the counters persist: a failed
# run is one FAIL; a run that completed has its stderr checked for runtime
# warnings (HARNESS-DESIGN.md section Runtime-warning cleanliness).
check_run() {
    local capture="$1"
    if failed_run "$capture"; then
        echo "  FAIL  $current_scenario :: ltl run failed ($(cat "$capture.rc")): $(basename "$capture")"
        echo "        asserts:     the scenario's ltl run exits 0 and writes what its checks read"
        echo "        produced_by: the run as a whole in ltl (stderr names where it stopped)"
        echo "        contract:    tests/HARNESS-DESIGN.md Trap 13 - a check made against a run that did not happen is skipped, its cause counted once"
        sed 's/^/        | /' "$capture.stderr" | head -5
        fail=$((fail + 1))
        failures+=("$current_scenario :: ltl run failed: $(basename "$capture")")
        return
    fi
    if ! assert_no_runtime_warnings "$capture.stderr" "$current_scenario"; then
        fail=$((fail + 1))
        failures+=("$current_scenario :: perl-runtime-warnings-on-stderr")
    fi
}

# Helper: run ltl -V format-detection against $1 (log path), forward
# any extra args ($2..) before the log. Output captured to a temp file
# whose path is echoed for the caller; the outcome is in <capture>.rc.
#
# Invocation shape (HARNESS-DESIGN.md section Invocation coherence): every
# scenario reads the -V format-detection section or a stderr note - which
# entry bound, on what evidence, with what scan telemetry - so the run
# takes the coarsest bucket with no empty buckets and the smallest table
# (`-bs 1440 -oe -n 1 -osum`); the section is identical at any shape.
#
# HARNESS-DESIGN.md Trap 1: preserve stderr, check exit code.
run_format_detection() {
    local log="$1"
    shift
    local outfile
    outfile="$TMP_DIR/$(basename "$log" | tr -c 'A-Za-z0-9._-' '_').out"
    set +e
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 -osum -V format-detection,notices "$@" "$log" > "$outfile" 2>"$outfile.stderr"
    local ec=$?
    set -e
    record_run "$outfile" "$ec"
    # The notices the run raised, one line each, for the assertions on a notice.
    notice_lines "$outfile" > "$outfile.notices"
    # HARNESS-DESIGN.md Trap 3: a capture without the section header is a
    # failed run, never one the checks read.
    if [[ "$(cat "$outfile.rc")" == 0 ]] && ! grep -qE '^=== format-detection ===$' "$outfile"; then
        echo no-section > "$outfile.rc"
    fi
    echo "$outfile"
}


# assert_command: eval a command; PASS on exit 0. Same self-documenting
# triple as assert_line (reference: tests/validate-csv-input.sh). A command
# that reads run captures names them in `reads "CAPTURE ..."`, and is skipped
# when one of those runs failed (failed_run).
# A check whose input does not depend on $LTL names it in `run_free`, and its
# PASS line ends [run-free: <it>] (tests/HARNESS-DESIGN.md section The
# failed-run checker).
assert_command() {
    local command="" label="" asserts="" produced_by="" contract="" reads="" run_free=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            command)     command="$2"; shift 2 ;;
            label)       label="$2"; shift 2 ;;
            asserts)     asserts="$2"; shift 2 ;;
            produced_by) produced_by="$2"; shift 2 ;;
            contract)    contract="$2"; shift 2 ;;
            reads)       reads="$2"; shift 2 ;;
            run_free)    run_free="$2";    shift 2 ;;
            *) echo "assert_command: unknown field '$1'" >&2; exit 2 ;;
        esac
    done
    : "${command:?assert_command requires command}"
    : "${asserts:?assert_command requires asserts}"
    : "${produced_by:?assert_command requires produced_by}"
    : "${contract:?assert_command requires contract}"
    local capture
    for capture in $reads; do
        if failed_run "$capture"; then
            echo "  SKIP  $current_scenario :: $label (its run failed)"
            return
        fi
    done
    # In a subshell: an unbound name or an exit in the command ends that, not
    # the harness (HARNESS-DESIGN.md shape 15).
    if ( eval "$command" ) >/dev/null 2>&1; then
        echo "  PASS  $current_scenario :: $label${run_free:+ [run-free: $run_free]}"
        pass=$((pass + 1))
    else
        echo "  FAIL  $current_scenario :: $label"
        echo "        command:     $command"
        echo "        asserts:     $asserts"
        echo "        produced_by: $produced_by"
        echo "        contract:    $contract"
        fail=$((fail + 1))
        failures+=("$current_scenario :: $label")
    fi
}

# Stage a committed fixture (tests/fixtures/format-detection/<fixture>)
# under a producer-true name in a per-scenario directory (D51): the
# committed name is never fed to ltl, and two scenarios may stage the same
# staged name without colliding. Names the staged path in $staged_path.
# Called directly, never inside $( ), so a missing fixture is counted
# (HARNESS-DESIGN.md Trap 12).
FIXTURE_DIR="$REPO_DIR/tests/fixtures/format-detection"
staged_path=""
stage_fixture() {
    local fixture="$1" staged_as="$2"
    staged_path=""
    local dir="$TMP_DIR/$current_scenario"
    mkdir -p "$dir"
    if [[ ! -f "$FIXTURE_DIR/$fixture" ]]; then
        echo "  FAIL  $current_scenario :: fixture $FIXTURE_DIR/$fixture is missing" >&2
        fail=$((fail + 1)); failures+=("$current_scenario :: fixture missing"); return 1
    fi
    cp "$FIXTURE_DIR/$fixture" "$dir/$staged_as"
    staged_path="$dir/$staged_as"
}

# One variant-selection assertion block: format, selected member, basis.
assert_variant_selection() {
    local out="$1" format="$2" selected="$3" basis="$4" confidence="$5"
    assert_line "$out" pattern "^  format: $format\$" \
        asserts "The file binds the $format format" \
        produced_by 'read_and_process_logs() in ltl (first-match block)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract'
    assert_line "$out" pattern "^  selected: $selected\$" \
        asserts "Variant selection put $selected in its group slot for this file (D47)" \
        produced_by 'select_format_variants() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern "^  selection_basis: $basis\$" \
        asserts "The selection basis is $basis" \
        produced_by 'select_format_variants() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern "^  confidence: $confidence\$" \
        asserts "Confidence = selected score / sum of live members (I1 weights)" \
        produced_by 'select_format_variants() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 I1 (evidence weights)'
}

# The selected member outscores its sibling on the candidates line, and the
# sibling scores above zero: a date valid in one day/month order only is
# weighed, never eliminating (I1 as amended 2026-10-10).
assert_member_outscores() {
    local out="$1" selected="$2" other="$3"
    assert_command \
        reads       "$out" \
        command     "perl -ne 'if (/^  candidates: (.*)/) { %s = map { split /=/ } split /,/, \$1; \$f = 1 } END { exit !(\$f && \$s{$selected} > \$s{$other} && \$s{$other} > 0) }' '$out'" \
        label       "candidates: $selected outscores $other, which scores above zero" \
        asserts     "The sample weighs dates valid in one day/month order only: $selected scores higher and $other stays live with a score above zero" \
        produced_by 'select_format_variants() in ltl (order_line weight per sampled line)' \
        contract    'features/log-format-registry.md section "#704: the day/month order accumulates evidence", acceptance criterion 5'
}

# Write a Connection Server log from runs of lines: <date>@<hour>x<count>,
# one line per second from the hour, so every line carries a new timestamp
# string and reaches the timestamp memo-miss branch once. Staged as app.log:
# no name evidence, content alone decides.
generate_connection_server_runs() {
    local dir="$TMP_DIR/$current_scenario"
    mkdir -p "$dir"
    perl -e 'for (@ARGV) { my ($d, $h, $n) = /^(\S+)\@(\d+)x(\d+)$/ or die "bad run $_\n"; printf "%s %02d:%02d:%02d.000 [main] INFO  c.e.Foo - message\n", $d, $h + int($_ / 3600), int($_ / 60) % 60, $_ % 60 for 0 .. $n - 1 }' "$@" > "$dir/app.log"
    echo "$dir/app.log"
}

# Helper: stage the first 300 lines of a corpus file under $TMP_DIR. The
# corpus scenarios assert only which entry bound (slug + match_type), and
# detection samples the file rather than scanning it, so a 300-line head
# carries the whole signal (HARNESS-DESIGN.md section Invocation coherence).
# Usage: slice=$(head_slice <source> <staged-name>)
head_slice() {
    local src="$1" name="$2" dest="$TMP_DIR/$2"
    head -300 "$src" > "$dest"
    if [[ ! -s "$dest" ]]; then
        echo "FAIL: could not derive 300-line slice from $src" >&2
        exit 1
    fi
    echo "$dest"
}

# ---------- Scenarios -----------------------------------------------------

scenario_tomcat9_ms() {
    current_scenario="tomcat9-ms"
    echo "[$current_scenario]"

    local log="$LOGS_DIR/AccessLogs/localhost_access_log-twx01-twx-thingworx-0.2025-05-05-5k.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: access_common_duration$' \
        asserts     'Tomcat 9 access log with %D millisecond duration binds to slug `access_common_duration`. The Tomcat name selects the millisecond member of the access_common_duration unit group (#444 D3).' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'

    assert_line "$out" \
        pattern     '^  match_type: 3$' \
        asserts     'Tomcat 9 access log binds to internal match_type 3' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type integers are an implementation detail surfaced for diagnostic value; the slug is the user-facing contract'

    assert_line "$out" \
        pattern     '^  matched_lines: 5000$' \
        asserts     '5k-line Tomcat 9 fixture parses every line as match_type 3 (no fallthroughs)' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract    'Fixture is hand-truncated to exactly 5000 lines; if the fixture changes, the expected count must change in the same commit'
}

scenario_tomcat_common() {
    current_scenario="tomcat-common"
    echo "[$current_scenario]"

    # Standard/common access log format (%h %l %u %t "%r" %s %b — no duration
    # field). Derived on the fly from the canonical Tomcat 9 fixture by
    # stripping the trailing %D field, so the two scenarios cannot drift
    # apart and no near-duplicate corpus file is needed. Issue #345.
    local src="$LOGS_DIR/AccessLogs/localhost_access_log-twx01-twx-thingworx-0.2025-05-05-5k.txt"
    local log="$TMP_DIR/tomcat-access-common-5k.txt"
    awk '{NF=NF-1; print}' "$src" > "$log"
    if [[ ! -s "$log" ]]; then
        echo "FAIL: could not derive common-format fixture from $src" >&2
        exit 1
    fi

    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: access_common$' \
        asserts     'A standard/common access log (no duration field) binds to slug `access_common`, not to `access_common_duration`. The end-anchored match_type 4 regex is ordered before the broader match_type 3 regex so duration-less lines cannot be claimed by the with-duration branch.' \
        produced_by 'emit_format_detection_verbose() in ltl; detection cascade in read_and_process_logs() (match_type 4 branch, `$`-anchored after the bytes field)' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'

    assert_line "$out" \
        pattern     '^  match_type: 4$' \
        asserts     'Common access log binds to internal match_type 4' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type integers are an implementation detail surfaced for diagnostic value; the slug is the user-facing contract'

    assert_line "$out" \
        pattern     '^  matched_lines: 5000$' \
        asserts     'Every line of the derived common-format fixture parses as match_type 4 (no fallthroughs to other branches)' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract    'Derived 1:1 from the hand-truncated 5000-line Tomcat 9 fixture; if that fixture changes, the expected count changes in the same commit'

    assert_line "$out" \
        pattern     '^  event_ledger: yes$' \
        asserts     'An access log is an event ledger: the server writes one line per request it handled, so the file reports event_ledger: yes and its lines can be read as attempted events. A common-format access log has no duration field, which does not change that - the ledger property is a property of the producer, not of the fields present.' \
        produced_by "emit_format_detection_verbose() in ltl (per-file event_ledger field, bound in read_and_process_logs() from the first matching entry's FR_EVENT_LEDGER slot)" \
        contract    'features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (R8, D19) - event_ledger: yes|no follows metrics_observed: in every file block'
}

scenario_jboss_enhanced() {
    current_scenario="jboss-enhanced"
    echo "[$current_scenario]"

    # JBoss/Jersey enhanced access log format (%h %l %u %t "%r" %s %b
    # "%{Referer}i" "%{User-Agent}i" %D). Derived on the fly from the canonical
    # Tomcat 9 fixture by rewriting the trailing %D field into quoted referrer +
    # quoted user-agent + duration, so the scenarios cannot drift apart and no
    # near-duplicate corpus file is needed. Lines with "-" bytes are excluded:
    # the match_type 9 regex requires numeric bytes, and such lines fall through
    # to match_type 3 by design. Issue #365.
    local src="$LOGS_DIR/AccessLogs/localhost_access_log-twx01-twx-thingworx-0.2025-05-05-5k.txt"
    local log="$TMP_DIR/jboss-enhanced-access.txt"
    awk '$(NF-1) ~ /^[0-9]+$/ {dur=$NF; $NF="\"-\" \"Jersey/2.37 (HttpUrlConnection 11.0.22)\" " dur; print}' "$src" > "$log"
    if [[ ! -s "$log" ]]; then
        echo "FAIL: could not derive enhanced-format fixture from $src" >&2
        exit 1
    fi
    local expected_lines
    expected_lines=$(wc -l < "$log" | tr -d ' ')
    if [[ -z "$expected_lines" || "$expected_lines" -eq 0 ]]; then
        echo "FAIL: derived enhanced-format fixture is empty" >&2
        exit 1
    fi

    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: jboss_access$' \
        asserts     'An enhanced/JBoss access log (quoted referrer, quoted user-agent, trailing duration) binds to slug `jboss_access`, not to `access_common_duration`. The end-anchored match_type 9 regex is ordered before the broader match_type 3 regex, whose all-optional tail would otherwise claim these lines with duration=undef and junk thread/session captures (issue #365).' \
        produced_by 'emit_format_detection_verbose() in ltl; detection cascade in read_and_process_logs() (match_type 9 branch, `$`-anchored after the trailing duration field)' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'

    assert_line "$out" \
        pattern     '^  match_type: 9$' \
        asserts     'Enhanced/JBoss access log binds to internal match_type 9' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type integers are an implementation detail surfaced for diagnostic value; the slug is the user-facing contract'

    assert_line "$out" \
        pattern     "^  matched_lines: $expected_lines\$" \
        asserts     'Every line of the derived enhanced-format fixture parses as match_type 9 (no fallthroughs to match_type 3 or other branches)' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract    'Derived from the hand-truncated Tomcat 9 fixture (numeric-bytes lines only); the expected count is computed from the derived file so the assertion tracks the fixture'
}

scenario_apache_httpd_us() {
    current_scenario="apache-httpd-us"
    echo "[$current_scenario]"

    local log="$LOGS_DIR/AccessLogs/ApacheHTTP2Server-access_log-Windchill_Navigate.2026-01-25.log"
    local out
    # Detection is the subject: the specimen binds the one
    # common-plus-duration format; the unit is -du's business.
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: access_common_duration$' \
        asserts     'A common-plus-duration line binds the access_common_duration unit group; with no name evidence the millisecond default is selected and the note names the microsecond alternative (#444 D3/D15)' \
        produced_by 'select_format_variants() and format_variant_ambiguity_note() in ltl' \
        contract    'features/444-access-log-format-family-and-user-surface.md D3 (unit is the variant-group axis), D15 (the note per file names every alternative)'

}


# ---------------------------------------------------------------------------
# #444: the access-log family. Each shape is its own strictly anchored slot,
# named by root plus the fields it adds; populated identity fields are
# detection evidence; the per-file
# ambiguity note names every alternative. Contract:
# features/444-access-log-format-family-and-user-surface.md D1-D8, D14, D15.
# ---------------------------------------------------------------------------
FAMILY_CONTRACT='features/444-access-log-format-family-and-user-surface.md'

scenario_family_shapes() {
    current_scenario="family-shapes"
    echo "[$current_scenario]"
    local log out
    # Each staged fixture carries one shape; -bs 1440 -oe: detection only.
    for row in "access-combined.txt|access.log|access_combined|D1/D4: a combined line (Apache or nginx) binds access_combined; no duration, no session" \
               "access-combined-duration.txt|localhost_access_log.2025-05-05.txt|access_combined_duration|D2/D4: combined plus a trailing duration binds access_combined_duration, behind the stricter jboss_access" \
               "access-thread-session.txt|localhost_access_log.2025-05-05.txt|access_common_duration_thread_session|D2: common plus duration, thread and session binds the thread-session shape" \
               "access-users-only.txt|access.log|access_common_duration|D3 as revised: an httpd-named common-plus-duration file binds the one common-plus-duration format" \
               "access-bracketed-us.txt|codebeamer_access_log.2025-10-29.txt|access_common_duration_bracketed|D7: the bracketed shape binds whatever unit the line writes"; do
        IFS='|' read -r fixture staged format why <<< "$row"
        stage_fixture "$fixture" "$staged" || continue; log="$staged_path"
        out=$(run_format_detection "$log"); check_run "$out"
        assert_line "$out" pattern "^  format: $format\$" \
            asserts "$why" \
            produced_by 'build_format_registry() static order and the generated scan sub in ltl' \
            contract "$FAMILY_CONTRACT D1-D4, D7"
        assert_line "$out" pattern '^  matched_lines: 12$' \
            asserts 'every line of the fixture binds the shape (strict anchoring leaves no line to a looser pattern)' \
            produced_by 'read_and_process_logs() in ltl' contract "$FAMILY_CONTRACT D4"
    done
    # The combined line carries no session: the thread-session shape's
    # all-optional tail no longer exists to swallow a quoted "-" (R13).
    stage_fixture access-combined.txt access.log || return 0; log="$staged_path"
    out=$(run_format_detection "$log" -V udm-counting); check_run "$out"
    assert_absent "$out" pattern '^bucket: [0-9]+ sessions=' \
        asserts 'a combined line yields no session: the quoted "-" of the user-agent position is never captured as one (R13)' \
        produced_by 'the access_combined entry in format_registry_specs() (no session field) in ltl' contract "$FAMILY_CONTRACT D4/D14"
    # A bare - session is absent, not a session, on the thread-session shape (R14).
    stage_fixture access-thread-session.txt localhost_access_log.2025-05-05.txt || return 0; log="$staged_path"
    # A counting metric makes the section walk the buckets, where the sessions
    # oracle line is printed.
    out=$(run_format_detection "$log" -V udm-counting -udm 'st::count:/" ([0-9]{3}) /'); check_run "$out"
    assert_line "$out" pattern '^bucket: [0-9]+ sessions=2 sessions_hl=0$' \
        asserts 'six lines carry a session id over two distinct values and six carry a bare -, which is absent: the sessions count is 2 (R14)' \
        produced_by 'read_and_process_logs() session accumulation in ltl (skips empty and -)' contract "$FAMILY_CONTRACT D14"
    # A bare - thread is absent from the message (R14); a literal null is the
    # thread's text and stays (D18). The derived copy rewrites the thread to -
    # on the first three lines, as family-fields-evidence rewrites the user.
    # -bs 1440 -oe -n 20 -o: the twelve messages are read from the MESSAGES CSV.
    local tdir="$TMP_DIR/$current_scenario/thread-dash"; mkdir -p "$tdir"
    perl -pe 's/ \S+ (\S+)$/ - $1/ if $. <= 3' "$log" > "$tdir/localhost_access_log.2025-05-05.txt"
    ( cd "$tdir" && "$LTL" --disable-progress -ni -bs 1440 -oe -n 20 -o localhost_access_log.2025-05-05.txt > run.out 2> run.out.stderr ) || true
    check_run "$tdir/run.out"
    assert_command \
        command "m=\$(ls '$tdir'/*-LTL-MESSAGES-*.csv) && grep -qF '\"[503] POST /store/catalog\"' \"\$m\" && ! grep -qF '[-]' \"\$m\"" \
        label 'a - thread writes no thread segment: [503] POST /store/catalog, and no message carries [-]' \
        asserts 'a bare - in the thread position is an absent thread, so the message carries no [-] segment (R14)' \
        produced_by 'the thread-pool block in read_and_process_logs() (a bare - sets no thread name) feeding message-key construction in ltl' contract "$FAMILY_CONTRACT R14, D18"
    assert_command \
        command "m=\$(ls '$tdir'/*-LTL-MESSAGES-*.csv) && grep -qF '\"[200] [null] POST /store/account\"' \"\$m\" && grep -qF '\"[200] [https-jsse-nio-8443-] POST /store/checkout\"' \"\$m\"" \
        label 'a null thread keeps [null] and a worker keeps its pool segment in the same run' \
        asserts 'only a bare - is absent: the literal null is the thread text and stays in the message, and a worker name still contributes its pool segment (D18)' \
        produced_by 'the thread-pool block in read_and_process_logs() feeding message-key construction in ltl' contract "$FAMILY_CONTRACT D18"
}

scenario_family_fields_evidence() {
    current_scenario="family-fields-evidence"
    echo "[$current_scenario]"
    local log out log_dash out_dash
    stage_fixture access-users-only.txt access.log || return 0; log="$staged_path"
    out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  fields: user=9/12 session=- thread=-$' \
        asserts 'the evidence block reports the populated identity fields of the selected member over the sampled lines it matched: 9 of 12 users populated; session and thread are not fields of this shape' \
        produced_by 'select_format_variants() (captures kept) and emit_format_detection_evidence_verbose() in ltl' contract "$FAMILY_CONTRACT D8"
    # The same content with - in every user column: no population, no credit.
    log_dash="$TMP_DIR/$current_scenario/dash/access.log"; mkdir -p "$(dirname "$log_dash")"
    perl -pe 's/^(\S+ \S+) \S+ /$1 - /' "$log" > "$log_dash"
    out_dash=$(run_format_detection "$log_dash"); check_run "$out_dash"
    assert_line "$out_dash" pattern '^  fields: user=0/12 session=- thread=-$' \
        asserts 'with a bare - in every user column no line populates the field' \
        produced_by 'select_format_variants() in ltl' contract "$FAMILY_CONTRACT D8"
    stage_fixture access-users-sessions.txt localhost_access_log.2025-05-05.txt || return 0; log="$staged_path"
    out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  fields: user=9/12 session=12/12 thread=12/12$' \
        asserts 'all three identity fields are reported for the thread-session shape' \
        produced_by 'select_format_variants() in ltl' contract "$FAMILY_CONTRACT D8"
}

scenario_family_pin_names() {
    current_scenario="family-pin-names"
    echo "[$current_scenario]"
    local log out err name
    stage_fixture access-combined.txt access.log || return 0; log="$staged_path"
    for name in access_common access_combined access_combined_duration access_common_duration \
                access_common_duration_thread_session access_common_duration_bracketed; do
        out=$(run_format_detection "$log" -lf "$name"); check_run "$out"
        assert_line "$out" pattern "^format_pin: $name\$" \
            asserts "-lf accepts the family name $name" produced_by 'apply_format_pin() in ltl' contract "$FAMILY_CONTRACT D2 (names are the user-facing vocabulary)"
    done
    err="$TMP_DIR/$current_scenario/old-name.err"
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 0 -lf tomcat_access_with_duration "$log" > /dev/null 2> "$err" || true
    assert_line "$err" pattern '^Error: Unknown log format .tomcat_access_with_duration. for -lf\. Known formats: .*access_combined.*access_common_duration' \
        asserts 'the retired product-named format is unknown, and the rejection lists the family names' \
        produced_by 'apply_format_pin() in ltl' contract "$FAMILY_CONTRACT D1/D2"
}

scenario_family_bracketed_unit() {
    current_scenario="family-bracketed-unit"
    echo "[$current_scenario]"
    # The microsecond fixture's twelve durations are 5, 8, ... 38 ms written
    # as [5000us] ... [38000us]: read in the unit on the line, the STATS CSV
    # duration sum over the one bucket is 258 ms.
    local dir="$TMP_DIR/$current_scenario"; mkdir -p "$dir"
    cp "$FIXTURE_DIR/access-bracketed-us.txt" "$dir/codebeamer_access_log.2025-10-29.txt"
    ( cd "$dir" && "$LTL" --disable-progress -ni -bs 1440 -oe -n 0 -o codebeamer_access_log.2025-10-29.txt > out 2> out.stderr ) || true
    check_run "$dir/out"
    local csv; csv=$(ls "$dir"/*-LTL-STATS-*.csv 2>/dev/null | head -1 || true)
    assert_command \
        command "col=\$(head -1 '$csv' | tr ',' '\n' | grep -nx duration | cut -d: -f1) && [ \"\$(awk -F, -v c=\"\$col\" 'NR==2{print \$c}' '$csv')\" = 258 ]" \
        label 'bracketed [Nus] durations read as microseconds: bucket duration sum 258 ms' \
        asserts 'the first bracketed token is the duration and its unit is the one written on the line (us here), converted to milliseconds before any statistic' \
        produced_by 'the duration_from_unit_token transform in the access_common_duration_bracketed entry in ltl' contract "$FAMILY_CONTRACT D7"

    # The format names the unit on each line (duration_unit 'line'), so -du is
    # not applied to it: the sum stays 258 ms, not 0.258, and one notice says
    # so for the two files read.
    local dir2="$TMP_DIR/$current_scenario-du"; mkdir -p "$dir2"
    cp "$FIXTURE_DIR/access-bracketed-us.txt" "$dir2/one.txt"; cp "$FIXTURE_DIR/access-bracketed-us.txt" "$dir2/two.txt"
    ( cd "$dir2" && "$LTL" --disable-progress -ni -bs 1440 -oe -n 0 -o -du us -V notices one.txt two.txt > out 2> out.stderr ) || true
    notice_lines "$dir2/out" > "$dir2/out.notices"
    check_run "$dir2/out"
    local csv2; csv2=$(ls "$dir2"/*-LTL-STATS-*.csv 2>/dev/null | head -1 || true)
    assert_command \
        command "[ -n '$csv2' ] && col=\$(head -1 '$csv2' | tr ',' '\n' | grep -nx duration | cut -d: -f1) && [ \"\$(awk -F, -v c=\"\$col\" 'NR==2{print \$c}' '$csv2')\" = 516 ]" \
        label '-du us leaves [Nus] durations as the line wrote them: duration sum 516 ms over two copies' \
        asserts 'a format whose lines name their own duration unit declares line, and -du is not applied on top of the unit each line names' \
        produced_by 'read_and_process_logs() in ltl (the -du branch skips an entry declaring line)' contract 'features/605-input-units.md D30'
    assert_command \
        command "[ \"\$(grep -cxF -- 'du-not-applied | -du us | is not applied to these files: their format names the duration unit on each line (access_common_duration_bracketed) | one.txt; two.txt | -' '$dir2/out.notices')\" = 1 ] && [ \"\$(grep -c -- '^du-not-applied ' '$dir2/out.notices')\" = 1 ]" \
        label 'one notice names every file -du is not applied to' \
        asserts 'the notice that -du is not applied to a format naming its unit per line is printed once per run, naming each file, never per line or per file' \
        produced_by 'defer_format_unit_notes() in ltl' contract 'features/605-input-units.md D30 and D31'
}

scenario_family_ambiguity_note_once() {
    current_scenario="ambiguity-note-once"
    echo "[$current_scenario]"
    # Two files of the connection-server group with no name evidence and no
    # deciding content (a day-3 date eliminates neither member) both fall to
    # the group default: one note for the run names both files and the
    # alternative member (#605 D31, superseding the once-per-file rule of D15).
    local a b out
    local dir="$TMP_DIR/$current_scenario"; mkdir -p "$dir"
    a="$dir/one.txt"; b="$dir/two.txt"
    sed 's/^2026-05-30/2026-05-03/' "$FIXTURE_DIR/connection-server.txt" > "$a"; cp "$a" "$b"
    out=$(run_format_detection "$a" "$b"); check_run "$out"
    assert_command \
        reads "$out" \
        command "[ \"\$(grep -c '^format-producer-undecided | connection_server_standard | ' '$out.notices')\" = 1 ] && grep -qE '^format-producer-undecided \\| [^|]+ \\| [^|]+ \\| ([^|]*one\\.txt; [^|]*two\\.txt|[^|]*two\\.txt; [^|]*one\\.txt) \\| ' '$out.notices' && grep -q -- '-lf integration_runtime_standard' '$out.notices'" \
        label 'the ambiguity note prints once per run, naming every file that fell to a default and the alternative' \
        asserts 'a two-file run where both files fall to the group default prints the note once, naming both files and every other member' \
        produced_by 'format_variant_ambiguity_note() and defer_format_unit_notes() in ltl' contract 'features/605-input-units.md D31 (superseding the once-per-file rule of features/444-access-log-format-family-and-user-surface.md D15)'
}

scenario_codebeamer() {
    current_scenario="codebeamer"
    echo "[$current_scenario]"

    local log="$LOGS_DIR/Codebeamber/codebeamer_access_log.2025-10-29.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: access_common_duration_bracketed$' \
        asserts     'Codebeamer access log with `[Nms] [Ns]` duration fields binds to slug `access_common_duration_bracketed`. Detection regex: ltl:4892 (match_type 12).' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'

    assert_line "$out" \
        pattern     '^  match_type: 12$' \
        asserts     'Codebeamer log binds to internal match_type 12, must precede match_type 3 in cascade order' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - codebeamer regex must remain before tomcat 9 regex in the cascade so it wins for codebeamer-formatted lines'

    assert_line "$out" \
        pattern     '^  matched_lines: 741$' \
        asserts     'Codebeamer fixture (741 lines) parses every line via match_type 12 - no fallthrough to match_type 3' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract    'A regression in the codebeamer regex would silently fall back to match_type 3; this exact count guards against that'
}

scenario_thingworx_standard() {
    current_scenario="thingworx-standard"
    echo "[$current_scenario]"

    local log; log=$(head_slice "$LOGS_DIR/ThingworxLogs/ApplicationLog.2025-05-05.0.log" ApplicationLog.2025-05-05.0.log)
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: thingworx_standard$' \
        asserts     'ThingWorx ApplicationLog binds to slug `thingworx_standard`. Detection regex: ltl:4792 (match_type 1).' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked'

    assert_line "$out" \
        pattern     '^  match_type: 1$' \
        asserts     'ThingWorx standard log binds to internal match_type 1' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type 1 covers both full ThingWorx and the Logback-style fallback at ltl:4655'

    assert_line "$out" \
        pattern     '^  event_ledger: no$' \
        asserts     'An application log is not an event ledger: it records what the code chose to log, so there is no one-line-per-request relationship and the file reports event_ledger: no - its line counts must not be read as attempted events' \
        produced_by "emit_format_detection_verbose() in ltl (per-file event_ledger field, bound in read_and_process_logs() from the first matching entry's FR_EVENT_LEDGER slot)" \
        contract    'features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (R8, D19) - event_ledger: yes|no follows metrics_observed: in every file block'
}

scenario_thingworx_with_metrics() {
    current_scenario="thingworx-with-metrics"
    echo "[$current_scenario]"

    local log; log=$(head_slice "$LOGS_DIR/ThingworxLogs/CustomThingworxLogs/ScriptLog-DPMExtended-clean.log" ScriptLog-DPMExtended-clean.log)
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: thingworx_standard$' \
        asserts     'ThingWorx ScriptLog with durationMS=/bytes= fields also binds to `thingworx_standard` - the duration/bytes capture happens within match_type 1, not as a separate slug' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - ThingWorx logs with or without metrics share the same slug; metric presence is signaled via metrics_observed=yes'

    assert_line "$out" \
        pattern     '^  metrics_observed: yes$' \
        asserts     'A ThingWorx log carrying durationMS= or bytes= fields reports metrics_observed: yes for the file - at least one of its lines observed a metric' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file metrics_observed field), fed by read_and_process_logs() folding the per-line $metrics_observed set by the format spec probe declaring marks_metrics_observed' \
        contract    'features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (D18) and features/log-format-registry.md section `-V format-detection` section-contract - metrics_observed distinguishes ThingWorx logs that have parseable latency/bytes from ones that do not'
}

scenario_tw_edge_c_sdk() {
    current_scenario="tw-edge-c-sdk"
    echo "[$current_scenario]"

    local log; log=$(head_slice "$LOGS_DIR/UDM/rea-assets-5402_-TW_SSL_READ-Read_0_bytes-trace_logs.log" tw-edge-c-sdk-trace.log)
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: tw_edge_c_sdk$' \
        asserts     'ThingWorx Edge C SDK log binds to slug `tw_edge_c_sdk`. Detection regex: ltl:4884 (match_type 11). Format: `LEVEL ts file.cpp:NN message`.' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked'

    assert_line "$out" \
        pattern     '^  match_type: 11$' \
        asserts     'Edge C SDK log binds to internal match_type 11' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type 11'
}

scenario_csv_with_udm() {
    current_scenario="csv-with-udm"
    echo "[$current_scenario]"

    local log; log=$(head_slice "$LOGS_DIR/UDM/results_data_idonly-timestampMs.csv" results_data_idonly-timestampMs.csv)
    local out
    # CSV detection requires at least one -udm flag for the CSV path to
    # be reached; otherwise ltl treats every CSV line as unmatched log content.
    out=$(run_format_detection "$log" -udm latency_ms)
    check_run "$out"

    assert_line "$out" \
        pattern     '^  format: csv$' \
        asserts     'CSV file binds to slug `csv` when -udm is supplied. Detection: detect_and_parse_csv_header() invoked at ltl:4744+4935 (match_type 13).' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - CSV detection requires explicit -udm config; bare ltl on a CSV file gives no matches and is intentional'

    assert_line "$out" \
        pattern     '^  match_type: 13$' \
        asserts     'CSV path uses internal match_type 13' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/225-test-harness-coverage-gaps.md section #228 - match_type 13 is reserved for the CSV path'

    assert_line "$out" \
        pattern     '^  event_ledger: no$' \
        asserts     'A CSV file read through -udm is not an event ledger: its rows are measurements the user supplied, with no guarantee that one row is one handled request, so the file reports event_ledger: no' \
        produced_by "emit_format_detection_verbose() in ltl (per-file event_ledger field, bound in read_and_process_logs() from the first matching entry's FR_EVENT_LEDGER slot)" \
        contract    'features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (R8, D19) - event_ledger: yes|no follows metrics_observed: in every file block'
}

# Shared shape for the six registry-sample scenarios: write the fixture
# from a heredoc holding the registry entry's sample lines verbatim,
# run, and assert slug + match_type + matched_lines. The samples are the
# same lines build_format_registry() validates at every startup (D24), so
# a passing scenario proves the end-to-end path (file -> scan -> section)
# for a format the corpus has no committed fixture for.
# The fifth argument is optional: a scenario that names the expected
# event_ledger value gets that assertion too; one that omits it does not.
assert_registry_sample_scenario() {
    local fixture="$1" slug="$2" mt="$3" nlines="$4" event_ledger="${5:-}"
    local out
    out=$(run_format_detection "$fixture")
    check_run "$out"

    assert_line "$out" \
        pattern     "^  format: $slug\$" \
        asserts     "The registry sample fixture for slug \`$slug\` binds to that slug (registry entry for match_type $mt; samples are the entry's own D24-validated sample lines)" \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'

    assert_line "$out" \
        pattern     "^  match_type: $mt\$" \
        asserts     "Slug \`$slug\` binds to internal match_type $mt" \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract - match_type integers are diagnostic; the slug is the user-facing contract'

    assert_line "$out" \
        pattern     "^  matched_lines: $nlines\$" \
        asserts     "Every line of the registry-sample fixture parses via match_type $mt (no fallthroughs)" \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract    "Fixture is the registry entry's sample lines verbatim; if the samples change in format_registry_specs(), this fixture and count change in the same commit"

    # Evidence sample on a file smaller than the whole sample (D53): read
    # once, whole, as a single part; the fallback window stays disengaged.
    assert_line "$out" \
        pattern     '^  window: 0$' \
        asserts     'A sampled plain file engages no fallback window (window: 0) — the sample served it' \
        produced_by 'read_and_process_logs() in ltl (window engagement); emitted by emit_format_detection_sample_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_whole_file: yes$' \
        asserts     'A file no larger than sample_parts x sample_bytes_per_part is read once, whole, as a single part' \
        produced_by 'sample_file_for_detection() in ltl; emitted by emit_format_detection_sample_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     "^  sample_matched_lines: $nlines\$" \
        asserts     "Every line of the whole-file sample is recognised by the registry patterns directly ($nlines lines), without touching scan_attempts" \
        produced_by 'sample_file_for_detection() in ltl (direct pattern recognition, static cascade order)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    if [[ -n "$event_ledger" ]]; then
        assert_line "$out" \
            pattern     "^  event_ledger: $event_ledger\$" \
            asserts     "A file bound to slug \`$slug\` reports event_ledger: $event_ledger - whether the producer writes one line per event it handled, so that the file's lines may be read as attempted events" \
            produced_by "emit_format_detection_verbose() in ltl (per-file event_ledger field, bound in read_and_process_logs() from the first matching entry's FR_EVENT_LEDGER slot)" \
            contract    'features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (R8, D19) - event_ledger: yes|no follows metrics_observed: in every file block'
    fi
}

scenario_thingworx_rac_client() {
    current_scenario="thingworx-rac-client"
    echo "[$current_scenario]"
    local log="$TMP_DIR/rac-client.log"
    cat > "$log" <<'EOF'
[2025-02-04T12:06:22.784] [TRACE] tunnel keepalive sent
2025-03-01 08:00:00.123 tunnel worker [INFO] session established
EOF
    assert_registry_sample_scenario "$log" thingworx_rac_client 2 2
}

scenario_connection_server_json() {
    current_scenario="connection-server-json"
    echo "[$current_scenario]"
    local log="$TMP_DIR/cxserver-json.log"
    cat > "$log" <<'EOF'
{"@timestamp":"2025-02-02T21:03:06.725+00:00","@version":1,"message":"Error encountered, closing WebSocket: endpointId=2608459","logger_name":"com.thingworx.connectionserver.alwayson.AbstractClientEndpoint","thread_name":"vert.x-eventloop-thread-16","level":"WARN","level_value":30000}
{"@timestamp":"2025-02-02T21:03:07.001+00:00","@version":1,"message":"Session registered","logger_name":"c.t.c.a.SessionTracker","thread_name":"vert.x-eventloop-thread-2","level":"INFO","level_value":20000}
EOF
    assert_registry_sample_scenario "$log" connection_server_json 5 2
}

scenario_java_gc_g1() {
    current_scenario="java-gc-g1"
    echo "[$current_scenario]"
    local log="$TMP_DIR/gc.log"
    cat > "$log" <<'EOF'
[2025-04-05T11:10:47.867+0000][info][gc] GC(0) Pause Young (Normal) (G1 Evacuation Pause) 2433M->66M(49152M) 18.406ms
[2025-04-05T12:00:03.101+0000][info][gc] GC(7) Pause Young (Concurrent Start) (Metadata GC Threshold) 512M->128M(49152M) 7.250ms
[2025-04-05T11:10:50.305+0000][info][gc] GC(2) Pause Remark 74M->74M(320M) 2.422ms
[2025-04-05T11:10:50.309+0000][info][gc] GC(2) Pause Cleanup 82M->82M(320M) 0.204ms
[2024-10-16T05:27:56.233+0000][info][gc] GC(144521) To-space exhausted
[2025-06-05T11:17:57.418+0000][info][gc] Using G1
[2026-10-03T12:57:50.405+0200][info ][gc             ] GC(55) Pause Full (G1 Compaction Pause) 46M->28M(48M) 1.900ms
EOF
    # A GC log is an event ledger even though it classifies no outcome: the
    # JVM writes one line per collection it performed, so the lines are the
    # events. event_ledger and outcome classification are independent.
    assert_registry_sample_scenario "$log" java_gc_g1 6 7 yes
}

# G1 unified logging written without the level-and-tags decoration: one
# registry entry per bracket shape after the time. Each scenario feeds the
# entry's own sample lines (the lines build_format_registry() self-tests at
# every startup) and asserts the entry binds under its own name, reads every
# line, and is an event ledger.
GC_TAGLESS_CONTRACT='features/656-gc-log-tagless-decorations.md'

scenario_java_gc_g1_time() {
    current_scenario="java-gc-g1-time"
    echo "[$current_scenario]"
    local log="$TMP_DIR/gc-time.log"
    cat > "$log" <<'EOF'
[2026-10-03T12:57:50.354+0200] GC(0) Pause Young (Normal) (G1 Evacuation Pause) 22M->8M(48M) 1.845ms
[2026-10-03T09:41:12.945+0000] GC(9) Pause Young (Normal) (G1 Evacuation Pause) (Evacuation Failure) 43M->38M(48M) 0.637ms
[2026-10-03T12:57:50.364+0200] GC(6) Pause Remark 35M->35M(48M) 0.103ms
[2026-10-03T10:57:50.365+0000] GC(6) Pause Cleanup 28M->28M(48M) 0.060ms
[2026-10-03T12:57:50.484+0200] GC(143) Pause Full (System.gc()) 18M->17M(48M) 1.257ms
[2026-10-03T12:57:50.376+0200] GC(20) To-space exhausted
[2026-10-03T12:57:50.332+0200] Using G1
EOF
    assert_registry_sample_scenario "$log" java_gc_g1_time 29 7 yes
}

scenario_java_gc_g1_time_uptime() {
    current_scenario="java-gc-g1-time-uptime"
    echo "[$current_scenario]"
    local log="$TMP_DIR/gc-time-uptime.log"
    cat > "$log" <<'EOF'
[2026-10-03T12:57:50.354+0200][0.036s] GC(0) Pause Young (Normal) (G1 Evacuation Pause) 22M->8M(48M) 1.845ms
[2026-10-03T11:41:12.945+0200][0.037s] GC(9) Pause Young (Normal) (G1 Evacuation Pause) (Evacuation Failure) 43M->38M(48M) 0.637ms
[2026-10-03T12:57:50.364+0200][0.045s] GC(6) Pause Remark 35M->35M(48M) 0.103ms
[2026-10-03T12:57:50.365+0200][0.047s] GC(6) Pause Cleanup 28M->28M(48M) 0.060ms
[2026-10-03T12:57:50.405+0200][0.087s] GC(55) Pause Full (G1 Compaction Pause) 46M->28M(48M) 1.900ms
[2026-10-03T12:57:50.376+0200][0.058s] GC(20) To-space exhausted
[2026-10-03T12:57:50.332+0200][0.014s] Using G1
EOF
    assert_registry_sample_scenario "$log" java_gc_g1_time_uptime 30 7 yes
}

scenario_java_gc_g1_time_level() {
    current_scenario="java-gc-g1-time-level"
    echo "[$current_scenario]"
    local log="$TMP_DIR/gc-time-level.log"
    cat > "$log" <<'EOF'
[2026-10-03T12:57:50.354+0200][info] GC(0) Pause Young (Normal) (G1 Evacuation Pause) 22M->8M(48M) 1.845ms
[2026-10-03T11:41:12.945+0200][info] GC(9) Pause Young (Normal) (G1 Evacuation Pause) (Evacuation Failure) 43M->38M(48M) 0.637ms
[2026-10-03T12:57:50.364+0200][info ] GC(6) Pause Remark 35M->35M(48M) 0.103ms
[2026-10-03T12:57:50.365+0200][info] GC(6) Pause Cleanup 28M->28M(48M) 0.060ms
[2026-10-03T12:57:50.405+0200][info ] GC(55) Pause Full (G1 Compaction Pause) 46M->28M(48M) 1.900ms
[2026-10-03T12:57:50.376+0200][info] GC(20) To-space exhausted
[2026-10-03T12:57:50.332+0200][info ] Using G1
EOF
    assert_registry_sample_scenario "$log" java_gc_g1_time_level 31 7 yes
}

scenario_java_gc_g1_time_pid() {
    current_scenario="java-gc-g1-time-pid"
    echo "[$current_scenario]"
    local log="$TMP_DIR/gc-time-pid.log"
    cat > "$log" <<'EOF'
[2026-10-03T12:57:50.354+0200][91284] GC(0) Pause Young (Normal) (G1 Evacuation Pause) 22M->8M(48M) 1.845ms
[2026-10-03T11:41:12.945+0200][83936] GC(9) Pause Young (Normal) (G1 Evacuation Pause) (Evacuation Failure) 43M->38M(48M) 0.637ms
[2026-10-03T12:57:50.364+0200][32259] GC(6) Pause Remark 35M->35M(48M) 0.103ms
[2026-10-03T12:57:50.365+0200][91284] GC(6) Pause Cleanup 28M->28M(48M) 0.060ms
[2026-10-03T12:57:50.405+0200][91284] GC(55) Pause Full (G1 Compaction Pause) 46M->28M(48M) 1.900ms
[2026-10-03T12:57:50.376+0200][91284] GC(20) To-space exhausted
[2026-10-03T12:57:50.332+0200][9731] Using G1
[2026-10-03T12:57:50.484+0200][9731 ] GC(143) Pause Full (System.gc()) 18M->17M(48M) 1.257ms
EOF
    assert_registry_sample_scenario "$log" java_gc_g1_time_pid 32 8 yes
}

# Count, independently of ltl, the lines of a GC fixture that carry a pause
# record (a pause kind with the heap transition and pause time), the marker
# lines (To-space exhausted, Using G1) and the pause-start lines (a pause kind
# with no figure). Prints "records markers starts total".
gc_fixture_counts() {
    perl -ne '
        s/\r?\n\z//;
        if (/Pause (?:Young|Full|Remark|Cleanup)(?: \(.+?\))? \d[^ ]*->\d[^ ]*\(\d[^)]*\) \d[\d.]*ms\z/) { $r++ }
        elsif (/(?:To-space exhausted|Using G1)\z/) { $m++ }
        elsif (/Pause (?:Young|Full|Remark|Cleanup)(?: \(.+\))?\z/) { $s++ }
        $t++;
        END { printf "%d %d %d %d\n", $r // 0, $m // 0, $s // 0, $t // 0 }
    ' "$1"
}

# The record is the line carrying the measurement: on a JVM-written slice
# with every gc tag set at info, each pause is written twice (start without
# the figure, end with it), and only the end and the two marker kinds bind.
# `-bs 1440 -oe -n 1 -osum` via run_format_detection: the counts are read
# from -V format-detection; the slice spans under a second.
scenario_gc_tagless_start_lines() {
    current_scenario="gc-tagless-start-lines"
    echo "[$current_scenario]"
    local log; stage_fixture gc-time-jdk17.txt gc.log || return 0; log="$staged_path"
    local counts records markers starts total
    counts=$(gc_fixture_counts "$log")
    read -r records markers starts total <<< "$counts"
    if [[ -z "$total" || "$records" -eq 0 || "$starts" -eq 0 ]]; then
        echo "  FAIL  $current_scenario :: fixture carries no pause records or no start lines ($counts)"
        fail=$((fail + 1)); failures+=("$current_scenario :: fixture counts"); return
    fi
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  format: java_gc_g1_time$' \
        asserts 'A G1 log decorated with the time alone binds the time-only entry by content' \
        produced_by 'read_and_process_logs() in ltl (first-match bind); emitted by emit_format_detection_verbose()' \
        contract "$GC_TAGLESS_CONTRACT C1, D4, D8"
    assert_line "$out" pattern "^  matched_lines: $((records + markers))\$" \
        asserts "Exactly the $records pause lines carrying the heap transition and pause time plus the $markers marker lines are records; none of the $starts pause-start lines is (one record per pause)" \
        produced_by 'the java_gc_g1_time pattern in format_registry_specs() in ltl (a pause kind requires the figure); counted in read_and_process_logs()' \
        contract "$GC_TAGLESS_CONTRACT C2, D5"
    assert_line "$out" pattern "^  unmatched_lines: $((total - records - markers))\$" \
        asserts "Every other line, the $starts pause-start lines included, is unmatched" \
        produced_by 'per-file counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract "$GC_TAGLESS_CONTRACT C2, D5, D10"
}

# Run ltl -o on a fixture in a directory this scenario owns, staged as gc.log,
# and echo the directory. -o writes its products into the working directory,
# so each run gets its own fresh directory and its products are the only CSV
# files there (HARNESS-DESIGN.md section A harness owns the directory it runs
# ltl in). `-o -bs 1440`: the parity assertion reads the STATS and MESSAGES
# CSV; every fixture spans under a second, so one bucket holds the whole run.
# -V format-detection is added so the same run states which entry bound.
run_gc_csv() {
    local fixture="$1" label="$2"
    local dir="$TMP_DIR/$current_scenario/$label"
    mkdir -p "$dir"
    if [[ ! -f "$FIXTURE_DIR/$fixture" ]]; then
        echo "FAIL: fixture $FIXTURE_DIR/$fixture is missing" >&2
        return 1
    fi
    cp "$FIXTURE_DIR/$fixture" "$dir/gc.log"
    local ec
    set +e
    ( cd "$dir" && "$LTL" --disable-progress -ni -o -bs 1440 -V format-detection gc.log > run.out 2> run.out.stderr )
    ec=$?
    set -e
    if [[ "$ec" -ne 0 ]]; then
        echo "FAIL: ltl -o exited $ec for $fixture; stderr:" >&2
        sed 's/^/    /' "$dir/run.out.stderr" >&2
        return 1
    fi
    echo "$dir"
}

# The one CSV product of a kind (STATS, MESSAGES) in a run directory; fails
# when there is none, more than one, or it holds no row beneath its header,
# since two header-only CSVs compare identical.
gc_csv_product() {
    local dir="$1" kind="$2"
    local found=( "$dir"/*-LTL-"$kind"-*.csv )
    if [[ "${#found[@]}" -ne 1 || ! -s "${found[0]}" || "$(wc -l < "${found[0]}")" -lt 2 ]]; then
        return 1
    fi
    echo "${found[0]}"
}

# Parity of one tag-less fixture with its tagged twin: the same JVM run wrote
# both outputs, so the same events must give the same STATS and MESSAGES CSV,
# the twin binding the tagged entry and the fixture its own.
assert_gc_parity() {
    local fixture="$1" entry="$2" twin="$3"
    local label="${fixture%.txt}"
    local a b
    if ! a=$(run_gc_csv "$fixture" "$label") || ! b=$(run_gc_csv "$twin" "${twin%.txt}-twin-of-$label"); then
        fail=$((fail + 1)); failures+=("$current_scenario :: ltl -o run failed for $fixture or $twin"); return
    fi
    check_run "$a/run.out"
    check_run "$b/run.out"
    assert_line "$a/run.out" pattern "^  format: $entry\$" \
        asserts "The tag-less fixture $fixture binds $entry" \
        produced_by 'read_and_process_logs() in ltl (first-match bind); emitted by emit_format_detection_verbose()' \
        contract "$GC_TAGLESS_CONTRACT C1, D4, D8"
    assert_line "$b/run.out" pattern '^  format: java_gc_g1$' \
        asserts "The tagged twin $twin, written by the same JVM run, binds the tagged entry" \
        produced_by 'read_and_process_logs() in ltl (first-match bind); emitted by emit_format_detection_verbose()' \
        contract "$GC_TAGLESS_CONTRACT C3, F4"
    local kind pa pb
    for kind in STATS MESSAGES; do
        if ! pa=$(gc_csv_product "$a" "$kind") || ! pb=$(gc_csv_product "$b" "$kind"); then
            echo "  FAIL  $current_scenario :: exactly one $kind CSV with a row beneath its header expected in $a and in $b"
            fail=$((fail + 1)); failures+=("$current_scenario :: $kind CSV missing for $fixture"); continue
        fi
        assert_command label "$kind CSV of $fixture identical to its tagged twin" \
            command "cmp -s '$pa' '$pb'" \
            asserts "The same events written with and without level and tags give the same $kind CSV: same records, categories, causes, heap deltas and pause times" \
            produced_by "the $entry and java_gc_g1 entries in format_registry_specs() in ltl; CSV written by the -o writers" \
            contract "$GC_TAGLESS_CONTRACT C3, D5"
    done
    assert_command label "MESSAGES CSV of $fixture carries pause rows" \
        command "grep -q '^plain,\"\\[Pause Young\\] ' '$pa'" \
        asserts 'The compared MESSAGES CSV carries pause rows, so identity is not that of two empty tables' \
        produced_by "the $entry entry in format_registry_specs() in ltl; MESSAGES CSV writer" \
        contract "$GC_TAGLESS_CONTRACT C3"
}

# Every tag-less entry against the tagged output of the same JVM run, on a
# JDK 17 run and a JDK 21 run (the process id and thread id outputs both
# read through the process-id entry).
scenario_gc_tagless_parity() {
    current_scenario="gc-tagless-parity"
    echo "[$current_scenario]"
    assert_gc_parity gc-time-jdk17.txt        java_gc_g1_time        gc-tagged-jdk17.txt
    assert_gc_parity gc-time-uptime-jdk17.txt java_gc_g1_time_uptime gc-tagged-jdk17.txt
    assert_gc_parity gc-time-level-jdk17.txt  java_gc_g1_time_level  gc-tagged-jdk17.txt
    assert_gc_parity gc-time-pid-jdk17.txt    java_gc_g1_time_pid    gc-tagged-jdk17.txt
    assert_gc_parity gc-time-tid-jdk17.txt    java_gc_g1_time_pid    gc-tagged-jdk17.txt
    assert_gc_parity gc-time-jdk21.txt        java_gc_g1_time        gc-tagged-jdk21.txt
    assert_gc_parity gc-time-uptime-jdk21.txt java_gc_g1_time_uptime gc-tagged-jdk21.txt
    assert_gc_parity gc-time-level-jdk21.txt  java_gc_g1_time_level  gc-tagged-jdk21.txt
    assert_gc_parity gc-time-pid-jdk21.txt    java_gc_g1_time_pid    gc-tagged-jdk21.txt
}

# CRLF line endings, as the JVM writes them on Windows, read as LF.
scenario_gc_tagless_crlf() {
    current_scenario="gc-tagless-crlf"
    echo "[$current_scenario]"
    assert_command label 'the fixture keeps CRLF line endings' \
        command "perl -ne '\$lf++ unless /\\r\\n\\z/; END { exit((\$. && !\$lf) ? 0 : 1) }' '$FIXTURE_DIR/gc-time-crlf-jdk21.txt'" \
        asserts 'Every line of the CRLF fixture ends in CR LF, so the scenario exercises the carriage-return path' \
        produced_by 'tests/fixtures/format-detection/gc-time-crlf-jdk21.txt (committed fixture)' \
        contract "$GC_TAGLESS_CONTRACT C6" \
        run_free 'tests/fixtures/format-detection/gc-time-crlf-jdk21.txt'
    assert_gc_parity gc-time-crlf-jdk21.txt java_gc_g1_time gc-tagged-jdk21.txt
}

# UTC time is the time decoration at +0000 and reads through the same entry.
scenario_gc_tagless_utc() {
    current_scenario="gc-tagless-utc"
    echo "[$current_scenario]"
    assert_gc_parity gc-utctime-jdk17.txt java_gc_g1_time gc-tagged-utc-jdk17.txt
}

# A level bracket padded to "[info ]" (a debug tag set on the same output)
# reads every pause, against the tagged output padded the same way.
scenario_gc_tagless_level_padded() {
    current_scenario="gc-tagless-level-padded"
    echo "[$current_scenario]"
    local log; stage_fixture gc-time-level-padded-jdk17.txt gc.log || return 0; log="$staged_path"
    local counts records markers starts total
    counts=$(gc_fixture_counts "$log")
    read -r records markers starts total <<< "$counts"
    if [[ -z "$total" || "$records" -eq 0 ]]; then
        echo "  FAIL  $current_scenario :: fixture carries no pause records ($counts)"
        fail=$((fail + 1)); failures+=("$current_scenario :: fixture counts"); return
    fi
    assert_command label 'the fixture pads the level bracket on its pause lines' \
        command "grep -q '^\\[[^]]*\\]\\[info \\] GC([0-9]*) Pause ' '$log'" \
        asserts 'The fixture carries pause lines whose level bracket the JVM padded to [info ]' \
        produced_by 'tests/fixtures/format-detection/gc-time-level-padded-jdk17.txt (committed fixture)' \
        contract "$GC_TAGLESS_CONTRACT C5, F11" \
        run_free 'tests/fixtures/format-detection/gc-time-level-padded-jdk17.txt'
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern "^  matched_lines: $((records + markers))\$" \
        asserts "Every pause record ($records) and marker ($markers) is read although the level bracket is padded" \
        produced_by 'the java_gc_g1_time_level pattern in format_registry_specs() in ltl' \
        contract "$GC_TAGLESS_CONTRACT C5"
    assert_gc_parity gc-time-level-padded-jdk17.txt java_gc_g1_time_level gc-tagged-padded-jdk17.txt
}

# The tagged entry tolerates a padded level bracket: a tagged output with a
# debug tag set writes "[info ][gc ...]" on its pause lines.
scenario_gc_tagged_padded_level() {
    current_scenario="gc-tagged-padded-level"
    echo "[$current_scenario]"
    local log; stage_fixture gc-tagged-padded-jdk17.txt gc.log || return 0; log="$staged_path"
    local counts records markers starts total
    counts=$(gc_fixture_counts "$log")
    read -r records markers starts total <<< "$counts"
    if [[ -z "$total" || "$records" -eq 0 ]]; then
        echo "  FAIL  $current_scenario :: fixture carries no pause records ($counts)"
        fail=$((fail + 1)); failures+=("$current_scenario :: fixture counts"); return
    fi
    assert_command label 'the fixture pads the level bracket on its pause lines' \
        command "grep -q '^\\[[^]]*\\]\\[info \\]\\[gc  *\\] GC([0-9]*) Pause ' '$log'" \
        asserts 'The fixture carries tagged pause lines whose level bracket the JVM padded to [info ]' \
        produced_by 'tests/fixtures/format-detection/gc-tagged-padded-jdk17.txt (committed fixture)' \
        contract "$GC_TAGLESS_CONTRACT C4, F12" \
        run_free 'tests/fixtures/format-detection/gc-tagged-padded-jdk17.txt'
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  format: java_gc_g1$' \
        asserts 'A tagged G1 log whose level bracket is padded binds the tagged entry' \
        produced_by 'the java_gc_g1 pattern in format_registry_specs() in ltl' \
        contract "$GC_TAGLESS_CONTRACT C4, D1"
    assert_line "$out" pattern "^  matched_lines: $((records + markers))\$" \
        asserts "Every pause record ($records) and marker ($markers) is read although the level bracket is padded" \
        produced_by 'the java_gc_g1 pattern in format_registry_specs() in ltl (the level bracket admits padding)' \
        contract "$GC_TAGLESS_CONTRACT C4, D1"
}

# Each tag-less entry is a format in its own right: a tagged file and a
# time-only file in one run are two legend entries.
scenario_gc_tagless_legend() {
    current_scenario="gc-tagless-legend"
    echo "[$current_scenario]"
    local tagged; stage_fixture gc-tagged-jdk21.txt gc-tagged.log || return 0; tagged="$staged_path"
    local timeonly; stage_fixture gc-time-jdk17.txt gc.log || return 0; timeonly="$staged_path"
    # run_format_detection places extra arguments before its log argument,
    # so the tagged file is read first.
    local out; out=$(run_format_detection "$timeonly" "$tagged"); check_run "$out"
    assert_line "$out" pattern '^legend: 1=java_gc_g1,2=java_gc_g1_time$' \
        asserts 'A tagged G1 file and a time-only G1 file are two formats, each under its own name, numbered in first-detection order' \
        produced_by 'emit_format_detection_verbose() in ltl (legend)' \
        contract "$GC_TAGLESS_CONTRACT C1, D4"
}

scenario_tw_analytics_v2() {
    current_scenario="tw-analytics-v2"
    echo "[$current_scenario]"
    local log="$TMP_DIR/analytics-v2.log"
    cat > "$log" <<'EOF'
ERROR [2025-02-19 18:31:00,284] com.thingworx.sdk.impl.transport.netty.NettyChannelHandler: [ClientHandler: 76b37675] WebSocket error: An existing connection was forcibly closed by the remote host, closing connection!
INFO  [2025-02-20 04:49:11,450] org.ehcache.core.EhcacheManager: Cache 'scorefunc_cachex' created in EhcacheManager.
EOF
    assert_registry_sample_scenario "$log" tw_analytics_v2 7 2
}

scenario_tw_analytics_worker() {
    current_scenario="tw-analytics-worker"
    echo "[$current_scenario]"
    local log="$TMP_DIR/analytics-worker.log"
    cat > "$log" <<'EOF'
2025-02-20 10:06:10 [nioEventLoopGroup-2-1] WARN  io.netty.channel.ChannelInitializer - Failed to initialize a channel. Closing: [id: 0x8171dc41]
2025-02-20 10:06:11,123 [pool-2-thread-1] INFO  io.netty.util.ResourceLeakDetector - Leak detection level set to SIMPLE.
EOF
    assert_registry_sample_scenario "$log" tw_analytics_worker 8 2
}

scenario_connection_server_standard() {
    current_scenario="connection-server-standard"
    echo "[$current_scenario]"
    local log="$TMP_DIR/cxserver-standard.log"
    cat > "$log" <<'EOF'
2025-08-14 21:00:34.633 [vert.x-eventloop-thread-12] INFO  c.t.c.a.AlwaysOnHttpServerVerticle - Enabled fix for WebSocket compression sometimes causing frames to exceed maximum WebSocket frame size
2025-08-14 21:00:35.100 [vert.x-eventloop-thread-3] INFO  c.t.c.a.AlwaysOnHttpServerVerticle - Request from 10.1.2.3:52344 completed processing in 152 milliseconds
2026-05-30 16:26:46.637 [vert.x-eventloop-thread-2] ERROR class c.t.c.a.AbstractClientEndpoint - Error encountered, closing WebSocket
2026-05-30 16:26:47.001 [vert.x-eventloop-thread-1] INFO  class c.t.c.a.AlwaysOnHttpServerVerticle - Server started
EOF
    assert_registry_sample_scenario "$log" connection_server_standard 10 4
}

scenario_windchill_method_server() {
    current_scenario="windchill-method-server"
    echo "[$current_scenario]"
    local log="$TMP_DIR/MethodServer-2507180627-9144-log4j.log"
    cat > "$log" <<'EOF'
2025-07-18 04:46:41,354 INFO  [main] wt.method.server.startup  - Starting BackgroundMethodServer
2025-07-18 08:19:31,762 ERROR [ActiveMQ Session Task-3] com.ptc.windchill.esi.txn.ESITransactionUtility wcadmin - Exception while fetching a transaction from the input parameters. (wt.federation.federationResource/109) wt.util.WTException: Unable to find target object "OR:wt.part.WTPart:123456789".
2025-07-18 04:52:55,260 WARN  [JMX Monitor ThreadGroup<main> Executor Pool [Thread-21]] wt.jmx.notif.methodContextGauge  - Time=2025-07-18 04:52:55.257 +0000, Name=MethodContextsGaugeNotifier
2026-08-24 10:00:02,003 ERROR [DataSource Task Executor-1] class com.example.builders.DataUtility user01 - getDataValue(): Error
2026-08-24 10:00:05,006 ERROR [DataSource Task Executor-3] class com.example.builders.DataUtility  - getDataValue(): Error
EOF
    assert_registry_sample_scenario "$log" windchill_method_server 17 5
}

scenario_scan_telemetry() {
    current_scenario="scan-telemetry"
    echo "[$current_scenario]"

    # The codebeamer fixture drives the clean MTF story: mt12 sits behind
    # four non-ancestors in the static order, so the first match promotes
    # it to the front (exactly one promotion), after which every line hits
    # the front block and no further promotion occurs.
    local log="$LOGS_DIR/Codebeamber/codebeamer_access_log.2025-10-29.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^=== format-detection / scan ===$' \
        asserts     'The scan-telemetry sub-section is emitted inside the format-detection section' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract    'features/log-format-registry.md section -V format-detection section-contract; delimiters per HARNESS-DESIGN.md section Delimiter contract'

    assert_line "$out" \
        pattern     '^entries: 28$' \
        asserts     'All 28 scan slots are compiled into the scan (csv is outside the scan array by design)' \
        produced_by 'build_format_registry() in ltl; emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract - adding or removing a scanned format changes this count in the same commit'

    assert_line "$out" \
        pattern     '^guarded: mt12,mt9,mt19,mt20,mt4$' \
        asserts     'Exactly the three cheap-superset-guard entries (D28) carry guards, listed in static registry order' \
        produced_by 'compile_format_guard() wiring in build_format_registry(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (D28 guard set)'

    assert_line "$out" \
        pattern     '^window_size: 0$' \
        asserts     'Without --detection-window, the override is 0 (D30/D38); the window engages per file only as the fallback for unsampled input' \
        produced_by 'emit_format_detection_verbose() in ltl ($format_detection_window)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'

    # Evidence sample (umbrella D53): the dual process's primary path. The
    # 84,857-byte codebeamer fixture is larger than 3 x 8192, so three
    # parts are read at byte offsets 0, 38332, 76665 and the per-part
    # observations are deterministic for the committed fixture.
    assert_line "$out" \
        pattern     '^window_fallback: 1000$' \
        asserts     'The fallback two-phase-store window size for unsampled input is 1000 lines (D53)' \
        produced_by 'emit_format_detection_verbose() in ltl (FORMAT_DETECTION_WINDOW_FALLBACK)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract; features/log-format-registry.md D53'

    assert_line "$out" \
        pattern     '^sample_parts: 3$' \
        asserts     'The evidence sample reads three parts per file: front, middle, end (FORMAT_SAMPLE_PARTS)' \
        produced_by 'emit_format_detection_verbose() in ltl (FORMAT_SAMPLE_PARTS)' \
        contract    'features/log-format-registry.md section #388 findings - the value is the measured default; changing it changes every sample_* value below in the same commit'

    assert_line "$out" \
        pattern     '^sample_bytes_per_part: 8192$' \
        asserts     'The evidence sample reads 8192 bytes per part (FORMAT_SAMPLE_BYTES)' \
        produced_by 'emit_format_detection_verbose() in ltl (FORMAT_SAMPLE_BYTES)' \
        contract    'features/log-format-registry.md section #388 findings - the value is the measured default; changing it changes every sample_* value below in the same commit'

    assert_line "$out" \
        pattern     '^  window: 0$' \
        asserts     'A sampled plain file engages no fallback window (window: 0) — the sample served it' \
        produced_by 'read_and_process_logs() in ltl (window engagement); emitted by emit_format_detection_sample_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample: yes$' \
        asserts     'A plain file is sampled (the primary path of the dual process)' \
        produced_by 'sample_file_for_detection() in ltl; emitted by emit_format_detection_sample_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_file_bytes: 84857$' \
        asserts     'The sample records the file byte size it divided (the committed codebeamer fixture is 84,857 bytes)' \
        produced_by 'sample_file_for_detection() in ltl (-s on the sample handle)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_whole_file: no$' \
        asserts     'A file larger than sample_parts x sample_bytes_per_part is sampled in parts, not read whole' \
        produced_by 'sample_file_for_detection() in ltl' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_lines: 230$' \
        asserts     'Three 8192-byte parts of the codebeamer fixture yield 230 whole lines after discarding the partial line at each part edge' \
        produced_by 'sample_file_for_detection() in ltl (edge-line discard)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53) - value is deterministic for the committed fixture at the default sample shape'

    assert_line "$out" \
        pattern     '^  sample_matched_lines: 230$' \
        asserts     'Every sampled codebeamer line is recognised by the registry patterns directly, without entering the production scan (scan_attempts stays 741)' \
        produced_by 'sample_file_for_detection() in ltl (direct pattern recognition, static cascade order)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_formats: mt12=230$' \
        asserts     'The sample attributes all 230 recognised lines to entry mt12, keyed by entry name in static registry order' \
        produced_by 'sample_file_for_detection() in ltl; emitted by emit_format_detection_sample_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^  sample_part: 1 offset=0 bytes=8192 lines=86 avg_line=94 matched=86 first_ts="29/Oct/2025:08:03:31 \+0000" last_ts="29/Oct/2025:08:44:07 \+0000"$' \
        asserts     'Part 1 starts at byte 0, keeps 86 whole lines (avg 94 bytes), all recognised, and reports the raw (unparsed) first and last timestamp captures' \
        produced_by 'sample_file_for_detection() in ltl (per-part observations; timestamp_str capture via the field map)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53) - deterministic for the committed fixture'

    assert_line "$out" \
        pattern     '^  sample_part: 3 offset=76665 bytes=8192 lines=87 avg_line=94 matched=87 first_ts="29/Oct/2025:11:20:56 \+0000" last_ts="29/Oct/2025:12:04:02 \+0000"$' \
        asserts     'The last part is positioned so its read ends at EOF (offset = size - bytes) and its last_ts is the file'"'"'s final timestamp' \
        produced_by 'sample_file_for_detection() in ltl (end-part placement)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53) - deterministic for the committed fixture'

    assert_line "$out" \
        pattern     '^  sample_us: [0-9]+\.[0-9]$' \
        asserts     'The sample wall time is reported as a one-decimal microsecond value (nondeterministic: shape asserted, never the value)' \
        produced_by 'emit_format_detection_sample_verbose() in ltl' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$out" \
        pattern     '^final_order: mt12,' \
        asserts     'After the codebeamer run, mt12 (no pinned ancestors) leads the MTF scan order' \
        produced_by 'format_registry_promote() in ltl; emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (D26 pinned-closure MTF)'

    assert_line "$out" \
        pattern     '^promotions: 0$' \
        asserts     'A single-format file causes NO promotion: election fronts the format the evidence named before line 1, so every line hits the already-optimal front block' \
        produced_by 'format_elect_scan_front() in ltl fronts the elected group; format_registry_promote() increments only on actual reorders' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (D60 elevation by election)'

    assert_line "$out" \
        pattern     '^match_counts: .*mt12=741' \
        asserts     'All 741 codebeamer lines are attributed to entry mt12 in the per-entry match counts' \
        produced_by 'FR_MATCHES increment in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract - counts are per registry entry (FR_NAME), static registry order'

    assert_line "$out" \
        pattern     '^  scan_attempts: 741$' \
        asserts     'Every line of the 741-line fixture entered the registry scan exactly once' \
        produced_by 'per-file scan counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'

    assert_line "$out" \
        pattern     '^  scan_failed_attempts: 0$' \
        asserts     'A fully-matched file records zero failed scan attempts' \
        produced_by 'per-file scan counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'
}

scenario_scan_telemetry_nomatch() {
    current_scenario="scan-telemetry-nomatch"
    echo "[$current_scenario]"

    # 300 unmatchable lines exercise the no-match path past the 1-in-256
    # sampling threshold, so exactly one sampled timing must be recorded;
    # 20 codebeamer lines appended after them prove failed attempts and
    # matches coexist in one file's counters.
    local src="$LOGS_DIR/Codebeamber/codebeamer_access_log.2025-10-29.txt"
    local log="$TMP_DIR/scan-nomatch-mixed.txt"
    {
        for i in $(seq 1 300); do echo "junk unmatched line $i without any timestamp"; done
        head -20 "$src"
    } > "$log"
    if [[ ! -s "$log" ]]; then
        echo "FAIL: could not derive no-match fixture from $src" >&2
        exit 1
    fi

    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^  scan_failed_attempts: 300$' \
        asserts     'Each of the 300 unmatchable lines records one failed scan attempt' \
        produced_by 'per-file scan counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'

    assert_line "$out" \
        pattern     '^  scan_attempts: 320$' \
        asserts     'scan_attempts counts matched and failed scans together (300 junk + 20 codebeamer lines)' \
        produced_by 'per-file scan counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'

    assert_line "$out" \
        pattern     '^nomatch_scan_samples: 1$' \
        asserts     '300 no-match scans cross the 1-in-256 sampling threshold exactly once' \
        produced_by 'no-match sampling in read_and_process_logs() (FORMAT_SCAN_NOMATCH_SAMPLE_EVERY)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract - the sampling interval is part of the contract; changing it changes this count'

    assert_line "$out" \
        pattern     '^nomatch_scan_avg_us: [0-9]+\.[0-9]$' \
        asserts     'With at least one sample, the average no-match scan cost is reported as a one-decimal microsecond value (dash only when zero samples)' \
        produced_by 'emit_format_detection_verbose() in ltl (sampled no-match accumulator)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'

    # Same fixture through the two-phase-store window path: prefill
    # classifications must fold into the same per-file counters (no
    # double-count on held-line replay) and the resolved N is reported.
    local wout
    wout=$(run_format_detection "$log" --detection-window=8)
    check_run "$wout"

    assert_line "$wout" \
        pattern     '^window_size: 8$' \
        asserts     'With --detection-window=8, the sub-section reports the resolved window size' \
        produced_by 'emit_format_detection_verbose() in ltl ($format_detection_window)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (D30/D38 window structure)'

    assert_line "$wout" \
        pattern     '^  window: 8$' \
        asserts     'The --detection-window override engages the fallback window for a sampled file too (dual process: both paths exercisable), at the override size' \
        produced_by 'read_and_process_logs() in ltl (window engagement: override > sampled ? 0 : fallback)' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'

    assert_line "$wout" \
        pattern     '^  scan_attempts: 320$' \
        asserts     'Window prefill classifications count as scan attempts and held-line replays are not re-counted: the total is identical to the windowless run' \
        produced_by 'window prefill + per-file scan counters in read_and_process_logs()' \
        contract    'features/log-format-registry.md section -V format-detection section-contract'
}

# ---------- #453 success/failure classification (S3) -----------------------
#
# The `format-detection / classification` sub-section is run-level: one block
# per run, every key deterministic for a committed fixture, so the scenarios
# below assert values and never mere presence. The fixtures are the smallest
# inputs carrying each signal - ten access lines (one per HTTP status family),
# seven GC lines for a format that declines to classify, six diagnostics lines
# for the global default - so the coarsest bucket with no empty buckets
# (`-bs 1440 -oe`, HARNESS-DESIGN.md section Invocation coherence) serves every
# assertion: classification counts a line at the include point and never reads
# a bucket.
CLASSIFICATION_CONTRACT='features/453-success-failure-classification-event-ledger.md section `-V` section-contract changes (D20)'
SUMMARY_ROWS_PRODUCER='print_summary_table() in ltl (the SUCCESS CLASSIFIED / FAILURE CLASSIFIED rows, reading $total_successes/$total_failures and the $cls_*_declared flags set at the include point)'
RULE_CHANGE_PRODUCER='format_classification_rule_change() in ltl, called from the include point in read_and_process_logs() when $line_cls_sig differs from the file'"'"'s current signature; lines emitted by emit_format_detection_verbose()'
CLASSIFICATION_PRODUCER='emit_format_detection_verbose() in ltl (format-detection / classification sub-section, reading $total_successes/$total_failures accumulated at the include point in read_and_process_logs())'

# Read one key of the classification sub-section out of a capture. A missing
# sub-section header, or a key absent from it, is a hard failure - never an
# empty string carried forward (HARNESS-DESIGN.md Traps 2 and 3).
classification_value() {
    local capture="$1" key="$2" value
    if ! grep -qE '^=== format-detection / classification ===$' "$capture"; then
        echo "FAIL: classification sub-section header not found in $capture" >&2
        exit 1
    fi
    value=$(sed -n '/^=== format-detection \/ classification ===$/,/^=== END format-detection \/ classification ===$/p' "$capture" \
            | grep -E "^$key: " | awk '{print $2}') || value=""
    if [[ -z "$value" ]]; then
        echo "FAIL: key '$key' not found in the classification sub-section of $capture" >&2
        exit 1
    fi
    echo "$value"
}

# Sum the `successes` and `failures` columns over every message row of the
# MESSAGES CSV written into directory $1, printed as "<successes> <failures>".
# Parsed with python3's csv reader: message fields are quoted and carry commas,
# so a naive comma split misaligns the columns. Anything that would yield an
# empty or partial sum - no CSV, more than one CSV, no rows, a missing column -
# exits non-zero so the caller fails rather than asserting on nothing.
csv_outcome_sums() {
    python3 - "$1" <<'PY'
import csv, glob, sys
found = sorted(glob.glob(sys.argv[1] + '/*LTL-MESSAGES*.csv'))
if len(found) != 1:
    sys.stderr.write("expected exactly one MESSAGES CSV in %s, found %d\n" % (sys.argv[1], len(found)))
    sys.exit(1)
with open(found[0], newline='') as fh:
    rows = list(csv.DictReader(fh))
if not rows:
    sys.stderr.write("no message rows in %s\n" % found[0])
    sys.exit(1)
for col in ('successes', 'failures'):
    if col not in rows[0]:
        sys.stderr.write("column '%s' absent from %s\n" % (col, found[0]))
        sys.exit(1)
print("%d %d" % (sum(int(r['successes']) for r in rows),
                 sum(int(r['failures']) for r in rows)))
PY
}

# Run ltl with -o against $2 inside its own directory under $TMP_DIR, named by
# $1. ltl writes its CSVs into the current directory, so each run needs a
# directory of its own; $TMP_DIR is cleaned by the EXIT trap, keeping transient
# artifacts out of any deliverables area (HARNESS-DESIGN.md Traps 9 and 10).
# No `-n` limit: the assertion sums every message row, so no row may be
# withheld from the CSV. Echoes the capture path; its stderr is beside it and
# its outcome in <capture>.rc (record_run).
run_classification_csv() {
    local tag="$1" log="$2"
    shift 2
    local dir="$TMP_DIR/$current_scenario/$tag"
    mkdir -p "$dir"
    local outfile="$dir/capture.out"
    set +e
    ( cd "$dir" && "$LTL" --disable-progress -ni -bs 1440 -oe -o -V format-detection "$@" "$log" ) \
        > "$outfile" 2>"$outfile.stderr"
    local ec=$?
    set -e
    record_run "$outfile" "$ec"
    if [[ "$(cat "$outfile.rc")" == 0 ]] && ! grep -qE '^=== format-detection ===$' "$outfile"; then
        echo no-section > "$outfile.rc"
    fi
    echo "$outfile"
}

scenario_classification_access() {
    current_scenario="classification-access"
    echo "[$current_scenario]"

    # Ten Tomcat access lines, one per HTTP status family: 1xx/2xx/3xx are
    # successes (6 lines), 4xx/5xx failures (4 lines), every line classified.
    local log="$REPO_DIR/tests/fixtures/http-status-families.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^=== format-detection / classification ===$' \
        asserts     'The run-level classification sub-section is emitted inside the format-detection section' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT; delimiters per HARNESS-DESIGN.md section Delimiter contract"

    assert_line "$out" \
        pattern     '^lines_included: 10$' \
        asserts     'lines_included is the existing run counter unchanged: matched lines that survived filtering (all ten fixture lines)' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - lines_included is \$total_lines_included, unchanged in meaning (R5)"

    assert_line "$out" \
        pattern     '^successes: 6$' \
        asserts     'The six 1xx/2xx/3xx access lines are classified as successes by the access family status criteria' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - successes counts lines whose outcome was success at the include point"

    assert_line "$out" \
        pattern     '^failures: 4$' \
        asserts     'The four 4xx/5xx access lines are classified as failures' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - failures counts lines whose outcome was failure at the include point"

    assert_line "$out" \
        pattern     '^classified: 10$' \
        asserts     'classified is successes + failures, computed by the tool rather than re-derived by every consumer' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - classified = successes + failures"

    assert_line "$out" \
        pattern     '^unclassified: 0$' \
        asserts     'An access log with a status code on every line leaves no line unclassified' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified = lines_included - classified"

    assert_line "$out" \
        pattern     '^unclassified_pct: 0\.0$' \
        asserts     'The unclassified share is reported to one decimal, and is 0.0 when every included line was classified' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified / lines_included x 100, one decimal"

    assert_line "$out" \
        pattern     '^unmatched_lines: 0$' \
        asserts     'The run total of unmatched lines sits beside the shortfall; no fixture line went unrecognised' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - run total of the per-file unmatched_lines key (R5: an unmatched line is never included)"

    assert_line "$out" \
        pattern     '^event_ledger_files: 1/1$' \
        asserts     'The single bound file is an event ledger: one Tomcat access line per request handled, so the shortfall is meaningful for this run' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - event-ledger files / files with a bind (R8, D19)"

    assert_line "$out" \
        pattern     '^rule_changes: 0$' \
        asserts     'A single-format run flips no occupant mid-file, so no criteria signature changes' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_changes counts mid-file flips whose occupants carry different criteria signatures (D19)"

    assert_absent "$out" \
        pattern     '^rule_change: ' \
        asserts     'The per-flip rule_change: detail lines are contracted ABSENT when rule_changes is 0, so a capture never carries an empty list' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_change: is absent when the count is 0"

    assert_line "$out" \
        pattern     '^default_failure: category_bucket=\^\(\?:ERROR\|FATAL\|CRITICAL\|SEVERE\|ALERT\|EMERGENCY\)\$$' \
        asserts     'The capture is self-describing about the global default failure rule in force: the canonical field=pattern signature of the resolved default failure list' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - signature is field=pattern conditions, criteria joined by | and conditions by & (D15)"

    assert_line "$out" \
        pattern     '^=== END format-detection / classification ===$' \
        asserts     'The classification sub-section carries its own END marker so a harness can range-extract it unambiguously' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT; delimiters per HARNESS-DESIGN.md section Delimiter contract"

    assert_line "$out" \
        pattern     '^=== END format-detection ===$' \
        asserts     'The sub-section is emitted inside the parent section, whose END marker still closes the whole block after it' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - the sub-section is emitted inside the parent before its END marker"
}

scenario_classification_declining() {
    current_scenario="classification-declining"
    echo "[$current_scenario]"

    # java_gc_g1 declines to classify (its criteria are the research question
    # filed as #483), so every included line is unclassified while the format
    # remains an event ledger: coverage is maximal, the outcome is unknown.
    local log="$REPO_DIR/tests/fixtures/gc-g1-categories.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^lines_included: 7$' \
        asserts     'All seven GC lines survive filtering and reach the include point, whether or not they can be classified' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - lines_included is unchanged in meaning by classification (R5)"

    assert_line "$out" \
        pattern     '^successes: 0$' \
        asserts     'A format that declines to classify asserts no success: unclassified is a third outcome, never a default to one side' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - java_gc_g1 declines to classify until #483 lands (D9)"

    assert_line "$out" \
        pattern     '^failures: 0$' \
        asserts     'A format that declines to classify asserts no failure either, and does not fall back to the global default' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - an entry may explicitly decline to classify (R4, D9)"

    assert_line "$out" \
        pattern     '^classified: 0$' \
        asserts     'Nothing is classified on a declining format, so no reliability figure can be computed from this run' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - classified = successes + failures"

    assert_line "$out" \
        pattern     '^unclassified: 7$' \
        asserts     'Every included line of a declining format is unclassified' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified = lines_included - classified"

    assert_line "$out" \
        pattern     '^unclassified_pct: 100\.0$' \
        asserts     'A wholly unclassified run reports 100.0, the signal a consumer reads to say the figure is unavailable' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified / lines_included x 100, one decimal"

    assert_line "$out" \
        pattern     '^event_ledger_files: 1/1$' \
        asserts     'Declining to classify does not stop a format being an event ledger: every GC pause produces a line, so coverage is maximal even though the outcome is undecided' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - event-ledger files / files with a bind (R8, D9)"
}

scenario_classification_default() {
    current_scenario="classification-default"
    echo "[$current_scenario]"

    # Six diagnostics lines, one per log level. The global default declares
    # failure only (an INFO line is not evidence of success), so FATAL and
    # ERROR are failures and the remaining four levels are unclassified.
    local log="$REPO_DIR/tests/fixtures/log-level-vocabulary.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^lines_included: 6$' \
        asserts     'All six diagnostics lines survive filtering and reach the include point' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - lines_included is unchanged in meaning by classification (R5)"

    assert_line "$out" \
        pattern     '^failures: 2$' \
        asserts     'The inherited global default classifies the FATAL and ERROR lines as failures; WARN is not a failure without a matching message condition' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - an entry declaring nothing inherits the global default failure list (R4, D3, D15)"

    assert_line "$out" \
        pattern     '^successes: 0$' \
        asserts     'The global default declares failure only: success cannot be asserted from a diagnostics line, so an INFO line is unclassified rather than a success' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - the global default declares failure only (D7)"

    assert_line "$out" \
        pattern     '^unclassified: 4$' \
        asserts     'The WARN, INFO, DEBUG and TRACE lines are unclassified under the failure-only default' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified = lines_included - classified (D7)"

    assert_line "$out" \
        pattern     '^unclassified_pct: 66\.7$' \
        asserts     'The unclassified share is rounded to one decimal (4 of 6 lines reads 66.7, not 66.66666)' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - unclassified / lines_included x 100, one decimal"

    assert_line "$out" \
        pattern     '^event_ledger_files: 0/1$' \
        asserts     'A diagnostics log is not an event ledger - it records what a component chose to log, not one line per operation - so the file counts in the denominator only' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - event-ledger files / files with a bind (R8, D19)"
}

scenario_classification_consolidation_reconciles() {
    current_scenario="classification-consolidation-reconciles"
    echo "[$current_scenario]"

    # The S3 obligation: the per-message outcome slots ride through
    # consolidation. The same fixture is run twice - plain, and consolidated at
    # -g 60, which merges the ten message keys into seven, one of them mixed
    # ([201] and [403] POST /store/orders, a success and a failure) - and the
    # successes and failures columns of the MESSAGES CSV must sum to the same
    # totals in both runs. The run-level counters are a partition of the
    # included lines (#456 D4, D5): every line of a mixed row leaves the
    # counter it was counted in for MIXED, so the consolidated run reconciles
    # as successes + failures + mixed, and consolidation moves lines into
    # MIXED and nowhere else. Every fixture line is classified, so the CSV's
    # classified total equals that sum.
    local log="$REPO_DIR/tests/fixtures/http-status-families.txt"

    local plain_out cons_out
    plain_out=$(run_classification_csv plain "$log")
    check_run "$plain_out"
    cons_out=$(run_classification_csv consolidated "$log" -g 60)
    check_run "$cons_out"
    if failed_run "$plain_out" || failed_run "$cons_out"; then
        echo "  SKIP  $current_scenario :: the reconciliation checks (a run they compare failed)"
        return
    fi

    local plain_dir cons_dir
    plain_dir=$(dirname "$plain_out")
    cons_dir=$(dirname "$cons_out")

    local plain_sums cons_sums
    plain_sums=$(csv_outcome_sums "$plain_dir")
    if [[ -z "$plain_sums" ]]; then
        echo "FAIL: could not sum the unconsolidated MESSAGES CSV in $plain_dir" >&2
        exit 1
    fi
    cons_sums=$(csv_outcome_sums "$cons_dir")
    if [[ -z "$cons_sums" ]]; then
        echo "FAIL: could not sum the consolidated MESSAGES CSV in $cons_dir" >&2
        exit 1
    fi

    local plain_s plain_f plain_mixed cons_s cons_f cons_mixed
    plain_s=$(classification_value "$plain_out" successes)
    plain_f=$(classification_value "$plain_out" failures)
    plain_mixed=$(classification_value "$plain_out" mixed)
    cons_s=$(classification_value "$cons_out" successes)
    cons_f=$(classification_value "$cons_out" failures)
    cons_mixed=$(classification_value "$cons_out" mixed)
    local cons_csv_total
    cons_csv_total=$(( ${cons_sums% *} + ${cons_sums#* } ))

    assert_command \
        command     "[[ '$plain_sums' == '6 4' ]]" \
        label       "unconsolidated MESSAGES CSV rows sum to successes=6 failures=4 (observed: $plain_sums)" \
        asserts     'The per-message success/failure columns of the CSV account for every classified line of the run: six successes and four failures spread over the ten message keys' \
        produced_by 'the MESSAGES CSV row writer in print_summary_table() reading the per-message outcomes slots; merge_consolidation_stats() sums them element-wise' \
        contract    "$CLASSIFICATION_CONTRACT / section 10 S3 obligation"

    assert_command \
        command     "[[ '$cons_sums' == '6 4' ]]" \
        label       "consolidated (-g 60) MESSAGES CSV rows sum to successes=6 failures=4 (observed: $cons_sums)" \
        asserts     'Consolidation merges message keys without losing or double-counting an outcome: the merged rows carry the same totals as the unconsolidated ones' \
        produced_by 'the MESSAGES CSV row writer in print_summary_table() reading the per-message outcomes slots; merge_consolidation_stats() sums them element-wise' \
        contract    "$CLASSIFICATION_CONTRACT / section 10 S3 obligation - a consolidated run's merged counts equal the unconsolidated totals"

    assert_command \
        command     "[[ '$plain_sums' == '$plain_s $plain_f' && '$plain_mixed' == '0' ]]" \
        label       "the unconsolidated CSV sums equal its own sub-section counts, with nothing mixed (section: $plain_s $plain_f mixed $plain_mixed, CSV: $plain_sums)" \
        asserts     'Without consolidation every message row is one key and so uniform: the per-message store and the run-level counters are two views of one classification, and no line is mixed' \
        produced_by "the MESSAGES CSV row writer in print_summary_table() reading the per-message outcomes slots; run-level counts from $CLASSIFICATION_PRODUCER; resolve_message_classification_states() in ltl" \
        contract    "$CLASSIFICATION_CONTRACT / section 10 S3 obligation; features/456-per-message-success-failure-indicator.md D4, D5"

    assert_command \
        command     "[[ \$(( $cons_s + $cons_f + $cons_mixed )) -eq $cons_csv_total ]]" \
        label       "the consolidated sub-section reconciles with its CSV as successes + failures + mixed (section: $cons_s + $cons_f + mixed $cons_mixed, CSV classified: $cons_csv_total)" \
        asserts     'A consolidated run moves the lines of a mixed row out of the success and failure counters into MIXED, so its run-level successes, failures and mixed together account for every classified line its MESSAGES CSV carries' \
        produced_by "resolve_message_classification_states() in ltl, after group_similar_messages(); run-level counts from $CLASSIFICATION_PRODUCER" \
        contract    "features/456-per-message-success-failure-indicator.md D4, D5 - the run-level figures are a partition of the included lines"

    assert_command \
        command     "[[ $cons_s -le $plain_s && $cons_f -le $plain_f && \$(( ($plain_s - $cons_s) + ($plain_f - $cons_f) )) -eq $cons_mixed ]]" \
        label       "consolidation moves lines only into MIXED (plain: $plain_s $plain_f, consolidated: $cons_s $cons_f mixed $cons_mixed)" \
        asserts     'Consolidation is a presentation of the message store, not a re-classification: the only run-level movement it causes is lines of a mixed row leaving the counter they were counted in for MIXED' \
        produced_by "resolve_message_classification_states() in ltl; successes/failures accumulated at the include point in read_and_process_logs()" \
        contract    "$CLASSIFICATION_CONTRACT - successes/failures are accumulated at the include point (D16, D17); features/456-per-message-success-failure-indicator.md D4, D5"
}

scenario_variant_ambiguity_note() {
    current_scenario="variant-ambiguity-note"
    echo "[$current_scenario]"

    # D47/I6 (#384): binding a variant-group member that was selected by
    # default — nothing in the file name or content decided between the
    # producers — emits one stderr note naming the consequence and the
    # overrides. The note is an intentional diagnostic — it never carries an
    # ` at ... line` suffix, so check_run stays clean. The
    # connection-server fixture rewritten to a day-3 date leaves both
    # members of its group alive (no impossible month under either layout)
    # and carries no name evidence, so the group default holds by its
    # standing credit (basis default). The access shapes form no group
    # since #444 revised D3, so this is the one shipping group.
    local undecided="$TMP_DIR/$current_scenario/renamed-cxserver.txt"; mkdir -p "$(dirname "$undecided")"
    sed 's/^2026-05-30/2026-05-03/' "$FIXTURE_DIR/connection-server.txt" > "$undecided"
    local out
    out=$(run_format_detection "$undecided")
    check_run "$out"

    assert_line "$out.notices" \
        pattern     '^format-producer-undecided \| connection_server_standard \| the detected log format is written by more than one producer and the date layout differs between them; nothing in the file name or content decided which \| [^|]*renamed-cxserver\.txt \| use -lf integration_runtime_standard if the file comes from the other producer$' \
        asserts     'Binding a default-selected variant-group member without deciding evidence emits the note on stderr once per file, naming the file, the consequence class (here the date layout) and -lf with every other member (#444 D15)' \
        produced_by 'format_variant_ambiguity_note() in ltl (first-match block)' \
        contract    'features/log-format-registry.md section Drop 1.5 I6 (ambiguity note); the note text is part of the contract'
    assert_line "$out" \
        pattern     '^  selection_basis: default$' \
        asserts     'The note fires only when the selection basis is default' \
        produced_by 'select_format_variants() in ltl' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'

    # Contracted absence 1: a pin names the format, so no assumption is in effect.
    local out_pin
    out_pin=$(run_format_detection "$undecided" -lf connection_server_standard)
    check_run "$out_pin"
    assert_absent "$out_pin.notices" \
        pattern     '^format-producer-undecided ' \
        asserts     'With -lf given, the note is contracted ABSENT: the user named the format' \
        produced_by 'format_variant_ambiguity_note() in ltl (pin gate)' \
        contract    'features/log-format-registry.md section Drop 1.5 I6 (ambiguity note)'

    # Contracted absence 2: a format outside any variant group (codebeamer)
    # never triggers the note.
    local out_cb
    out_cb=$(run_format_detection "$LOGS_DIR/Codebeamber/codebeamer_access_log.2025-10-29.txt")
    check_run "$out_cb"
    assert_absent "$out_cb.notices" \
        pattern     '^format-producer-undecided ' \
        asserts     'A format that is not a member of a variant group is contracted to never emit the note — the gate is group membership plus a default-basis selection' \
        produced_by 'format_variant_ambiguity_note() in ltl (variant-group gate)' \
        contract    'features/log-format-registry.md section Drop 1.5 I6 (ambiguity note)'

    # Contracted absence 3: the same content under the producer-true name is
    # decided by evidence (stem), so no assumption is in effect.
    local staged; stage_fixture connection-server.txt cxserver.1.log || return 0; staged="$staged_path"
    local out_named
    out_named=$(run_format_detection "$staged")
    check_run "$out_named"
    assert_absent "$out_named.notices" \
        pattern     '^format-producer-undecided ' \
        asserts     'Filename stem evidence decides the variant (basis evidence), so the default-selection note is contracted ABSENT' \
        produced_by 'format_variant_ambiguity_note() in ltl (selection-basis gate)' \
        contract    'features/log-format-registry.md section Drop 1.5 I6 (ambiguity note)'
    assert_line "$out_named" \
        pattern     '^  selection_basis: evidence$' \
        asserts     'The producer-true name selects the member by stem evidence' \
        produced_by 'select_format_variants() in ltl' \
        contract    'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
}


# ---------- #384 variant selection (committed fixtures, D51) ----------------
# Every run uses -bs 1440 -oe: the fixtures span months (and the mixed
# fixture pairs files a year apart), and these scenarios assert detection,
# not buckets — no empty-bucket memory for a time axis nobody reads.

scenario_classification_format_switch() {
    current_scenario="classification-format-switch"
    echo "[$current_scenario]"

    # D19: a file in which a second format wins the scan mid-way. Four Tomcat
    # access-log lines (status-code criteria) followed by three ThingWorx
    # application-log lines (the default level criterion): the criteria
    # signatures differ, so the change at line 5 is counted, listed, told to
    # the user once, and the file's event-ledger property follows the new
    # entry.
    local log="$REPO_DIR/tests/fixtures/classification-format-switch.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^rule_changes: 1$' \
        asserts     'One change of classifying entry with differing criteria signatures is counted for the run' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_changes counts mid-file changes whose old and new entry carry different criteria signatures (D19, D32)"

    assert_line "$out" \
        pattern     '^rule_change: file=.*/classification-format-switch\.txt line=5 from=access_common_duration to=thingworx_standard$' \
        asserts     'The change is listed with the file, the line at which the new rules took effect, and the old and new format slugs' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_change: file=<path> line=N from=<slug> to=<slug> (D19)"

    assert_line "$out.notices" \
        pattern     '^classification-rules-changed \| .*classification-format-switch\.txt line 5 \| the classification rules changed because the detected log format changed from access_common_duration to thingworx_standard; lines before this point were classified under the previous rules \| ' \
        asserts     'The user is told, in a notice, at which line the rules changed, from which format to which, and that earlier lines were classified under the previous rules' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - D19 note text; registered on #412 as a producer to migrate"

    assert_line "$out" \
        pattern     '^  event_ledger: no$' \
        asserts     'The file'"'"'s event-ledger property follows the entry its lines are classified under: an access log (ledger) that turns into an application log (not a ledger) ends the run as a non-ledger file' \
        produced_by 'format_classification_rule_change() in ltl re-binding $format_detection{$file}{event_ledger}' \
        contract    "$CLASSIFICATION_CONTRACT - event_ledger re-set whenever the classifying entry changes (D19)"

    assert_line "$out" \
        pattern     '^successes: 3$' \
        asserts     'The three 2xx access lines before the change are successes under the access rules and are not revisited after it' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - lines classified before the change are not revisited (D19)"

    assert_line "$out" \
        pattern     '^failures: 2$' \
        asserts     'The 404 line (access rules) and the ERROR line (default level rule) are both failures: each line is classified under the criteria of the entry that matched it' \
        produced_by "$CLASSIFICATION_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - a line is classified under the criteria of the entry that matched it (D19)"
}

scenario_classification_format_interleaved() {
    current_scenario="classification-format-interleaved"
    echo "[$current_scenario]"

    # D19's second fixture: the two formats alternate line by line (24 lines,
    # 23 changes). Every change is counted, only the first ten are listed,
    # and the user is told once per file, not once per change.
    local log="$REPO_DIR/tests/fixtures/classification-format-interleaved.txt"
    local out
    out=$(run_format_detection "$log")
    check_run "$out"

    assert_line "$out" \
        pattern     '^rule_changes: 23$' \
        asserts     'Every alternation between the two formats is counted, not only the listed ones' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_changes counts every change in the run (D19)"

    local listed
    listed=$(grep -c '^rule_change: ' "$out" || true)
    assert_command \
        reads       "$out" \
        command     "[[ '$listed' == '10' ]]" \
        label       "exactly 10 rule_change: lines listed for 23 changes (observed: $listed)" \
        asserts     'The listing is capped at the first ten changes per file so an interleaved file does not emit one line per alternation' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_change: lines list at most the first 10 per file (D19)"

    assert_line "$out" \
        pattern     '^rule_change: file=.*/classification-format-interleaved\.txt line=11 from=thingworx_standard to=access_common_duration$' \
        asserts     'The tenth listed change is the one at line 11: the listing is the first ten in file order, and the from/to slugs swap direction with every alternation' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - rule_change: lines in input order (D19)"

    local notes
    notes=$(grep -c '^classification-rules-changed ' "$out.notices" || true)
    assert_command \
        reads       "$out" \
        command     "[[ '$notes' == '1' ]]" \
        label       "exactly one rule-change notice for 23 changes (observed: $notes)" \
        asserts     'The user is told once per file, at the first change, however many times the rules change afterwards' \
        produced_by "$RULE_CHANGE_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - note once per file, at the first change (D19)"
}

scenario_classification_summary_rows() {
    current_scenario="classification-summary-rows"
    echo "[$current_scenario]"

    # The rendering surface of the counters: SUCCESS CLASSIFIED / FAILURE
    # CLASSIFIED rows under LINES INCLUDED in the run summary, each shown when
    # its outcome was declared or observed, the share of classified lines
    # beside the count and omitted when no line was a success.
    local dir="$TMP_DIR/$current_scenario"
    mkdir -p "$dir"
    local access="$REPO_DIR/tests/fixtures/http-status-families.txt"
    local diag="$REPO_DIR/tests/fixtures/log-level-vocabulary.txt"
    local gc="$REPO_DIR/tests/fixtures/gc-g1-categories.txt"
    local r_access="$dir/access.txt" r_diag="$dir/diag.txt" r_gc="$dir/gc.txt"
    local rc
    rc=0; "$LTL" --disable-progress -ni --terminal-width 120 -bs 1440 -oe -n 1 "$access" 2> "$r_access.stderr" > "$r_access" || rc=$?
    record_run "$r_access" "$rc" 'LINES READ'; check_run "$r_access"
    rc=0; "$LTL" --disable-progress -ni --terminal-width 120 -bs 1440 -oe -n 1 "$diag" 2> "$r_diag.stderr" > "$r_diag" || rc=$?
    record_run "$r_diag" "$rc" 'LINES READ'; check_run "$r_diag"
    rc=0; "$LTL" --disable-progress -ni --terminal-width 120 -bs 1440 -oe -n 1 "$gc" 2> "$r_gc.stderr" > "$r_gc" || rc=$?
    record_run "$r_gc" "$rc" 'LINES READ'; check_run "$r_gc"

    # The classified rows carry their outcome's colour. This scenario asserts
    # the rows' text and shape — the count, the share, the funnel order — so
    # the escapes are stripped here rather than written into every anchored
    # pattern; the colour itself is the contract of
    # tests/validate-classification-percentages.sh.
    perl -i -pe 's/\e\[[0-9;]*m//g' "$r_access" "$r_diag" "$r_gc"

    assert_line "$r_access" \
        pattern     '^  SUCCESS CLASSIFIED +6 \(60%\) *$' \
        asserts     'An access log shows the success count with its share of all classified lines (6 of 10), right-aligned to the table boundary' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows (architect, 2026-08-29): share = count / (successes + failures), three significant digits"

    assert_line "$r_access" \
        pattern     '^  FAILURE CLASSIFIED +4 \(40%\) *$' \
        asserts     'The failure row carries the complementary share' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows: both rows shown when both outcomes are declared"

    assert_command \
        reads       "$r_access" \
        command     "grep -oE 'LINES INCLUDED|SUCCESS CLASSIFIED|FAILURE CLASSIFIED|LINES READ' '$r_access' | tr '\n' ' ' | grep -q '^LINES READ LINES INCLUDED SUCCESS CLASSIFIED FAILURE CLASSIFIED '" \
        label       'tallies read as a funnel: LINES READ, LINES INCLUDED, then the classified rows' \
        asserts     'The two rows partition LINES INCLUDED and appear directly beneath it; LINES READ leads the tallies (#452, architect 2026-08-31)' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows placement"

    assert_line "$r_diag" \
        pattern     '^  FAILURE CLASSIFIED +2 *$' \
        asserts     'A diagnostics log under the failure-only default shows the failure count with no share: with no successes the share would always read 100%' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows: share omitted when no line was a success"

    assert_absent "$r_diag" \
        pattern     '^  SUCCESS CLASSIFIED' \
        asserts     'No SUCCESS CLASSIFIED row when no bound format declares success rules and no line was a success' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows: a row is shown only when its outcome was declared or observed"

    assert_absent "$r_gc" \
        pattern     'CLASSIFIED' \
        asserts     'A declining format (GC) shows neither row' \
        produced_by "$SUMMARY_ROWS_PRODUCER" \
        contract    "$CLASSIFICATION_CONTRACT - summary rows: nothing declared, nothing observed, nothing shown"
}

scenario_variant_connection_server() {
    current_scenario="variant-connection-server"
    echo "[$current_scenario]"
    local log; stage_fixture connection-server.txt cxserver.1.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_variant_selection "$out" connection_server_standard mt10 evidence '0\.93'
    assert_line "$out" pattern '^  filename_evidence: stem=mt10 ext=match date=- index=present$' \
        asserts 'cxserver.1.log decomposes to the Connection Server stem, the declared extension and a rotation index (D45/I4)' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_member_outscores "$out" mt10 mt10ir
}

# Neither member of the connection_server group reads a duration from, or
# masks the number in, "N milliseconds" in the message (#576): a file of such
# lines reports metrics_observed: no, and selection is unchanged. Staged with
# no name evidence so content alone binds each member.
scenario_milliseconds_not_read() {
    current_scenario="milliseconds-not-read"
    echo "[$current_scenario]"
    local log out member slug fixture staged confidence
    for member in mt10ir mt10; do
        if [[ "$member" == mt10ir ]]; then
            slug=integration_runtime_standard; fixture=milliseconds-integration-runtime.txt; staged=milliseconds-ir.txt; confidence='0\.58'
        else
            slug=connection_server_standard; fixture=milliseconds-connection-server.txt; staged=milliseconds-cs.txt; confidence='0\.75'
        fi
        stage_fixture "$fixture" "$staged" || return 0; log="$staged_path"
        out=$(run_format_detection "$log"); check_run "$out"
        assert_variant_selection "$out" "$slug" "$member" evidence "$confidence"
        assert_line "$out" pattern '^  matched_lines: 8$' \
            asserts "Every line of the $slug fixture is recognised" \
            produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
            contract 'features/log-format-registry.md section -V format-detection section-contract'
        assert_line "$out" pattern '^  metrics_observed: no$' \
            asserts "A $slug file whose lines carry \"N milliseconds\" observes no metric: the format reads no duration from the message" \
            produced_by 'emit_format_detection_verbose() in ltl (per-file metrics_observed), fed by the scan sub compile_format_scan_sub() generates for the entry' \
            contract 'features/566-preserve-named-values-in-message.md section #576 acceptance criterion 2'
    done
}

scenario_variant_integration_runtime_named() {
    current_scenario="variant-integration-runtime-named"
    echo "[$current_scenario]"
    local log; stage_fixture integration-runtime.txt IntegrationRuntime-46b44bb3-cd86-44a6-a268-012144ff23af.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_variant_selection "$out" integration_runtime_standard mt10ir evidence '0\.82'
    assert_member_outscores "$out" mt10ir mt10
    assert_line "$out" pattern '^  filename_evidence: stem=mt10ir ext=match date=- index=-$' \
        asserts 'The IntegrationRuntime-<uuid>.log name matches the Integration Runtime stem' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern '^  matched_lines: 124$' \
        asserts 'Every timestamped line of the slice is read under yyyy-dd-MM with no fatal (#385)' \
        produced_by 'compile_format_scan_sub() in ltl (iso_ms_ddmm block)' \
        contract 'features/log-format-registry.md section Drop 1.5 D47/N10'
    assert_absent "$out.notices" pattern '^(format-producer-undecided|date-cannot-exist|du-not-applied|classification-rules-changed) ' \
        asserts 'No diagnostic: the layout is right and the decision was made by evidence' \
        produced_by 'format_probe_signal() / format_variant_ambiguity_note() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D52/I6'
}

scenario_variant_integration_runtime_unnamed() {
    current_scenario="variant-integration-runtime-unnamed"
    echo "[$current_scenario]"
    local log; stage_fixture integration-runtime.txt app.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_variant_selection "$out" integration_runtime_standard mt10ir evidence '0\.78'
    assert_line "$out" pattern '^  filename_evidence: stem=- ext=- date=- index=-$' \
        asserts 'app.log carries no name evidence for any entry' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_member_outscores "$out" mt10ir mt10
}

# The day/month order a file is read in (acceptance criteria 1 to 4 of the
# #704 record): each scenario generates Connection Server lines staged as
# app.log. `-bs 1440 -oe`: detection assertions only. The files are about
# 46 KB, so a line past the 150th and before the 420th sits outside every
# sampled part.
DATE_ORDER_CONTRACT='features/log-format-registry.md section "#704: the day/month order accumulates evidence", D72'
assert_date_order() {
    local out="$1" criterion="$2" selected="$3" flips="$4" impossible="$5" why="$6"
    assert_line "$out" pattern "^  selected: $selected\$" \
        asserts "$why: the file ends read by $selected" \
        produced_by 'format_probe_signal() in ltl (the day/month bucket)' \
        contract "$DATE_ORDER_CONTRACT; acceptance criterion $criterion"
    assert_line "$out" pattern "^  flips: $flips\$" \
        asserts "$why: the order switches $flips time(s)" \
        produced_by 'format_probe_signal() in ltl (the day/month bucket)' \
        contract "$DATE_ORDER_CONTRACT; acceptance criterion $criterion"
    assert_line "$out" pattern "^  impossible_date_lines: $impossible\$" \
        asserts "$why: the lines valid only in the order not being read, below the threshold, are left out and counted (D71)" \
        produced_by 'the impossible-date branch format_timestamp_src() emits; emit_format_detection_verbose() in ltl' \
        contract "$DATE_ORDER_CONTRACT; acceptance criterion $criterion"
}

scenario_date_order_one_sampled_line() {
    current_scenario="date-order-one-sampled-line"
    echo "[$current_scenario]"
    local log; log=$(generate_connection_server_runs 2024-13-05@9x1 2024-04-05@10x300)
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_date_order "$out" 1 mt10 0 1 'One sampled line valid only day first, every other line valid either way'
    assert_line "$out.notices" pattern '^date-cannot-exist \| connection_server_standard \| 1 of 301 lines of this format were not matched because their date cannot exist under its date layout \| ' \
        asserts 'The left-out line is reported in the run'"'"'s impossible-date note, which names the other order'"'"'s -lf' \
        produced_by 'the impossible-date note in ltl (timestamp_impossible_lines)' \
        contract "$DATE_ORDER_CONTRACT; acceptance criterion 1; features/611-timestamp-acceptance.md C4"
}

scenario_date_order_one_read_line() {
    current_scenario="date-order-one-read-line"
    echo "[$current_scenario]"
    local log; log=$(generate_connection_server_runs 2024-04-05@9x220 2024-25-04@10x1 2024-04-05@11x620)
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_date_order "$out" 2 mt10 0 1 'One unsampled line valid only day first'
}

scenario_date_order_enough_lines() {
    current_scenario="date-order-enough-lines"
    echo "[$current_scenario]"
    local log; log=$(generate_connection_server_runs 2024-04-05@9x200 2024-25-04@10x40 2024-04-05@11x600)
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_date_order "$out" 3 mt10ir 1 '([1-9]|[1-3][0-9])' '40 consecutive unsampled lines valid only day first'
}

scenario_date_order_moves_back() {
    current_scenario="date-order-moves-back"
    echo "[$current_scenario]"
    local log; log=$(generate_connection_server_runs 2024-04-05@9x200 2024-25-04@10x40 2024-04-20@11x40 2024-04-05@12x600)
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_date_order "$out" 4 mt10 2 '([1-9]|[1-7][0-9])' '40 unsampled lines valid only day first, then 40 valid only month first'
}

scenario_unit_tomcat_named() {
    current_scenario="unit-tomcat-named"
    echo "[$current_scenario]"
    local log; stage_fixture tomcat-access.txt localhost_access_log.2025-05-05.txt || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  format: access_common_duration$' \
        asserts 'The common-plus-duration shape is one format whatever unit the producer writes: a Tomcat-named file binds it (#444 D3 as revised)' \
        produced_by 'read_and_process_logs() in ltl (first-match block)' \
        contract 'features/444-access-log-format-family-and-user-surface.md D3 (revised 2026-09-04: no unit variant)'
    assert_line "$out" pattern '^  filename_evidence: stem=mt3ts ext=match date=present index=-$' \
        asserts 'The Tomcat name decomposes to stem, .txt and a date (the thread-session entry declares the same stem and precedes the common-duration entry)' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_absent "$out.notices" pattern '^(format-producer-undecided|date-cannot-exist|du-not-applied|classification-rules-changed) ' \
        asserts 'A shape outside any variant group raises no ambiguity note' \
        produced_by 'format_variant_ambiguity_note() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 I6'
}

scenario_unit_httpd_named() {
    current_scenario="unit-httpd-named"
    echo "[$current_scenario]"
    local log; stage_fixture httpd-access.txt access.log-20260609 || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  format: access_common_duration$' \
        asserts 'An httpd-named file binds the same format: nothing on the line or in the registry distinguishes the microsecond producer' \
        produced_by 'read_and_process_logs() in ltl (first-match block)' \
        contract 'features/444-access-log-format-family-and-user-surface.md D3 (revised 2026-09-04)'
    assert_line "$out" pattern '^  filename_evidence: stem=- ext=- date=- index=-$' \
        asserts 'No entry declares the httpd name any more, so the name carries no evidence' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_absent "$out.notices" pattern '^(format-producer-undecided|date-cannot-exist|du-not-applied|classification-rules-changed) ' \
        asserts 'No variant group, no note; the unit is the -du mechanism'"'"'s business' \
        produced_by 'format_variant_ambiguity_note() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 I6'
    # -du us is the way to read the microsecond producer: the resolved unit
    # follows the override, and the section reports it.
    local out_du; out_du=$(run_format_detection "$log" -du us); check_run "$out_du"
    assert_line "$out_du" pattern '^duration_unit_override: us$' \
        asserts 'When -du us is given, the format-detection section reports the override' \
        produced_by 'emit_format_detection_verbose() in ltl (run-level duration_unit_override field)' \
        contract 'features/524-bucket-size-unit.md D1 (one converter every unit surface reads); features/444-access-log-format-family-and-user-surface.md D3 (revised)'
}

scenario_variant_thingworx_rolled() {
    current_scenario="variant-thingworx-rolled"
    echo "[$current_scenario]"
    local log; stage_fixture thingworx-application-log.txt ApplicationLog.2025-05-06.0.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=mt1std ext=match date=match index=present$' \
        asserts 'A logback-rolled ThingWorx name decomposes to stem, date, index and extension, and the filename date agrees with the first content timestamp (D52 probe c)' \
        produced_by 'format_filename_evidence() / format_sample_probes() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D45/D52'
    assert_line "$out" pattern '^  format: thingworx_standard$' \
        asserts 'A format outside any variant group is unaffected by selection' \
        produced_by 'read_and_process_logs() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract'
}

# Windchill method-server fixture: 21 log4j records and 30 continuation
# lines (tab-indented frames, `Nested exception is:` / `Caused by:`,
# property-dump and blank lines). `-bs 1440 -oe`: detection assertions
# only; the fixture spans one day.
assert_windchill_fixture_detection() {
    local out="$1"
    assert_line "$out" pattern '^  format: windchill_method_server$' \
        asserts 'The log4j method-server layout binds the windchill_method_server format' \
        produced_by 'read_and_process_logs() in ltl (first-match block); registry entry mt17 in format_registry_specs()' \
        contract 'features/396-windchill-method-server-log4j-format.md section Format contract; %match_type_to_slug in ltl'
    assert_line "$out" pattern '^  match_type: 17$' \
        asserts 'windchill_method_server binds to internal match_type 17' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract'
    assert_line "$out" pattern '^  matched_lines: 21$' \
        asserts 'Every timestamped record of the fixture matches, including the nested-bracket thread name and the empty NDC (user) slot' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract 'features/396-windchill-method-server-log4j-format.md section Format contract (thread and user slots)'
    assert_line "$out" pattern '^  unmatched_lines: 30$' \
        asserts 'Continuation lines (stack-trace frames, Nested exception is:, Caused by:, property dumps, blank lines) carry no timestamp and match no entry' \
        produced_by 'read_and_process_logs() in ltl (no-match branch)' \
        contract 'features/396-windchill-method-server-log4j-format.md section Format contract (continuation lines)'
}

scenario_windchill_method_server_named() {
    current_scenario="windchill-method-server-named"
    echo "[$current_scenario]"
    local log; stage_fixture windchill-method-server.txt BackgroundMethodServerESI-2507180624-9559-log4j.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_windchill_fixture_detection "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=mt17 ext=match date=- index=-$' \
        asserts 'A producer-true method-server name (service stem, start-time and pid tokens, -log4j, .log) decomposes to the mt17 stem and a matching extension; an unrolled file carries no date or index' \
        produced_by 'format_filename_evidence() / compile_format_filename_matcher() in ltl' \
        contract 'features/396-windchill-method-server-log4j-format.md section Filename evidence (D54/D55)'
    assert_line "$out" pattern '^  formats: windchill_method_server$' \
        asserts 'The file reports exactly one format in its bracket' \
        produced_by 'read_and_process_logs() in ltl (N7 snapshot); emit_format_detection_evidence_verbose()' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
}

scenario_windchill_method_server_rolled() {
    current_scenario="windchill-method-server-rolled"
    echo "[$current_scenario]"
    local log; stage_fixture windchill-method-server.txt MethodServer-2507180627-9144-log4j.log.2025-07-18_3 || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_windchill_fixture_detection "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=mt17 ext=match date=match index=present$' \
        asserts 'A log4j daily-rolled name (.YYYY-MM-DD_N after the extension) decomposes through the date_n index form, and the roll date agrees with the first content timestamp (D52 probe c)' \
        produced_by 'format_filename_decompose() / format_sample_probes() in ltl (date_n in %format_filename_index_re)' \
        contract 'features/396-windchill-method-server-log4j-format.md section Filename evidence (D55)'
}

scenario_windchill_method_server_bare() {
    current_scenario="windchill-method-server-bare"
    echo "[$current_scenario]"
    local log; stage_fixture windchill-method-server.txt MethodServer.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_windchill_fixture_detection "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=mt17 ext=match date=- index=-$' \
        asserts 'A bare service name (no start-time/pid/-log4j tail) still earns mt16 stem evidence and a matching extension: the stem alone matches, the producer tail is optional' \
        produced_by 'format_filename_evidence() / compile_format_filename_matcher() in ltl' \
        contract 'features/396-windchill-method-server-log4j-format.md section Filename evidence (D57, architect-locked 2026-08-23)'
}

scenario_windchill_method_server_renamed() {
    current_scenario="windchill-method-server-renamed"
    echo "[$current_scenario]"
    local log; stage_fixture windchill-method-server.txt app.txt || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_windchill_fixture_detection "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=- ext=- date=- index=-$' \
        asserts 'A renamed file yields no filename evidence; recognition is decided by content alone' \
        produced_by 'format_filename_evidence() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D44/D45 (a missing name signal withholds, never contradicts)'
}

# Method-server lines whose logger is written `class <name>`, with a user and
# with the user slot empty, beside lines in the usual shape
# (features/682-method-server-class-logger.md D1, AC3): every line is read,
# none is left unmatched, and the four ERROR lines are the run's failures
# under the default rule. -V filter-summary adds lines_read.
scenario_windchill_method_server_class_logger() {
    current_scenario="windchill-method-server-class-logger"
    echo "[$current_scenario]"
    local log; stage_fixture windchill-method-server-class-logger.txt MethodServer-2608240000-1000-log4j.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -V filter-summary); check_run "$out"
    local contract='features/682-method-server-class-logger.md D1, AC3'
    assert_line "$out" pattern '^  format: windchill_method_server$' \
        asserts 'A file holding class-written loggers binds the method-server format' \
        produced_by 'read_and_process_logs() in ltl; registry entry mt17 in format_registry_specs()' \
        contract "$contract"
    assert_line "$out" pattern '^lines_read: 6$' \
        asserts 'All six lines are read' \
        produced_by 'emit_filter_summary_verbose() in ltl' \
        contract "$contract"
    assert_line "$out" pattern '^  matched_lines: 6$' \
        asserts 'The three lines whose logger is written class <name>, one of them with no user, match the format like the other three' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract "$contract"
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'No line of the file is left unmatched' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unmatched_lines field)' \
        contract "$contract"
    assert_line "$out" pattern '^lines_included: 6$' \
        asserts 'All six lines are included' \
        produced_by 'emit_filter_summary_verbose() in ltl' \
        contract "$contract"
    assert_line "$out" pattern '^failures: 4$' \
        asserts 'The four ERROR lines, three of them written with class, are counted under their level: the default rule classifies each ERROR line as a failure' \
        produced_by 'emit_format_detection_verbose() in ltl (classification sub-section, failures)' \
        contract "$contract; the default failure rule in format_classification_resolve()"
}

# Connection Server and Integration Runtime lines whose logger is written
# `class <name>`, beside lines in the usual shape (features/771-cxs-ir-class-
# logger.md AC3, AC4; the logger is the class name, #682 D1). Each fixture
# opens with a class line, carries two ERROR class lines and one INFO class
# line with the level padded to two spaces, and two plain lines. Every line is
# read by the file's own format: none is taken by thingworx_rac_client (whose
# pattern reads the thread bracket as a level) and dropped at the category
# gate, and the file binds its own format, not the one that took line 1.
# -V filter-summary adds lines_read and excluded_other.
assert_class_logger_scenario() {
    local fixture="$1" staged_as="$2" slug="$3" mt="$4" contract="$5"
    local log; stage_fixture "$fixture" "$staged_as" || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -V filter-summary); check_run "$out"
    assert_line "$out" pattern "^  format: $slug\$" \
        asserts "A file whose first line has a logger written class <name> binds $slug, the format of its layout" \
        produced_by "read_and_process_logs() in ltl; registry entry $mt in format_registry_specs()" \
        contract "$contract"
    assert_line "$out" pattern "^  formats: $slug\$" \
        asserts "Every line of the file is read by $slug; no line is taken by another format" \
        produced_by 'read_and_process_logs() in ltl (per-file formats)' \
        contract "$contract"
    assert_line "$out" pattern '^lines_read: 5$' \
        asserts 'All five lines are read' \
        produced_by 'emit_filter_summary_verbose() in ltl' \
        contract "$contract"
    assert_line "$out" pattern '^  matched_lines: 5$' \
        asserts 'The three lines whose logger is written class <name> match like the other two' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract "$contract"
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'No line of the file is left unmatched' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unmatched_lines field)' \
        contract "$contract"
    assert_line "$out" pattern '^excluded_other: 0$' \
        asserts 'No line is dropped at the category gate: a class line no longer yields its thread name as a level' \
        produced_by 'emit_filter_summary_verbose() in ltl (the category gate in read_and_process_logs())' \
        contract "$contract"
    assert_line "$out" pattern '^lines_included: 5$' \
        asserts 'All five lines are included' \
        produced_by 'emit_filter_summary_verbose() in ltl' \
        contract "$contract"
    assert_line "$out" pattern '^failures: 2$' \
        asserts 'The two ERROR lines, both written with class, are counted under their level: the default rule classifies each ERROR line as a failure' \
        produced_by 'emit_format_detection_verbose() in ltl (classification sub-section, failures)' \
        contract "$contract; the default failure rule in format_classification_resolve()"
}

scenario_connection_server_class_logger() {
    current_scenario="connection-server-class-logger"
    echo "[$current_scenario]"
    assert_class_logger_scenario connection-server-class-logger.txt cxserver.1-99.log \
        connection_server_standard mt10 'features/771-cxs-ir-class-logger.md AC3; #682 D1'
}

scenario_integration_runtime_class_logger() {
    current_scenario="integration-runtime-class-logger"
    echo "[$current_scenario]"
    assert_class_logger_scenario integration-runtime-class-logger.txt IntegrationRuntime-00000000-0000-0000-0000-000000000000.log \
        integration_runtime_standard mt10ir 'features/771-cxs-ir-class-logger.md AC4; #682 D1'
}

scenario_variant_mixed_legend() {
    current_scenario="variant-mixed-legend"
    echo "[$current_scenario]"
    local log; stage_fixture mixed.txt mixed.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  formats: connection_server_standard,access_common_duration$' \
        asserts 'Every format found in the file is listed, first-bound first' \
        produced_by 'read_and_process_logs() in ltl (per-file formats, N7)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern '^legend: 1=connection_server_standard,2=access_common_duration$' \
        asserts 'The legend numbers formats in first-detection order across the run (I8)' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    local render="$TMP_DIR/$current_scenario/render.out"
    local rc=0
    "$LTL" --disable-progress -ni --terminal-width 160 -bs 1440 -oe "$log" > "$render" 2> "$render.stderr" || rc=$?
    record_run "$render" "$rc"; check_run "$render"
    assert_command label "console bracket [1,2] after the file name" \
        reads "$render" \
        command "perl -pe 's/\\e\\[[0-9;]*[a-zA-Z]//g' '$render' | grep -q 'mixed.log  *\\[1,2\\]'" \
        asserts 'The summary file list carries the formats found as legend numbers in brackets (D50)' \
        produced_by 'print_summary_table() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D50'
    assert_command label "console legend title" \
        reads "$render" \
        command "perl -pe 's/\\e\\[[0-9;]*[a-zA-Z]//g' '$render' | grep -q '  Log Formats *\$'" \
        asserts 'The legend is introduced by a "Log Formats" title, rendered like the file-list heading (D50)' \
        produced_by 'print_summary_table() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D50'
    assert_command label "console legend line" \
        reads "$render" \
        command "perl -pe 's/\\e\\[[0-9;]*[a-zA-Z]//g' '$render' | grep -q '  1 connection_server_standard  2 access_common_duration *\$'" \
        asserts 'One legend line below the title names the numbered formats (D50)' \
        produced_by 'print_summary_table() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D50'
}

# Windchill Workgroup Manager client log (issue #395). The fixture is a
# scrubbed uwgm_client.log.1 slice: the self-describing header block plus
# data lines covering every msgtype letter, #-qualified areas and a
# bracketed message (the mt2 cross-shadow case). `-bs 1440 -oe -n 1 -osum`
# via run_format_detection: every assertion reads -V format-detection or
# the benchmark-data line counts; the 8-second span never reads a bucket.
scenario_windchill_workgroup_manager() {
    current_scenario="wgm-client"
    echo "[$current_scenario]"
    local log; stage_fixture wgm-client.txt uwgm_client.log.1 || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -V benchmark-data); check_run "$out"
    assert_line "$out" pattern '^  format: windchill_workgroup_manager$' \
        asserts 'A WGM client log binds the windchill_workgroup_manager format' \
        produced_by 'read_and_process_logs() in ltl (first-match block); emitted by emit_format_detection_verbose()' \
        contract '%match_type_to_slug in ltl GLOBALS - slug names are locked; renames are breaking under HARNESS-DESIGN.md section Stability contract'
    assert_line "$out" pattern '^  match_type: 16$' \
        asserts 'Slug windchill_workgroup_manager binds to internal match_type 16' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file match_type field)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract - match_type integers are diagnostic; the slug is the user-facing contract'
    assert_line "$out" pattern '^  matched_lines: 44$' \
        asserts 'Every line of the fixture - header block and data lines alike - matches the mt16 pattern (no fallthroughs)' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract 'features/395-wgm-client-log-format.md section Format contract; the fixture and this count change in the same commit'
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'No WGM line falls through the scan' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unmatched_lines field)' \
        contract 'features/395-wgm-client-log-format.md section Format contract'
    assert_line "$out" pattern $'^lines_included\t44$' \
        asserts 'Every matched line survives the category-vocabulary gate: the level map declared on the entry (the level_map transform) maps each msgtype letter to a member of @log_levels (a raw letter would be dropped silently)' \
        produced_by 'level_map transform in %format_transform_code over the level_map declared on the entry, spliced by format_entry_block_src(); the gate and $total_lines_included in read_and_process_logs(); emitted by the benchmark-data section' \
        contract 'features/395-wgm-client-log-format.md section D54 (msgtype mapping); @log_levels in ltl GLOBALS'
    assert_line "$out" pattern '^  filename_evidence: stem=mt16 ext=match date=- index=present$' \
        asserts 'uwgm_client.log.1 decomposes as stem uwgm_client + .log + rotation index (placement after; no date declared)' \
        produced_by 'format_filename_decompose() in ltl; emitted by emit_format_detection_evidence_verbose()' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions); features/395-wgm-client-log-format.md section D55 (filename family)'
    assert_line "$out" pattern '^  sample_whole_file: yes$' \
        asserts 'A file no larger than sample_parts x sample_bytes_per_part is read once, whole, as a single part' \
        produced_by 'sample_file_for_detection() in ltl; emitted by emit_format_detection_sample_verbose()' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'
    assert_line "$out" pattern '^  sample_formats: mt16=44$' \
        asserts 'The evidence sample recognises every fixture line as mt16 in static cascade order - no earlier entry (mt1std, connection_server) accepts the WGM shape' \
        produced_by 'sample_file_for_detection() in ltl (direct pattern recognition, static cascade order)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'
    assert_line "$out" pattern '^final_order: mt16,' \
        asserts 'After the run mt16 (no pinned ancestors) leads the MTF scan order' \
        produced_by 'format_registry_promote() in ltl; emitted by emit_format_detection_verbose()' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (D26 pinned-closure MTF)'
}

# A WGM client written by a client configured with `use_local_time YES`
# (issue #512): the zone is a numeric offset with a non-zero-padded hour
# (`+2:00`, `+0:00`) instead of `Z`. The whole file must bind mt16 by shape;
# the regression this guards is a zone-anchored pattern that matches nothing
# here, leaving the file to thingworx_rac_client, whose bracketed-token tail
# accepts the minority of lines that carry one.
scenario_wgm_client_localtime() {
    current_scenario="wgm-client-localtime"
    echo "[$current_scenario]"
    local log; stage_fixture wgm-client-localtime.txt uwgm.log.1 || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -V benchmark-data); check_run "$out"
    assert_line "$out" pattern '^  format: windchill_workgroup_manager$' \
        asserts 'A WGM client log whose timestamps carry a numeric zone offset binds windchill_workgroup_manager, not the bracketed-token format that would otherwise accept a minority of its lines' \
        produced_by 'read_and_process_logs() in ltl (first-match block); emitted by emit_format_detection_verbose()' \
        contract 'features/395-wgm-client-log-format.md section Zone forms (#512)'
    assert_absent "$out" pattern '^  format: thingworx_rac_client$' \
        asserts 'No WGM file binds thingworx_rac_client: mt16 is a pinned ancestor of mt2, and the zone form must not decide which of the two claims the file' \
        produced_by 'derive_format_constraints() and format_registry_promote() in ltl; emitted by emit_format_detection_verbose()' \
        contract 'features/395-wgm-client-log-format.md section Scan-order constraint'
    assert_line "$out" pattern '^  matched_lines: 35$' \
        asserts 'Every line of the local-offset fixture matches the mt16 pattern - both the +0:00 and +2:00 offset forms, header block, data lines and the bracket-bearing line that the thingworx_rac_client tail would otherwise accept' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file matched_lines field)' \
        contract 'features/395-wgm-client-log-format.md section Zone forms (#512); the fixture and this count change in the same commit'
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'No local-offset WGM line falls through the scan' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unmatched_lines field)' \
        contract 'features/395-wgm-client-log-format.md section Zone forms (#512)'
    assert_line "$out" pattern $'^lines_included\t35$' \
        asserts 'Every matched local-offset line survives the category-vocabulary gate through the level map declared on the entry' \
        produced_by 'level_map transform in %format_transform_code over the level_map declared on the entry; the gate and $total_lines_included in read_and_process_logs(); emitted by the benchmark-data section' \
        contract 'features/395-wgm-client-log-format.md section D54 (msgtype mapping); @log_levels in ltl GLOBALS'
    assert_line "$out" pattern '^  sample_formats: mt16=35$' \
        asserts 'The evidence sample recognises every local-offset line as mt16 in static cascade order - no earlier entry accepts the shape' \
        produced_by 'sample_file_for_detection() in ltl (direct pattern recognition, static cascade order)' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys, umbrella D53)'
}

# The three WGM filenames share one entry (a group of one, D55): each stem
# decomposes to mt16, `uwgm` is not consumed as a prefix of `uwgm_client`,
# and a renamed file still binds by shape with the stem signal withheld.
scenario_wgm_filename_family() {
    current_scenario="wgm-filename-family"
    echo "[$current_scenario]"
    local name log out
    for name in genlwsc.log.1 uwgm.log.1; do
        stage_fixture wgm-client.txt "$name" || return 0; log="$staged_path"
        out=$(run_format_detection "$log"); check_run "$out"
        assert_line "$out" pattern '^  filename_evidence: stem=mt16 ext=match date=- index=present$' \
            asserts "$name decomposes to the windchill_workgroup_manager entry's stem, extension and rotation index" \
            produced_by 'format_filename_decompose() in ltl; emitted by emit_format_detection_evidence_verbose()' \
            contract 'features/395-wgm-client-log-format.md section D55 (filename family)'
        assert_line "$out" pattern '^  format: windchill_workgroup_manager$' \
            asserts "$name binds the windchill_workgroup_manager format" \
            produced_by 'read_and_process_logs() in ltl (first-match block)' \
            contract 'features/log-format-registry.md section -V format-detection section-contract'
    done
    stage_fixture wgm-client.txt renamed.txt || return 0; log="$staged_path"
    out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  filename_evidence: stem=- ext=- date=- index=-$' \
        asserts 'A renamed WGM file matches no declared stem: the name signal is withheld, never contradicting (D45)' \
        produced_by 'format_filename_decompose() in ltl; emitted by emit_format_detection_evidence_verbose()' \
        contract 'features/log-format-registry.md section Drop 1.5 D45'
    assert_line "$out" pattern '^  format: windchill_workgroup_manager$' \
        asserts 'A group of one binds by line shape alone; filename evidence only reports' \
        produced_by 'read_and_process_logs() in ltl (first-match block)' \
        contract 'features/395-wgm-client-log-format.md section D55 (filename family)'
}

scenario_impossible_date() {
    current_scenario="impossible-date"
    echo "[$current_scenario]"
    local fx="$REPO_DIR/tests/fixtures"
    local f name expect out
    for f in application:2 access:1 connector:1; do
        name=${f%%:*}; expect=${f#*:}
        out=$(run_format_detection "$fx/impossible-date-$name.txt"); check_run "$out"
        assert_line "$out" pattern "^  impossible_date_lines: $expect\$" \
            asserts "The file counts its own lines not matched because their date cannot exist ($expect in impossible-date-$name.txt)" \
            produced_by 'the impossible-date branch format_timestamp_src() emits; emit_format_detection_verbose() in ltl' \
            contract 'features/611-timestamp-acceptance.md C4, AC1, AC2'
    done
}

scenario_format_pin() {
    current_scenario="format-pin"
    echo "[$current_scenario]"
    local log; stage_fixture integration-runtime.txt IntegrationRuntime-46b44bb3-cd86-44a6-a268-012144ff23af.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -lf connection_server_standard); check_run "$out"
    assert_line "$out" pattern '^format_pin: connection_server_standard$' \
        asserts 'The run-level pin is reported' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern '^  format: connection_server_standard$' \
        asserts 'The pin outranks stem evidence and the probes (D49): the file reads as the pinned format' \
        produced_by 'apply_format_pin() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D49/N9'
    assert_line "$out" pattern '^  selection_basis: pin$' \
        asserts 'Selection basis is pin under -lf' \
        produced_by 'emit_format_detection_evidence_verbose() in ltl' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern '^entries: 1$' \
        asserts 'The scan is restricted to the entries carrying the pinned name' \
        produced_by 'apply_format_pin() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 N9'
    assert_line "$out" pattern '^  impossible_date_lines: 86$' \
        asserts 'Under the pin to the other date layout, the 86 records whose day token exceeds 12 have a month out of range: each is not matched and counted, and the run continues' \
        produced_by 'the impossible-date branch format_timestamp_src() emits; emit_format_detection_verbose() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D52 as amended 2026-09-30; features/611-timestamp-acceptance.md C3, C4, AC3'
    assert_line "$out" pattern '^  matched_lines: 38$' \
        asserts 'Only the 38 records whose date exists under the pinned layout are matched; no record is kept at the previous line time' \
        produced_by 'read_and_process_logs() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 D52 as amended 2026-09-30; features/611-timestamp-acceptance.md AC3'
    assert_line "$out.notices" pattern "^date-cannot-exist \\| connection_server_standard \\| 86 of 124 lines of this format were not matched because their date cannot exist under its date layout \\| - \\| if the day and month are read the wrong way round, use -lf integration_runtime_standard\$" \
        asserts 'The run is told once, with the count and the other member of the date-layout group to pin, never per file or per line' \
        produced_by 'defer_timestamp_impossible_notes() in ltl' \
        contract 'features/611-timestamp-acceptance.md C5, AC3'
    local out2; out2=$(run_format_detection "$log" -lf thingworx_standard); check_run "$out2"
    assert_line "$out2" pattern '^entries: 2$' \
        asserts 'A name carried by two registry entries pins both (N9)' \
        produced_by 'apply_format_pin() in ltl' \
        contract 'features/log-format-registry.md section Drop 1.5 N9'
    local err="$TMP_DIR/$current_scenario/unknown.stderr"
    if "$LTL" --disable-progress -ni -bs 1440 -oe -lf nonsense "$log" > /dev/null 2> "$err"; then
        echo "  FAIL  $current_scenario :: -lf nonsense exited 0"; fail=$((fail + 1)); failures+=("$current_scenario :: -lf nonsense exited 0")
    else
        assert_line "$err" pattern '^Error: Unknown log format .nonsense. for -lf\. Known formats: .*access_common_duration.*connection_server_standard.*integration_runtime_standard' \
            asserts 'An unknown pin name is a usage error listing the known format names (D49)' \
            produced_by 'apply_format_pin() in ltl' \
            contract 'features/log-format-registry.md section Drop 1.5 D49'
        local jk_slug
        for jk_slug in apache_mod_jk apache_mod_jk_microseconds apache_mod_jk_seconds apache_mod_jk_no_request_id \
                       apache_mod_jk_microseconds_no_request_id apache_mod_jk_seconds_no_request_id; do
            assert_line "$err" pattern "^Error: Unknown log format .nonsense. for -lf\\. Known formats: (.*, )?$jk_slug(,|\$)" \
                asserts "The known-format list a mistyped -lf is answered with names the connector shape $jk_slug" \
                produced_by 'apply_format_pin() in ltl' \
                contract 'features/655-apache-mod-jk-connector-format.md AC8 (C1)'
        done
    fi

    # A connector shape is pinned by its name like any scanned entry.
    local jk; stage_fixture apache-mod-jk.txt mod_jk.log || return 0; jk="$staged_path"
    local out3; out3=$(run_format_detection "$jk" -lf apache_mod_jk); check_run "$out3"
    assert_line "$out3" pattern '^format_pin: apache_mod_jk$' \
        asserts 'The run-level pin names the connector entry' \
        produced_by 'emit_format_detection_verbose() in ltl' \
        contract 'features/655-apache-mod-jk-connector-format.md AC8 (C1)'
    assert_line "$out3" pattern '^entries: 1$' \
        asserts 'Pinning the connector name seats exactly its one entry: the other connector shapes carry other names' \
        produced_by 'apply_format_pin() in ltl' \
        contract 'features/655-apache-mod-jk-connector-format.md AC8 (C1); features/log-format-registry.md section Drop 1.5 N9'
    assert_line "$out3" pattern '^  format: apache_mod_jk$' \
        asserts 'The pinned entry binds the connector fixture' \
        produced_by 'apply_format_pin() in ltl' \
        contract 'features/655-apache-mod-jk-connector-format.md AC8 (C1)'
    assert_line "$out3" pattern '^  unmatched_lines: 0$' \
        asserts 'Under the pin every connector line still matches' \
        produced_by 'per-file match counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract 'features/655-apache-mod-jk-connector-format.md AC8 (C1)'

    # The tag-less G1 entries are pinnable by their own names, and the tagged
    # name does not read a time-only file.
    local gc; stage_fixture gc-time-jdk17.txt gc.log || return 0; gc="$staged_path"
    local out4; out4=$(run_format_detection "$gc" -lf java_gc_g1_time); check_run "$out4"
    assert_line "$out4" pattern '^  format: java_gc_g1_time$' \
        asserts 'Pinning the time-only G1 entry by its own name reads the file as that format' \
        produced_by 'apply_format_pin() in ltl' \
        contract "features/656-gc-log-tagless-decorations.md C1, D4"
    assert_line "$out4" pattern '^  selection_basis: pin$' \
        asserts 'Selection basis is pin under -lf java_gc_g1_time' \
        produced_by 'emit_format_detection_evidence_verbose() in ltl' \
        contract "features/656-gc-log-tagless-decorations.md D4"
    local out5; out5=$(run_format_detection "$gc" -lf java_gc_g1); check_run "$out5"
    assert_line "$out5" pattern '^  matched_lines: 0$' \
        asserts 'The tagged G1 name, pinned on a time-only file, matches nothing: the decorations are distinct formats' \
        produced_by 'apply_format_pin() in ltl; the java_gc_g1 pattern in format_registry_specs()' \
        contract "features/656-gc-log-tagless-decorations.md D1, D4"
    local err2="$TMP_DIR/$current_scenario/gc-typo.stderr"
    if "$LTL" --disable-progress -ni -bs 1440 -oe -lf java_gc_g1_tim "$gc" > /dev/null 2> "$err2"; then
        echo "  FAIL  $current_scenario :: -lf java_gc_g1_tim exited 0"; fail=$((fail + 1)); failures+=("$current_scenario :: -lf java_gc_g1_tim exited 0")
    else
        assert_no_runtime_warnings "$err2" "$current_scenario -lf typo"
        assert_line "$err2" pattern '^Error: Unknown log format .java_gc_g1_tim. for -lf\. Known formats: .*java_gc_g1, java_gc_g1_time, java_gc_g1_time_level, java_gc_g1_time_pid, java_gc_g1_time_uptime, ' \
            asserts 'A mistyped pin lists every G1 format name among the known formats' \
            produced_by 'apply_format_pin() in ltl' \
            contract "features/656-gc-log-tagless-decorations.md D4"
    fi
}

# The per-file record of the levels the category gate rejected in that file.
# Two files in one run: one carrying a token outside the vocabulary and one
# carrying none, so both forms of the key are read from the same capture. A key
# only ever seen populated cannot tell an absent key from an empty one, which is
# what the '-' form exists to distinguish.
scenario_unregistered_levels_per_file() {
    current_scenario="unregistered-levels-per-file"
    echo "[$current_scenario]"

    local dropped="$REPO_DIR/tests/fixtures/log-level-outside-vocabulary.txt"
    local clean="$REPO_DIR/tests/fixtures/log-level-vocabulary.txt"
    for f in "$dropped" "$clean"; do
        if [[ ! -f "$f" ]]; then
            echo "  FAIL  $current_scenario :: fixture missing: $f" >&2
            fail=$((fail + 1)); failures+=("$current_scenario :: fixture missing"); return
        fi
    done

    local outfile="$TMP_DIR/unregistered-levels.out"
    set +e
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 -osum -V format-detection \
        "$dropped" "$clean" > "$outfile" 2>"$outfile.stderr"
    local ec=$?
    set -e
    if [[ "$ec" -ne 0 ]]; then
        echo "  FAIL  $current_scenario :: ltl exited $ec" >&2
        sed 's/^/    /' "$outfile.stderr" >&2
        fail=$((fail + 1)); failures+=("$current_scenario :: ltl non-zero exit"); return
    fi
    check_run "$outfile"

    assert_line "$outfile" \
        pattern     '^  unregistered_levels: NOTAREALLEVEL=1$' \
        asserts     'A file whose level slot held a token the vocabulary does not carry records that token and the number of lines that carried it, so a harness reads a deterministic key rather than notice prose. The fixture carries one such line, so the key names the token at a count of 1.' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unregistered_levels field, fed by the collection on the reject branch of the category gate in read_and_process_logs())' \
        contract    'features/log-format-registry.md § `-V format-detection` section-contract (per-file unregistered_levels key) and features/476-per-format-log-level-declarations.md § D7 (a new -V key under format-detection; excluded_other is untouched)'

    assert_line "$outfile" \
        pattern     '^  unregistered_levels: -$' \
        asserts     'A file that lost nothing at the category gate reports the literal dash rather than omitting the key, so a harness asserting the key per file can tell "none observed" from "the key is gone". The second fixture of this run carries only levels the vocabulary holds.' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file unregistered_levels field, the empty form)' \
        contract    'features/log-format-registry.md § `-V format-detection` section-contract (the literal - when the file produced none; the key is always emitted) and tests/HARNESS-DESIGN.md § Harnesses must fail on missing anchors'
}

# ---------- Apache mod_jk connector shapes ---------------------------------
# features/655-apache-mod-jk-connector-format.md: the connector's logging code
# writes one line shape per stamp fraction (milliseconds, none, microseconds)
# and request-id bracket (present from release 1.2.48, absent before), and each
# is its own entry (D1). apache-mod-jk.txt is the held shape, scrubbed from
# connector logs; the five other fixtures are the same lines rewritten into
# the other shapes (synthetic, marked so in manifest.tsv). Every scenario reads
# the -V format-detection section, so the run takes -bs 1440 -oe -n 1 -osum
# (run_format_detection): the fixtures span twelve days and no assertion reads
# a bucket.
CONNECTOR_CONTRACT='features/655-apache-mod-jk-connector-format.md'

# One connector shape's fixture, staged under the connector's own file name,
# binds its own entry with every line matched and nothing dropped.
assert_connector_shape() {
    local fixture="$1" format="$2" entry="$3" lines="$4"
    local log; stage_fixture "$fixture" mod_jk.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern "^  format: $format\$" \
        asserts "A connector log written in the $format shape binds the entry of that name by its content" \
        produced_by 'read_and_process_logs() in ltl (first-match bind through the generated scan sub)' \
        contract "$CONNECTOR_CONTRACT AC1 (C1); features/log-format-registry.md section -V format-detection section-contract"
    assert_line "$out" pattern "^  matched_lines: $lines\$" \
        asserts "Every one of the $lines fixture lines matches the $format pattern" \
        produced_by 'per-file match counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (C1)"
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'No line of a connector log in a shape the registry reads is left unmatched' \
        produced_by 'per-file match counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (C1, C6)"
    assert_line "$out" pattern "^  sample_formats: $entry=$lines\$" \
        asserts "The evidence sample attributes every line to entry $entry and to no other entry" \
        produced_by 'sample_file_for_detection() in ltl; emitted by emit_format_detection_sample_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (C1); features/log-format-registry.md section -V format-detection section-contract (detection-evidence keys)"
    assert_line "$out" pattern '^  unregistered_levels: -$' \
        asserts 'The connector level word reaches the category vocabulary through the entry level map: nothing is dropped at the category gate' \
        produced_by 'level_map transform over the level_map declared on the entry; the category gate in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (C3, D2)"
    assert_line "$out" pattern '^  event_ledger: no$' \
        asserts 'The connector writes a line for what fails, not for every request: it is not an event ledger' \
        produced_by 'FR_EVENT_LEDGER of the bound entry; emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (D3)"
    assert_line "$out" pattern '^  metrics_observed: no$' \
        asserts 'The connector line carries no duration, bytes or count, and the entry is not statistics-eligible' \
        produced_by 'the generated block of the bound entry (stats_eligible 0, no metric probes); emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC1 (D4)"
}

scenario_apache_mod_jk() {
    current_scenario="apache-mod-jk"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk.txt apache_mod_jk mtjk 31
}
scenario_apache_mod_jk_microseconds() {
    current_scenario="apache-mod-jk-microseconds"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk-microseconds.txt apache_mod_jk_microseconds mtjkus 31
}
scenario_apache_mod_jk_seconds() {
    current_scenario="apache-mod-jk-seconds"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk-seconds.txt apache_mod_jk_seconds mtjks 31
}
scenario_apache_mod_jk_no_request_id() {
    current_scenario="apache-mod-jk-no-request-id"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk-no-request-id.txt apache_mod_jk_no_request_id mtjkni 31
}
scenario_apache_mod_jk_microseconds_no_request_id() {
    current_scenario="apache-mod-jk-microseconds-no-request-id"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk-microseconds-no-request-id.txt apache_mod_jk_microseconds_no_request_id mtjkusni 31
}
scenario_apache_mod_jk_seconds_no_request_id() {
    current_scenario="apache-mod-jk-seconds-no-request-id"
    echo "[$current_scenario]"
    assert_connector_shape apache-mod-jk-seconds-no-request-id.txt apache_mod_jk_seconds_no_request_id mtjksni 31
}

# The held shape under a neutral name: no filename evidence, content alone.
scenario_apache_mod_jk_unnamed() {
    current_scenario="apache-mod-jk-unnamed"
    echo "[$current_scenario]"
    local log; stage_fixture apache-mod-jk.txt app.txt || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log"); check_run "$out"
    assert_line "$out" pattern '^  format: apache_mod_jk$' \
        asserts 'A connector log binds its entry from any file name: the shape on the line is the whole evidence' \
        produced_by 'read_and_process_logs() in ltl (first-match bind); the entry declares no filename evidence' \
        contract "$CONNECTOR_CONTRACT AC2 (C1, C6)"
    assert_line "$out" pattern '^  filename_evidence: stem=- ' \
        asserts 'The neutral name gives no stem evidence, so the bind above rests on content alone' \
        produced_by 'format_filename_evidence() in ltl; emitted by emit_format_detection_evidence_verbose()' \
        contract 'features/log-format-registry.md section -V format-detection section-contract (#384 additions)'
    assert_line "$out" pattern '^  unmatched_lines: 0$' \
        asserts 'Every line still matches under the neutral name' \
        produced_by 'per-file match counters in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
        contract "$CONNECTOR_CONTRACT AC2"
}

# The stamp is read to the millisecond. The fixture's 27th line is stamped
# 01:18:10.578 and its 28th 01:18:10.691, in the same second: a start one
# millisecond after the 27th excludes exactly the first 27 lines. Were the
# fraction dropped, the 28th line would read as 01:18:10.000 and be excluded
# too.
scenario_apache_mod_jk_stamp() {
    current_scenario="apache-mod-jk-stamp"
    echo "[$current_scenario]"
    local log; stage_fixture apache-mod-jk.txt mod_jk.log || return 0; log="$staged_path"
    local out; out=$(run_format_detection "$log" -V filter-summary -st '2026-08-30 01:18:10.579'); check_run "$out"
    assert_line "$out" pattern '^excluded_time_window: 27$' \
        asserts 'A start one millisecond after the 27th line stamp (01:18:10.578) excludes exactly the 27 lines at or before it' \
        produced_by 'the asctime layout parse and generic fraction strip in format_entry_block_src(); the time-window filter in read_and_process_logs(); emitted by the filter-summary section' \
        contract "$CONNECTOR_CONTRACT AC4 (C2); features/503-yaml-aggregate-export.md section -V filter-summary section contract"
    assert_line "$out" pattern '^lines_included: 4$' \
        asserts 'The four lines after the start are included, among them the line at 01:18:10.691 in the same second as the cut, which only a millisecond reading keeps' \
        produced_by 'the asctime layout parse and generic fraction strip in format_entry_block_src(); emitted by the filter-summary section' \
        contract "$CONNECTOR_CONTRACT AC4 (C2)"
}

# Beside its access log: the access fixture carries a 413 at the second of
# every marshalling error, a 503 at the second of every balancer line, and
# 200s at seconds with no connector line. A one-second window at each of three
# seconds holding one connector line includes exactly that line and its
# access line.
scenario_apache_mod_jk_beside_access() {
    current_scenario="apache-mod-jk-beside-access"
    echo "[$current_scenario]"
    local access; stage_fixture apache-mod-jk-access.txt access.log || return 0; access="$staged_path"
    local jk; stage_fixture apache-mod-jk.txt mod_jk.log || return 0; jk="$staged_path"
    local window start end out
    for window in '2026-08-19 11:25:58|2026-08-19 11:25:59|413' \
                  '2026-08-21 11:50:51|2026-08-21 11:50:52|503' \
                  '2026-08-30 01:18:07|2026-08-30 01:18:08|503'; do
        IFS='|' read -r start end status <<< "$window"
        # run_format_detection puts its first argument last on the command
        # line, so the access log is passed among the options to come first.
        out=$(run_format_detection "$jk" -du us -V filter-summary -st "$start" -et "$end" "$access"); check_run "$out"
        assert_line "$out" pattern '^legend: 1=access_common_duration,2=apache_mod_jk$' \
            asserts 'Both formats are numbered in the run legend, the access log first' \
            produced_by 'the format legend in read_and_process_logs(); emitted by emit_format_detection_verbose()' \
            contract "$CONNECTOR_CONTRACT AC5 (C7); features/log-format-registry.md section -V format-detection section-contract (#384 additions)"
        assert_line "$out" pattern '^lines_included: 2$' \
            asserts "The one-second window from $start holds exactly the connector line and the access line of its $status response: the connector stamp falls in the second of its access-log line" \
            produced_by 'the asctime layout parse in format_entry_block_src(); the time-window filter in read_and_process_logs(); emitted by the filter-summary section' \
            contract "$CONNECTOR_CONTRACT AC5 (C2, C7)"
        assert_line "$out" pattern '^failures: 2$' \
            asserts "Both lines in the window are failures: the access line by its $status status family, the connector line by its ERROR level" \
            produced_by 'the generated classification of each entry (format_classification_src()); emitted by emit_format_detection_verbose() classification sub-section' \
            contract "$CONNECTOR_CONTRACT AC5 (C5, C7); features/453-success-failure-classification-event-ledger.md"
    done
}

# ---------- Run -----------------------------------------------------------

echo "Validating format-detection -V section (issue #228)"
echo "  ltl:       $LTL"
echo ""

# ---------------------------------------------------------------------------
# Scenario: byte-notation — the run-level byte_notation key names the run's
# notation and what decided it (-bn, the formats that declare it, the SI
# default, or a mix of declarations), and the per-file key names the
# declaration of the file's format (features/608-byte-unit-ladder.md,
# criteria 8 to 10, the -V format-detection half).
# ---------------------------------------------------------------------------
BYTE_NOTATION_CONTRACT='features/608-byte-unit-ladder.md D7, D12, D13, D17, D20 and section 5.5 (-V surface); features/log-format-registry.md -V format-detection section contract - additions are non-breaking'

# run_byte_notation TAG ARGS... — the section for a run over several files
# (run_format_detection takes one); same invocation shape and outcome record.
run_byte_notation() {
    local tag="$1"; shift
    local outfile="$TMP_DIR/byte-notation-$tag.out"
    set +e
    "$LTL" --disable-progress -ni -bs 1440 -oe -n 1 -osum -V format-detection "$@" > "$outfile" 2>"$outfile.stderr"
    local ec=$?
    set -e
    record_run "$outfile" "$ec"
    if [[ "$(cat "$outfile.rc")" == 0 ]] && ! grep -qE '^=== format-detection ===$' "$outfile"; then
        echo no-section > "$outfile.rc"
    fi
    echo "$outfile"
}

scenario_byte_notation() {
    current_scenario="byte-notation"
    echo "[$current_scenario]"
    local boundary="$REPO_DIR/tests/fixtures/byte-boundary.txt"
    local gc="$REPO_DIR/tests/fixtures/gc-g1-categories.txt"
    local plain="$TMP_DIR/byte-notation-plain.txt"
    printf 'first line of plain text\nsecond line of plain text\n' > "$plain"
    local out

    out=$(run_byte_notation default "$boundary")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: si \(default\)$' \
        asserts     'A run whose formats declare no notation, with no -bn, renders SI by default' \
        produced_by 'resolve_byte_notation() + emit_format_detection_verbose() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"
    assert_line "$out" \
        pattern     '^  byte_notation: -$' \
        asserts     'An access-log file declares no byte notation' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file, from the bound entry FR_BYTE_NOTATION)' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation option -bn IEC "$boundary")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: iec \(-bn\)$' \
        asserts     '-bn in any case sets the notation and is named as its source' \
        produced_by 'resolve_byte_notation() + emit_format_detection_verbose() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation declared "$gc")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: iec \(format java_gc_g1\)$' \
        asserts     'A run of GC logs alone takes the notation the GC format declares, and names the format' \
        produced_by 'resolve_byte_notation() + emit_format_detection_verbose() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"
    assert_line "$out" \
        pattern     '^  byte_notation: iec$' \
        asserts     'The GC file reports its format declaration, IEC' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file)' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation declared-overridden -bn si "$gc")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: si \(-bn\)$' \
        asserts     '-bn overrides the format declaration' \
        produced_by 'resolve_byte_notation() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"
    assert_line "$out" \
        pattern     '^  byte_notation: iec$' \
        asserts     'The per-file key reports the declaration even when -bn decides the run' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file)' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation mixed "$gc" "$boundary")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: si \(mixed\)$' \
        asserts     'Files whose formats declare different notations render SI, and the source says the declarations were mixed' \
        produced_by 'resolve_byte_notation() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"
    assert_command \
        reads       "$out" \
        command     "[ \"\$(grep -E '^  byte_notation: ' '$out' | tr -d ' ' | tr '\n' ,)\" = 'byte_notation:iec,byte_notation:-,' ]" \
        label       'the mixed run reports iec for the GC file and - for the access log, in input order' \
        asserts     'Each file reports its own format declaration' \
        produced_by 'emit_format_detection_verbose() in ltl (per-file)' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation mixed-option -bn iec "$gc" "$boundary")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: iec \(-bn\)$' \
        asserts     'With -bn given, the option decides a mixed run' \
        produced_by 'resolve_byte_notation() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"

    out=$(run_byte_notation unrecognised "$gc" "$plain")
    check_run "$out"
    assert_line "$out" \
        pattern     '^byte_notation: si \(mixed\)$' \
        asserts     'A file no format recognised declares nothing, so a GC log beside it does not decide the run' \
        produced_by 'resolve_byte_notation() in ltl' \
        contract    "$BYTE_NOTATION_CONTRACT"
}

scenario_register tomcat9-ms \
                  tomcat-common \
                  jboss-enhanced \
                  apache-httpd-us \
                  codebeamer \
                  family-shapes \
                  family-fields-evidence \
                  family-pin-names \
                  family-bracketed-unit \
                  ambiguity-note-once \
                  thingworx-standard \
                  thingworx-with-metrics \
                  tw-edge-c-sdk \
                  csv-with-udm \
                  thingworx-rac-client \
                  connection-server-json \
                  java-gc-g1 \
                  java-gc-g1-time \
                  java-gc-g1-time-uptime \
                  java-gc-g1-time-level \
                  java-gc-g1-time-pid \
                  gc-tagless-start-lines \
                  gc-tagless-parity \
                  gc-tagless-crlf \
                  gc-tagless-utc \
                  gc-tagless-level-padded \
                  gc-tagged-padded-level \
                  gc-tagless-legend \
                  tw-analytics-v2 \
                  tw-analytics-worker \
                  connection-server-standard \
                  windchill-method-server \
                  scan-telemetry \
                  scan-telemetry-nomatch \
                  classification-access \
                  classification-declining \
                  classification-default \
                  classification-consolidation-reconciles \
                  classification-format-switch \
                  classification-format-interleaved \
                  classification-summary-rows \
                  variant-ambiguity-note \
                  variant-connection-server \
                  milliseconds-not-read \
                  variant-integration-runtime-named \
                  variant-integration-runtime-unnamed \
                  date-order-one-sampled-line \
                  date-order-one-read-line \
                  date-order-enough-lines \
                  date-order-moves-back \
                  unit-tomcat-named \
                  unit-httpd-named \
                  variant-thingworx-rolled \
                  windchill-method-server-named \
                  windchill-method-server-rolled \
                  windchill-method-server-bare \
                  windchill-method-server-renamed \
                  windchill-method-server-class-logger \
                  connection-server-class-logger \
                  integration-runtime-class-logger \
                  variant-mixed-legend \
                  wgm-client \
                  wgm-filename-family \
                  wgm-client-localtime \
                  unregistered-levels-per-file \
                  format-pin \
                  impossible-date \
                  byte-notation \
                  apache-mod-jk \
                  apache-mod-jk-microseconds \
                  apache-mod-jk-seconds \
                  apache-mod-jk-no-request-id \
                  apache-mod-jk-microseconds-no-request-id \
                  apache-mod-jk-seconds-no-request-id \
                  apache-mod-jk-unnamed \
                  apache-mod-jk-stamp \
                  apache-mod-jk-beside-access
scenario_parse_args "$@"

while read -r _scenario; do
    case "$_scenario" in
        tomcat9-ms                             ) scenario_tomcat9_ms ;;
        tomcat-common                          ) scenario_tomcat_common ;;
        jboss-enhanced                         ) scenario_jboss_enhanced ;;
        apache-httpd-us                        ) scenario_apache_httpd_us ;;
        codebeamer                             ) scenario_codebeamer ;;
        family-shapes                          ) scenario_family_shapes ;;
        family-fields-evidence                 ) scenario_family_fields_evidence ;;
        family-pin-names                       ) scenario_family_pin_names ;;
        family-bracketed-unit                  ) scenario_family_bracketed_unit ;;
        ambiguity-note-once                    ) scenario_family_ambiguity_note_once ;;
        thingworx-standard                     ) scenario_thingworx_standard ;;
        thingworx-with-metrics                 ) scenario_thingworx_with_metrics ;;
        tw-edge-c-sdk                          ) scenario_tw_edge_c_sdk ;;
        csv-with-udm                           ) scenario_csv_with_udm ;;
        thingworx-rac-client                   ) scenario_thingworx_rac_client ;;
        connection-server-json                 ) scenario_connection_server_json ;;
        java-gc-g1                             ) scenario_java_gc_g1 ;;
        java-gc-g1-time                        ) scenario_java_gc_g1_time ;;
        java-gc-g1-time-uptime                 ) scenario_java_gc_g1_time_uptime ;;
        java-gc-g1-time-level                  ) scenario_java_gc_g1_time_level ;;
        java-gc-g1-time-pid                    ) scenario_java_gc_g1_time_pid ;;
        gc-tagless-start-lines                 ) scenario_gc_tagless_start_lines ;;
        gc-tagless-parity                      ) scenario_gc_tagless_parity ;;
        gc-tagless-crlf                        ) scenario_gc_tagless_crlf ;;
        gc-tagless-utc                         ) scenario_gc_tagless_utc ;;
        gc-tagless-level-padded                ) scenario_gc_tagless_level_padded ;;
        gc-tagged-padded-level                 ) scenario_gc_tagged_padded_level ;;
        gc-tagless-legend                      ) scenario_gc_tagless_legend ;;
        tw-analytics-v2                        ) scenario_tw_analytics_v2 ;;
        tw-analytics-worker                    ) scenario_tw_analytics_worker ;;
        connection-server-standard             ) scenario_connection_server_standard ;;
        windchill-method-server                ) scenario_windchill_method_server ;;
        scan-telemetry                         ) scenario_scan_telemetry ;;
        scan-telemetry-nomatch                 ) scenario_scan_telemetry_nomatch ;;
        classification-access                  ) scenario_classification_access ;;
        classification-declining               ) scenario_classification_declining ;;
        classification-default                 ) scenario_classification_default ;;
        classification-consolidation-reconciles) scenario_classification_consolidation_reconciles ;;
        classification-format-switch           ) scenario_classification_format_switch ;;
        classification-format-interleaved      ) scenario_classification_format_interleaved ;;
        classification-summary-rows            ) scenario_classification_summary_rows ;;
        variant-ambiguity-note                 ) scenario_variant_ambiguity_note ;;
        variant-connection-server              ) scenario_variant_connection_server ;;
        milliseconds-not-read                  ) scenario_milliseconds_not_read ;;
        variant-integration-runtime-named      ) scenario_variant_integration_runtime_named ;;
        variant-integration-runtime-unnamed    ) scenario_variant_integration_runtime_unnamed ;;
        date-order-one-sampled-line            ) scenario_date_order_one_sampled_line ;;
        date-order-one-read-line               ) scenario_date_order_one_read_line ;;
        date-order-enough-lines                ) scenario_date_order_enough_lines ;;
        date-order-moves-back                  ) scenario_date_order_moves_back ;;
        unit-tomcat-named                      ) scenario_unit_tomcat_named ;;
        unit-httpd-named                       ) scenario_unit_httpd_named ;;
        variant-thingworx-rolled               ) scenario_variant_thingworx_rolled ;;
        windchill-method-server-named          ) scenario_windchill_method_server_named ;;
        windchill-method-server-rolled         ) scenario_windchill_method_server_rolled ;;
        windchill-method-server-bare           ) scenario_windchill_method_server_bare ;;
        windchill-method-server-renamed        ) scenario_windchill_method_server_renamed ;;
        windchill-method-server-class-logger   ) scenario_windchill_method_server_class_logger ;;
        connection-server-class-logger         ) scenario_connection_server_class_logger ;;
        integration-runtime-class-logger       ) scenario_integration_runtime_class_logger ;;
        variant-mixed-legend                   ) scenario_variant_mixed_legend ;;
        wgm-client                             ) scenario_windchill_workgroup_manager ;;
        wgm-filename-family                    ) scenario_wgm_filename_family ;;
        wgm-client-localtime                   ) scenario_wgm_client_localtime ;;
        unregistered-levels-per-file           ) scenario_unregistered_levels_per_file ;;
        format-pin                             ) scenario_format_pin ;;
        impossible-date                        ) scenario_impossible_date ;;
        byte-notation                          ) scenario_byte_notation ;;
        apache-mod-jk                          ) scenario_apache_mod_jk ;;
        apache-mod-jk-microseconds             ) scenario_apache_mod_jk_microseconds ;;
        apache-mod-jk-seconds                  ) scenario_apache_mod_jk_seconds ;;
        apache-mod-jk-no-request-id            ) scenario_apache_mod_jk_no_request_id ;;
        apache-mod-jk-microseconds-no-request-id ) scenario_apache_mod_jk_microseconds_no_request_id ;;
        apache-mod-jk-seconds-no-request-id    ) scenario_apache_mod_jk_seconds_no_request_id ;;
        apache-mod-jk-unnamed                  ) scenario_apache_mod_jk_unnamed ;;
        apache-mod-jk-stamp                    ) scenario_apache_mod_jk_stamp ;;
        apache-mod-jk-beside-access            ) scenario_apache_mod_jk_beside_access ;;
    esac
    echo ""
done < <(scenario_selected)

echo ""
echo "Results: $pass passed, $fail failed"
if [[ "$fail" -gt 0 ]]; then
    echo "Failures:"
    for f in "${failures[@]}"; do
        echo "  - $f"
    done
    exit 1
fi
echo "ALL FORMAT-DETECTION TESTS PASSED"
exit 0
