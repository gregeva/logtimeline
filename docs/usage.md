LogTimeLine (ltl) is a command-line log analysis tool that identifies hotspots in large log files through time-bucketed visualization and statistical analysis. It reads log files directly, aggregates them into color-coded bar graphs, and pairs temporal metrics with the specific messages that produced them. For more on the design philosophy and intended workflow, see [Purpose and Design Philosophy](Purpose-and-Design-Philosophy).

```
ltl [options] <logfile> [logfile2 ...]
```

## Files

LogTimeLine accepts one or more file paths as arguments. File arguments can appear before options, after options, or interspersed — the option parser consumes recognized flags and treats everything else as a file path.

```bash
ltl access.log error.log app.log
ltl logs/2025-05-*.txt logs/2025-06-*.txt
ltl -bs 5 -i "POST" logs/*/access.log
```

When multiple files are specified, logtimeline processes them sequentially and combines the results into a single timeline. This is useful for analyzing rotated log files, multiple days of logs, or logs from different sources on the same system.

Glob expansion is performed internally by logtimeline rather than relying on the shell, ensuring consistent behavior across platforms — particularly on Windows where the shell does not expand wildcards. Only regular files are accepted; directories and other non-file entries in a glob result are silently skipped. An argument that selects no file at all — a directory, a path that does not exist, or a pattern that matches nothing — stops the run with an error naming it, so a mistyped path is never silently left out. When no argument selects a file, the run stops with `unable to open any files`.

An option whose value is optional (`-hm`, `-hg`, `-V`, `-g`, `-mem`) takes the word after it only when that word is one of its values; otherwise the word is read as a file argument and the option keeps its default, so `ltl -hg access.log` reads `access.log` and shows every metric's histogram. A comma list given to `-hg` or `-V` that mixes known and unknown names stops the run with an error naming the unknown ones.

When building the file list takes longer than half a second (a folder of many thousands of files, a deep tree under `-r`, a slow or network drive), logtimeline shows a spinner with `Building file list...`, the files found and the folders read so far, and the folder it is reading. It is erased once the list is built, and `--hide progress` hides it. If the folder is not the one you meant, press Ctrl-C.

That internal expansion only happens if the pattern actually reaches logtimeline. On macOS and Linux, an unquoted wildcard is expanded by the shell first, and logtimeline receives the list of names the shell already matched — or, in some shells, the command is refused outright when the pattern matched nothing. It makes no difference for a single-level pattern, but it silently narrows a recursive sweep to whatever the shell already found. Put wildcard patterns in double quotes whenever you use `-r`: `ltl -r "logs/*.log"`.

## Options

### Time & Buckets

The timeline is divided into time buckets — fixed-width windows that aggregate all log activity within that period. The bucket size controls the granularity of the analysis: large buckets (hours, days) reveal macro trends across long time ranges, while small buckets (seconds, milliseconds) expose fine-grained patterns within a narrow window. Adjusting the bucket size is the primary way to zoom in and out of the data. The `-st` and `-et` options define the time range to analyze, allowing you to focus on a specific period of interest without re-processing the entire file.

| Option | Description |
|--------|-------------|
| `-bs, --bucket-size <width>` | Set the width of each time bucket on the timeline: a bare number in minutes (seconds under `-s`, milliseconds under `-ms`), or a number with a unit such as `90s`, `1.5h`, `1d` or `1w` (units: `ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `w`, `month`, `year`; `m` is always the minute, a month is 30 days and a year 365). The unit sets the width only; the timestamp precision is set by `-tp`. |
| `-tp, --timestamp-precision <precision>` | Set the precision timestamps are shown at: `m` (the minute, the default), `s`, `ms`, `us` or `ns`, also spelled `minute`, `second`, `millisecond`, `microsecond` or `nanosecond`; never finer than the log's timestamps carry. The bucket width is set by `-bs` alone, so `-bs 100ms -tp ms` draws ten buckets a second, each labelled to the millisecond. |
| `-s, --seconds` | Deprecated: use `-tp s` for the timestamp precision and a unit on `-bs` (`-bs 30s`) for the width. Reads a bare `-bs` number as seconds, and renders timestamps with seconds precision. |
| `-ms, --milliseconds` | Deprecated: use `-tp ms` for the timestamp precision and a unit on `-bs` (`-bs 100ms`) for the width. Reads a bare `-bs` number as milliseconds, and renders timestamps with `.fff` precision. |
| `-pr, --profile <mode>` | Fold the timeline onto one representative period so every date overlays into a single profile view — e.g. what a typical Tuesday at 09:15 looks like across weeks of logs. The singular modes (`day`, `workday`, `weekday`, `weekend`) stack their days onto one 24-hour axis with time-of-day labels; the plural ones (`week`, `workweek`, `weekdays`, `weekends`) keep each day's identity on the axis, the weekday shown once per day in bold. Every mode but `day` has an `-alt` variant that uses the Sunday-anchored calendar. Days a mode does not keep are dropped before folding and contribute no samples. Composes with `-bs` (granularity within the period) and the `-st`/`-et`, `-i`/`-e` filters, which apply to the original timestamps before folding. Run `ltl --help profile` for which days each mode keeps and how to choose one. |
| `-st, --start <timestamp>` | Only process log lines at or after this time. A date, or a date and time (`YYYY-MM-DD`, then a space or `T` and `HH:MM[:SS[.fraction]]`), is an absolute cutoff; a bare time (`HH:MM[:SS[.fraction]]`) is a time-of-day window applied to every day, regardless of how the logs are split across files. A bare-time start later than the end wraps past midnight. Any other value, or a date or time that cannot exist, is refused with a usage error. |
| `-et, --end <timestamp>` | Only process log lines before this time. Same forms as `-st`: a date is an absolute cutoff; a bare time applies to every day. |
| `-du, --duration-unit <unit>` | Specify the duration unit used in the log file when it cannot be determined from the format or the file name (`ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `w`, `month`, `year`) |
| `-lf, --log-format <name>` | Read every file as this log format instead of detecting it — the escape hatch when detection picks the wrong variant; an unknown name lists the known formats |
| `-ru, --rate-unit <unit>` | Set the time unit for rate normalization: any of `ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `w`, `month`, `year`; default `m` (the minute) |
| `-bn, --byte-notation <name>` | Show byte values in SI units (`B`, `kB`, `MB`, `GB`, `TB`; powers of 1000) or IEC units (`KiB`, `MiB`, `GiB`, `TiB`; powers of 1024): one of `si`, `iec`. Default: the log format's convention, else SI. |

```bash
# 5-minute buckets (default unit is minutes)
ltl -bs 5 access.log
# Daily buckets: a unit on -bs sets the width, the timestamps keep minute precision
ltl -bs 1d access.log
# 30-second buckets, timestamps to the second
ltl -bs 30s -tp s access.log
# 100ms-wide buckets, zoomed into a 5-minute window, timestamps to the millisecond
ltl -bs 100ms -tp ms -st "2025-05-05 08:15:00.000" -et "2025-05-05 08:20:00.000" app.log
# Weekly profile: overlay every date onto a single Mon–Sun week, hourly buckets
ltl -bs 60 -pr week access.log
# Workday-morning profile: only the 09:00–11:00 window, work days, folded onto one 24h axis
ltl -bs 15 -pr workday -st 09:00 -et 11:00 access.log
# Weekend profile: Saturday and Sunday only, folded onto one 24h axis
ltl -bs 60 -pr weekend access.log
# Weekend profile keeping each day apart: a Sat→Sun axis, so the two days can be compared
ltl -bs 60 -pr weekends access.log
```

### Filtering & Highlighting

logtimeline's investigative power comes from combining filtering and highlighting: filter criteria shape the population being analyzed, while highlight criteria visually isolate a subset within that population. One set of conditions controls what is measured; an independent set controls what stands out — and both kinds accept text patterns, numeric thresholds, or the success/failure classification the log format declares. **Include** isolates lines matching a pattern, discarding everything else. **Exclude** removes matching lines, keeping everything else. **Highlight** renders matching lines as a separate colored bar alongside the main bar in every time bucket, allowing visual comparison of a subset against the full population. All three accept regex, can be specified multiple times, and support `&` for AND logic within a single pattern.

The typical workflow is subtractive: start with all data, exclude known noise, narrow with includes until the signal is clear, then highlight to see your target in the context of the full population. Pattern files (`-ipf`, `-epf`, `-hpf`) allow reusable sets of patterns for common scenarios. Outcome filters (`-if`/`-ef` for failures, `-is`/`-es` for successes) select on the classification the log format declares rather than on text or values; excluding both successes and failures (`-ef -es`) leaves exactly the unclassified remainder, the direct way to inspect lines the format's classification rules did not attribute. Numeric threshold filters (`-dmin`, `-dmax`, `-bmin`, `-bmax`, `-cmin`, `-cmax`) complement regex filtering by selecting entries based on metric values rather than text content; all bounds are inclusive (an entry exactly at the threshold is kept), and a negative bound is refused with a usage error. Numeric filters only keep entries that carry the filtered metric: an entry with no duration value cannot satisfy a duration threshold and is excluded — ltl reports how many entries were excluded this way after processing. An inverted range (minimum above maximum) is unsatisfiable — whether on a filter pair or a highlight pair — and ltl warns up front instead of producing a silently empty selection.

Highlighting is available on the same numeric criteria: `-hdmin`/`-hdmax`, `-hbmin`/`-hbmax`, and `-hcmin`/`-hcmax` mark entries whose duration, response size, or count falls inside the given inclusive range — without removing anything from the analysis. This keeps the full timeline in view while a slow tail, oversized responses, or unusual counts light up in context. Numeric highlight criteria combine freely with the hard filters (trim noise with `-dmin` while highlighting the extreme cases with `-hdmin`) and with the regex highlight: when both `-h` and numeric criteria are given, an entry is highlighted only if it matches the pattern *and* satisfies every numeric criterion. An entry that carries no value for a metric is never highlighted by a criterion on that metric. Classification is a highlight criterion too: `-hf`/`-hs` mark the entries the format classifies as failures or successes — see where failures cluster in the timeline without losing the surrounding traffic. Outcome highlights AND-compose with the other highlight families like everything else, and an entry classified to neither outcome never satisfies them.

| Option | Description |
|--------|-------------|
| `-i, --include <regex>` | Only process lines matching this pattern, discard everything else. Can be specified multiple times; patterns are combined with OR. Use `&` for AND: `A&B` matches lines containing both A and B. `&&` for literal `&`. `&` binds tighter than `\|`. |
| `-e, --exclude <regex>` | Discard lines matching this pattern before analysis. Can be specified multiple times; patterns are combined with OR. Supports `&` (AND) and `&&` (literal `&`). |
| `-h, --highlight <regex>` | Show matching lines as a separate colored bar alongside the main bar for visual comparison. Can be specified multiple times; patterns are combined with OR. Supports `&` (AND) and `&&` (literal `&`). |
| `-ipf, --include-pattern-file <file>` | Load include patterns from a file (one pattern per line) |
| `-epf, --exclude-pattern-file <file>` | Load exclude patterns from a file (one pattern per line) |
| `-hpf, --highlight-pattern-file <file>` | Load highlight patterns from a file (one pattern per line) |
| `-if, --include-failure` | Only include lines the log format classifies as failures; lines without a classification are dropped too |
| `-ef, --exclude-failure` | Drop lines the log format classifies as failures; unclassified lines are kept |
| `-hf, --highlight-failure` | Highlight lines the log format classifies as failures, without filtering anything out |
| `-is, --include-success` | Only include lines the log format classifies as successes; lines without a classification are dropped too |
| `-es, --exclude-success` | Drop lines the log format classifies as successes; unclassified lines are kept. Combine `-ef` and `-es` to see only the unclassified remainder |
| `-hs, --highlight-success` | Highlight lines the log format classifies as successes, without filtering anything out |
| `-dmin, --duration-min <N>` | Hide log entries whose duration is below N; an entry at N is kept. A bare N is in milliseconds; N also takes a time unit (see [Units](#units)). |
| `-dmax, --duration-max <N>` | Hide log entries whose duration is above N; an entry at N is kept. A bare N is in milliseconds; N also takes a time unit (see [Units](#units)). |
| `-bmin, --bytes-min <N>` | Hide log entries whose response size is below N; an entry at N is kept. A bare N is in bytes; N also takes a byte unit (see [Units](#units)). |
| `-bmax, --bytes-max <N>` | Hide log entries whose response size is above N; an entry at N is kept. A bare N is in bytes; N also takes a byte unit (see [Units](#units)). |
| `-cmin, --count-min <N>` | Hide log entries whose count is below N; an entry at N is kept. N also takes a count unit (see [Units](#units)). |
| `-cmax, --count-max <N>` | Hide log entries whose count is above N; an entry at N is kept. N also takes a count unit (see [Units](#units)). |
| `-hdmin, --highlight-duration-min <N>` | Highlight log entries whose duration is at or above N, without filtering anything out. A bare N is in milliseconds; N also takes a time unit (see [Units](#units)). |
| `-hdmax, --highlight-duration-max <N>` | Highlight log entries whose duration is at or below N, without filtering anything out. A bare N is in milliseconds; N also takes a time unit (see [Units](#units)). |
| `-hbmin, --highlight-bytes-min <N>` | Highlight log entries whose response size is at or above N, without filtering anything out. A bare N is in bytes; N also takes a byte unit (see [Units](#units)). |
| `-hbmax, --highlight-bytes-max <N>` | Highlight log entries whose response size is at or below N, without filtering anything out. A bare N is in bytes; N also takes a byte unit (see [Units](#units)). |
| `-hcmin, --highlight-count-min <N>` | Highlight log entries whose count is at or above N, without filtering anything out. N also takes a count unit (see [Units](#units)). |
| `-hcmax, --highlight-count-max <N>` | Highlight log entries whose count is at or below N, without filtering anything out. N also takes a count unit (see [Units](#units)). |
```bash
# Only show POST requests, exclude health checks
ltl -i "POST" -e healthcheck access.log
# Highlight a specific API against all traffic
ltl -h "/api/v2/orders" access.log
# Only show requests slower than 5 seconds
ltl -dmin 5000 access.log
# Keep everything in view, highlight requests slower than 5 seconds
ltl -hdmin 5000 access.log
# Highlight slow requests to one API within the full population
ltl -h "/api/v2/orders" -hdmin 5000 access.log
```

> **Note:** Filters affect all computed statistics. For example, `-dmin 1000` will show a minimum duration of ~1s because faster entries were excluded. The statistics reflect the filtered subset, not the full population of data in the file. Numeric filters only keep entries that carry the filtered metric; entries with no value for it are excluded and their count is reported. Highlight criteria (`-h`, `-hpf`, `-hf`, `-hs` and the `-h*min`/`-h*max` options) never change which entries are analyzed — they only mark a subset within the full population.

### Units

An option that takes a count, a byte size or a duration accepts a bare number, or a number followed by a unit with no space between: `-dmin 200us`, `-bmin 5MB`, `-bmin 2MiB`, `-gc 2M`, `-bs 7d`. A bare number means what it has always meant for the option. A unit is matched without regard to case, among the units of the option's own kind only: `-cmin 5m` and `-cmin 5M` are both five million, while `-dmin 5m` is five minutes. A value the option cannot read stops the run with an error that quotes it and lists the units its kind accepts. `ltl --help units` prints this in the terminal.

| Kind | Options | A bare number is in | Units |
|------|---------|---------------------|-------|
| Duration | `-dmin`, `-dmax`, `-hdmin`, `-hdmax`; `-bs` | milliseconds; for `-bs`, the run's unit (minutes, seconds under `-s`, milliseconds under `-ms`) | `ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `w`, `month`, `year`, each also by its longer names (`usec`, `microsecond`, `microseconds`; `sec`, `second`, `seconds`; `min`, `minute`, `minutes`; ...). `m` is always the minute |
| Byte size | `-bmin`, `-bmax`, `-hbmin`, `-hbmax` | bytes | SI, powers of 1000: `B`, `kB`, `MB`, `GB`, `TB`, also `bytes`, `kilobytes`, `megabytes`, `gigabytes`, `terabytes`; IEC, powers of 1024: `KiB`, `MiB`, `GiB`, `TiB`, also `kibibytes`, `mebibytes`, `gibibytes`, `tebibytes`. Each word is accepted in the singular too (`kilobyte`). A bare multiplier is not a byte size: `-bmin 1M` is refused |
| Count | `-cmin`, `-cmax`, `-hcmin`, `-hcmax`, `-n`, `-gc` | a count | `k`, `M`, `B`, `T` (a thousand to a trillion), also `kil`, `Mil`, `Bil`, `G`, `Tril` and `thousand`, `million`, `billion`, `trillion` |

A filter or highlight bound accepts a fraction and applies it as written: `-dmin 0.2` and `-dmin 200us` keep entries of 0.2 ms and more, and `-bmin 1.5kB` is 1500 bytes. A bound cannot be negative. A count the tool acts on (`-n`, `-gc`) must come to a whole number: `-n 1.5k` is 1500, while `-n 2.5` is refused. A duration bound written in a unit finer than the precision the log's durations carry is applied as written, with a note saying so: seconds written with three decimals carry the millisecond.

### Recording & Processing

These options control which metrics logtimeline extracts and computes during processing. By default, it detects and processes everything it finds — durations, byte sizes, and counts. The omit options suppress extraction entirely, so the data is never computed and the corresponding columns do not appear. The deprecated `-os` is the exception: it only hides the statistics and heatmap columns (like `-hst, --hide-stats`), and statistics are still computed for any other active consumer — with `-o`, the STATS CSV carries its statistics columns regardless of `-os`/`-hst`. Use `-ic` to opt in to count tracking, which is off by default.

| Option | Description |
|--------|-------------|
| `-ov, --omit-values` | Hide the per-bucket numeric values on the bar graph |
| `-pv, --precise-values` | Show exact category totals in the legend, unshortened |
| `-os, --omit-stats` | Deprecated: use `-od, --omit-durations` to skip capturing durations, or `-hst, --hide-stats` to hide the statistics panel |
| `-oe, --omit-empty` | Skip time buckets that contain zero log entries |
| `-idx, --index` | Read and update `ltl-index.csv`, the per-directory index that records each analysed file and pre-seeds later runs |
| `-r, --recursive` | Match each file argument's filename pattern at every depth below its directory, instead of only directly inside it. `"logs/access/*.log"` becomes every `.log` file anywhere under `logs/access`; `"*.log"` recurses from the current directory. Put the pattern in double quotes so your shell passes it through unchanged: an unquoted pattern is expanded, or rejected, by the shell before ltl sees it, and the sweep then covers only what the shell already matched. Subdirectories are entered whatever their own names are, shallower files are read before deeper ones, and a file reachable from two arguments is read once. Directory symlinks are not followed, and directories that cannot be read are skipped and reported at the end. |
| `-or, --omit-rate` | Hide the error/message rate from the legend |
| `-od, --omit-durations` | Suppress duration extraction and related columns (significantly reduces memory and processing time on large files) |
| `-ob, --omit-bytes` | Suppress byte-size extraction and related columns |
| `-oc, --omit-count` | Suppress count extraction and related columns |
| `-ic, --include-count` | Add a count column to the output (off by default) |

```bash
# Focus on occurrences only — suppress duration and byte extraction
ltl -od -ob access.log
# Skip empty time buckets in the output
ltl -oe access.log
# Enable count tracking (off by default)
ltl -ic access.log
```

### Message Grouping

Log messages frequently contain variable parameters — user IDs, UUIDs, session tokens, IP addresses, endpoint paths, locale prefixes, and more. Two messages representing the same operation with different parameters create separate entries. Message grouping (`-g`) detects these variations using character-level similarity analysis and merges them into canonical patterns with `*` wildcards, aggregating their statistics.

**How it works:** During parsing, logtimeline discovers patterns by comparing unique messages using Dice coefficient scoring on character trigrams. When two messages are sufficiently similar, it aligns them character-by-character to identify which parts are constant and which vary, producing a canonical form like `GET /Thingworx/Things/*/Services/* HTTP/1.1`. Discovered patterns are compiled into regex and applied inline to all subsequent messages — matched messages never enter the main data structures, which is why consolidation reduces memory at scale. Messages are grouped only with others of the same log level (on an access log, the same HTTP status code), so an error is never folded into a warning, and a 404 never into a 200.

Consolidated entries are marked with `~` in the summary table output; that marker position also carries the row's classification as a colour (a bullet `•` on an unconsolidated row): green when every line is a success, red when every line is a failure, violet when every line is a classification conflict, terracotta when the lines are mixed, and no mark when the lines are unclassified. All statistics (occurrences, duration, bytes, percentiles, etc.) are aggregated across matched messages.

| Option | Description |
|--------|-------------|
| `-g, --group-similar <N>` | Enable fuzzy message consolidation with N% Dice similarity threshold (50-99, default: 85). Lower values are more aggressive. Where a log carries many UUIDs, masking them with `--mask uuid` is advisable, as they make the similarity comparison do much more work. |
| `-m, --mask <name>` | Replace an identifier in the message with a placeholder of the same shape, so that messages differing only by that identifier become one while still showing where it sat. `<name>` is `uuid` (`########-####-####-####-############`), `ip` for both address versions, `ipv4` (`###.###.###.###`) or `ipv6` (`####:####:####:####:####:####:####:####`), in any case. Repeat the option or give a comma-separated list: `-m uuid,ip`. Only well-formed identifiers are replaced: hexadecimal UUIDs, and valid IP addresses whatever their written length; a version number that is also a valid address is replaced too |
| `-x, --expose <name>` | Keep a named value in the message instead of losing it to grouping. Repeat the option for several values; they are added in the order you name them. `<name>` is `thread`, `session`, `user`, `object` or `query-string`, the object appended whole; a metric (`duration`, `bytes`, `count`, or one of your own), whose number then stays in the message in place of `?`; or any key written in the line, such as `fileName`, whose value is added to the end of the message as `fileName=<value>` when grouping would otherwise have removed it; a key a metric is read from, such as `durationMS`, keeps its value in place instead. Built-in names match in any case. Shorthands: `-xt` for thread, `-xs` for session, `-xu` for user, `-xqs` for the query string, spelled in full as `--expose-thread`, `--expose-session`, `--expose-user` and `--expose-query-string` |
| `-d, --discard <name>` | Remove a named part of the line so that it takes no part in the run: it is gone from the message, from every count and from every statistic, as if it had never been written. Repeat the option or give a comma-separated list: `-d sign,sT`. `<name>` is `thread`, `session`, `user` or `object`, whose captured value is cleared; `uuid`, `ip`, `ipv4` or `ipv6`, removed wherever it sits in the message, in the order `-m` applies them; `query-string`; a metric (`duration`, `bytes`, `count`, or one of your own), which is then not read at all; or any key written in the line, such as `sign`, which goes with its value and one separator, so that requests differing only in it become one message; a key a metric is read from, such as `durationMS`, also switches that metric off, with a notice. Built-in names match in any case. A name given to both `-x` and `-d`, or to both `-m` and `-d`, is discarded |
| `-gc, --group-ceiling <N>` | Messages with more than N occurrences skip pairwise discovery but still match existing patterns (default: 1000000). N also takes a count unit (see [Units](#units)) |

```bash
# Consolidate similar messages at 85% similarity threshold
ltl -g access.log
# Don't consolidate messages with more than 5000 occurrences
ltl -g -gc 5000 access.log
# Consolidate but keep the query string and the session, in that order
ltl -g 80 -xqs -xs access.log
# Consolidate but keep the user and a named value written in the line
ltl -g 80 -xu -x fileName access.log
```

**Performance characteristics:** Time overhead is ~20-30% at all scales. Memory overhead depends on data size — at small scale (< 200 MB) consolidation uses more memory due to trigram structures during checkpoint processing, but at production scale (1+ GB) it saves memory dramatically (up to 88% reduction on 7.9 GB) because matched keys are absorbed inline and never stored.

### Display & Output

These options control what is shown and how. After the timeline bar graph, logtimeline prints the table ranking the top contributing messages — `-n` controls how many entries appear. The run summary — category totals, line counts, timing, memory and the files that were read — comes after all the analysis content, at the end of the output, and `-osum` suppresses it. `-hi` hides whole sections of the output, the timeline and the messages table included; a hidden section is still computed, so `-o` writes its CSV all the same. The hide options hide individual columns from the bar graph while still processing the underlying data — useful for freeing horizontal space on narrow terminals or focusing on the metrics that matter. The CSV output option (`-o`) writes the full analysis data to a file for external processing, archival, or baseline comparison. A time bucket in which no line carried a metric leaves that metric's total empty, on the timeline and in the CSV and YAML files, while a bucket whose lines carried it with the value zero shows the zero. The light background mode (`-lbg`) uses colours suited to a light terminal background, and the dark background mode (`-dbg`) colours suited to a dark one; `-dbg` overrides `-lbg` if both are passed. The pause option (`-p`) is useful when output exceeds the terminal height.

Alongside the messages ranking, logtimeline prints a **Category** table totalling every log level or event class it found — `INFO`, `ERROR`, the GC pause kinds, the HTTP status families, and so on. Where a category name is not self-explanatory the table names it descriptively: HTTP status families read as `2xx Success`, `3xx Redirection`, `4xx Client error`, `5xx Server error` and `1xx Informational`. When a highlight is active a category that has highlighted lines gets a second row of its own, ending in `, highlighted`, directly above the row for the rest of that category. Every other category keeps its own name unchanged. The short name is what the per-bucket legend beside the timeline shows, and it is also what names the columns in the CSV (`-o`), so both stay compact and stable for tooling.

Each category row shows its share of the lines included beside its total — `2 (20.0%)` — to three significant digits, so a small category still reads exactly rather than collapsing to `0%`. Where a long name leaves too little room the share gives up its decimals first and then the percentage itself; the count is always shown. Behind the row's text a bar is filled in the category's own colour, the text staying legible inside the fill and outside it, so the distribution reads without going through the numbers. By default the largest category fills the row and every other bar is drawn relative to it, which gives the small categories the whole row width to be distinguished in — the percentage beside each one carries the absolute share. `-sba` scales against every included line instead, so the bar lengths sum to the full row. `-sbl` scales logarithmically, which is what makes the tail visible when one category holds almost everything. `-sbr` draws from the right, and `-sbo` removes the bar and leaves the numbers. `-sm` renders the summary table without colour — every row plain, the bar drawn as a plain fill — so the bar's length can be read apart from the category colours; the file listing beside the table keeps its own colour.

| Option | Description |
|--------|-------------|
| `-n, --top-messages <N>` | Number of unique messages to show in the top-messages table (default: 10). `0` keeps no individual message at all: no message table, no message CSV and no per-message statistics, so a log with many distinct messages costs far less memory. The timeline and the statistics over the whole population are unchanged, and inclusion/exclusion filtering still applies. Message grouping (`-g`), the message statistics data model (`-mdm`) and the message ranking (`-so`) then have nothing to act on and are ignored, with a note saying so. N also takes a count unit (see [Units](#units)) |
| `-mt, --message-truncation <position>` | Where a message too long for the messages table is cut, marked with an ellipsis: `right` cuts its end (default), `left` cuts its start so the end of the message stays visible, `center` cuts its middle so its start and end stay visible. The log level, thread and object at the start of the message are always kept. One of `left`, `center`, `right`, or `l`, `c`, `r`. |
| `-o, --output-csv` | Write the analysed data to files for external analysis: a STATS CSV per time bucket, a MESSAGES CSV per message, and a YAML aggregate export describing the whole population with no per-message content (see *Aggregate export* below). The YAML file's name carries no argument text; which blocks it holds follows the run's options (`-hg` for population-wide percentiles, `-hm` for per-bucket heatmap percentiles) |
| `-cp, --csv-precision <mode>` | Control CSV decimal precision: `default` (per-family decimals derived from the precision the log's durations carry), `full` (raw precise floats), or an integer N (cap all numeric columns at N decimals) |
| `-osum, --omit-summary` | Hide the run summary printed at the end of the output |
| `-hi, --hide <column>` | Hide a timeline column: `legend` (`leg`), `occurrences` (`occ`), `duration` (`dur`), `bytes` (`byt`), `count` (`cnt`), `session` or `sessions` (`ses`), `user` or `users` (`usr`), `classification` (`cls`), `stats` (`stat`), `heatmap` (`hm`), `values` (`val`), `rate` (`rt`), or a `-udm` metric by its column heading; values are the numbers on the bars and rate the rates in the legend; a comma-separated list, or the option repeated |
| `-hi, --hide <section>` | Hide a section of the output: `title`, `progress`, `timeline` (`tl`), `histogram` (`hg`), `options` (`opt`), `messages` (`msg`), `threadpools` (`tp`) or `summary` (`sum`); sections and columns mix in one list |
| `-sh, --show <column>` | Show a column a `--hide` turned off; `stats` also shows the latency statistics beside the heatmap; `classification` also shows the success and failure percentages for a format that is not an event ledger |
| `-sh, --show <section>` | Show a section a `--hide` turned off, such as one hidden in `LTL_CONFIG`; the later of the two wins |
| `-sm, --summary-mono` | Render the run summary table without colour: every row plain, and the contribution bar drawn as a plain fill, so the bar can be judged apart from the category colours |
| `-sbo, --summary-bar-off` | Hide the contribution bar drawn across the category rows of the run summary (the share percentage stays) |
| `-sba, --summary-bar-absolute` | Scale the contribution bar so the full row width is every included line, instead of the largest category filling the row |
| `-sbl, --summary-bar-log` | Scale the contribution bar logarithmically, giving the smallest categories a visible length when one category dominates |
| `-sbr, --summary-bar-reverse` | Draw the contribution bar from the right edge of the row towards the left |
| `-hl, --hide-legend` | Hide the legend column (category breakdowns and rates) |
| `-ho, --hide-occurrences` | Hide the occurrences bar graph column, freeing space for other metric columns |
| `-hd, --hide-duration` | Hide the duration bar graph column |
| `-hb, --hide-bytes` | Hide the bytes bar graph column |
| `-hc, --hide-count` | Hide the count bar graph column |
| `-hses, --hide-session` | Hide the Sessions column that automatically appears when session IDs are found in the log data |
| `-hu, --hide-user` | Hide the Users column that automatically appears when user names are found in the log data |
| `-hcl, --hide-classification` | Hide the success and failure percentage columns shown by default for event-ledger formats such as access logs |
| `-scl, --show-classification` | Show the success and failure percentage columns for a format that declares both classifications without being an event ledger |
| `-hst, --hide-stats` | Hide the latency statistics and heatmap columns |
| `-lbg, --light-background` | Use colours suited to a light terminal background |
| `-dbg, --dark-background` | Use colours suited to a dark terminal background; overrides `-lbg` |
| `-nah, --no-auto-hide` | Disable automatic column hiding at narrow terminal widths (squeeze all columns instead) |
| `-p, --pause` | Wait for a keypress between pages of output |
| `-V, --verbose [<section>...]` | Emit diagnostic sections. Bare `-V` emits all; `-V <name>[,<name>...]` or repeated `-V` selects sections; `-V list` prints known sections. See "Verbose output (`-V`)" section below |

```bash
# Show top 50 messages in the top-messages table
ltl -n 50 access.log
# Export full analysis data to CSV
ltl -o access.log
# Hide the run summary at the end of the output
ltl -osum access.log
# Colours suited to a light terminal background
ltl -lbg access.log
# Colours suited to a dark terminal background (overrides -lbg)
ltl -dbg access.log
```

### Sorting

The summary table is sorted by occurrence count by default. Use `-so` to rank messages by a different metric — total duration, latency statistics (min/max/mean/stddev/cv), per-percentile latency (p1–p99999), distribution-shape moments (iqr/skewness/kurtosis/bimodality_coef), bytes, count, or impact: the logarithm of occurrences × mean duration to the seventh power, a mean below one unit counting as one, so that a message with no duration ranks by its occurrences; empty when durations are not read (`ltl --explain impact`). Use `-sa` to reverse the sort order.

| Option | Description |
|--------|-------------|
| `-so, --sort-on <field>` | Choose which metric to rank messages by in the summary. Valid values are grouped below. |
| `-sa, --sort-ascending` | Reverse the sort order to show lowest values first |

A metric's statistic is written `<metric>_<statistic>`: the metric first, then
the statistic, as `bytes_mean` and `count_max` read. Each metric carries its own
statistics:

| Metric | Statistics |
|--------|------------|
| `duration` | `sum`, `min`, `mean`, `max`, `stddev`, `p1`, `p5`, `p10`, `p25`, `p50`, `p75`, `iqr`, `p90`, `p95`, `p99`, `p999`, `p9999`, `p99999`, `cv`, `skewness`, `kurtosis`, `bimodality_coef`, `impact` |
| `bytes` | `sum`, `occurrences`, `min`, `mean`, `max` |
| `count` | `sum`, `occurrences`, `min`, `mean`, `max` |

A bare metric name is its sum: `bytes` is `bytes_sum`, `duration` is
`duration_sum`, `count` is `count_sum`. Duration's statistics are also accepted
bare, because duration is the tool's subject: `p95` is `duration_p95`.
`<metric>_avg` is `<metric>_mean`, and `avg` is `mean`. `occurrences` ranks by
the number of messages.

Deprecated, accepted for this release with a notice before the read: `time` for
`duration`, `size` for `bytes`, `std_dev` for `stddev`, `count_total` for
`count_occurrences`, `total` for `occurrences`. `stddev` is the name of the
standard deviation; `std_dev` is the spelling the CSV headers and YAML keys
carry.

`occurrences` counts the messages that matched; `bytes_occurrences` counts only
those lines that carried a bytes value, which is what `bytes_mean` divides by.

```bash
# Rank messages by total duration (heaviest hitters)
ltl -so duration access.log
# Find messages with the highest max latency
ltl -so max access.log
# Find the worst tail-latency offenders
ltl -so p999 access.log
# Surface likely multimodal distributions (cache-hit vs cache-miss patterns)
ltl -so bimodality_coef access.log
# Find the least frequent messages
ltl -so occurrences -sa access.log
```

Percentile and shape metrics require a sufficient sample size to be statistically meaningful: `p99` ≥ ~1k, `p999` ≥ ~10k, `p9999` ≥ ~100k, `p99999` ≥ ~1M. `bimodality_coef` is a *screening* statistic — at n < 100 small-sample noise can produce false positives. Skewness/kurtosis/bimodality_coef are undefined (blank in CSV) when n < 4.

When sorting on a statistic, messages that have no defined value for it (no recorded durations, or too few samples for that statistic) are not ranked by it: they are listed after the ranked messages, ordered by occurrence count. Their blank statistic column is the signal. With `-sa`, ascending means the smallest defined value first — never the undefined ones. When no message at all can be ranked — the metric was switched off with its `--omit-*` option, the run never observed it, or no message had enough values for the statistic — a note says so and the table is ordered by occurrences.

### Percentile data model and algorithm

ltl computes percentiles from one of two data models, each with its own algorithm. The two models produce different values for the same input, particularly in the tail; this is the data model, not a precision deviation. See `ltl --explain percentiles` for the deeper explanation, when to use which, and the trade-offs.

**Raw values data model.** Every observation is held in memory and the percentile is selected by **nearest-rank** — an actually-observed sample at the computed rank in the sorted array. The returned value is a real request that happened. Scales with observation count.

**Bin counter data model.** Observations are accumulated into log-spaced bins and the percentile is computed by **exponential interpolation within the bucket** — a synthesised value placed inside the bin that contains the target rank, on the log scale spanning the bin's lower and upper edges. The returned value is generally not an observed sample. Bin resolution sets the interpolation tightness; it is governed by the precision lever (see *Tuning precision* below). Scales with partition count rather than observation count.

**The trade.** The raw values model holds every observation and answers exactly: the reported percentile is a value that was actually measured. The bin counter model holds only a count per bucket — memory fixed by the precision lever rather than by how many observations arrive — and answers by interpolating inside the bucket that contains the target rank, so its value sits close to the exact one rather than on it. The one place that gap is routinely visible is fuzzy consolidation (`-g`) on the per-message-key surface: the merged messages' histograms are re-projected onto a single shared geometry, and a consolidated row's percentiles land within about one bucket of what the pooled observations would give. Pin that surface with `-mdm raw` when consolidated rows need exact percentiles.

**Per-surface defaults.** Four consumer surfaces use percentile output; each has a default data model today:

| # | Surface | Default Data Model |
|---|---|---|
| 1 | Histogram statistics (consumed by `-hg`) | bin counter |
| 2 | Heatmap statistics (consumed by `-hm`) | bin counter |
| 3 | Per-message-key statistics | raw values |
| 4 | Per-time-bucket statistics | raw values |

**Pinning the data model.** The selectors below override the per-surface default when you need certainty (test harnesses, reproducibility, A/B comparison). The omnibus `-dm` flag pins every surface; per-surface flags override `-dm` for their surface.

| Option | Description |
|--------|-------------|
| `-dm, --data-model <raw\|bin>` | Pin the data model for every surface (overridden by any per-surface flag below). |
| `-hgdm, --histogram-data-model <raw\|bin>` | Pin the histogram surface's data model. |
| `-hmdm, --heatmap-data-model <raw\|bin>` | Pin the heatmap surface's data model. |
| `-mdm, --message-stats-data-model <raw\|bin>` | Pin the per-message-key statistics data model. Both reductions are implemented end-to-end: `raw` uses nearest-rank percentile selection over retained duration arrays and returns exact percentiles; `bin` uses Prometheus-style exponential interpolation over HDR-style bin counters, so percentiles are interpolated rather than observed, alongside Welford-Pébay sidecar accumulators that keep `min`, `max`, `mean`, `std_dev` and the shape statistics exact. With `-g`, consolidated rows on the `bin` model carry the extra approximation described above. Default is `raw`. |
| `-bdm, --bucket-stats-data-model <raw\|bin>` | Pin the per-time-bucket statistics data model. Both reductions are implemented end-to-end: `raw` uses nearest-rank percentile selection over retained duration arrays and returns exact percentiles; `bin` uses Prometheus-style exponential interpolation over HDR-style bin counters, so percentiles are interpolated rather than observed, alongside Welford-Pébay sidecar accumulators that keep `min`, `max`, `mean`, `std_dev` and the shape statistics exact. Default is `raw`. |

Per-surface flag overrides `-dm`; `-dm` overrides the per-surface default. Invalid values (anything other than `raw` or `bin`) cause ltl to exit at option-parse time with a clear error. Conflicting flags on the same axis follow standard last-one-wins ordering.

**Tuning precision.** A single lever sets how finely the bin counter surfaces resolve. Raise it for tighter values in the tail percentiles (`p999`, `p9999`); lower it to reduce per-partition memory cost. The default suits most analyses — you rarely need to touch it.

| Option | Description |
|--------|-------------|
| `-dmp, --data-model-precision <N>` | Precision tier 1..9 (default: 5). Higher tiers give finer resolution on the bin counter surfaces at higher memory cost. |

Precision increases in stages across the surfaces as you raise the tier, so the lever buys fidelity where it costs least first. Above the default, the histogram and heatmap are already at their finest, and the per-time-bucket statistics sharpen ahead of the per-message-key statistics — the per-message surface is the highest-cost consumer (one partition per unique message), so it reaches full resolution last. Below the default, every bin counter surface coarsens, including the histogram and heatmap shape.

Use `-V histogram-bin-counters` to inspect the resolved tier and its source, and `-V percentile-algorithm` to see each surface's resolved resolution.

```bash
# Default behavior (per-surface defaults above)
ltl access.log

# Higher precision tier for tight tail-percentile analysis
ltl -dmp 7 access.log

# Pin every surface to the raw values data model
ltl -dm raw access.log

# Override just the histogram surface; leave the heatmap on its default
ltl -hgdm raw -hm duration -hg access.log

# Inspect resolved settings
ltl -V histogram-bin-counters access.log
```

```bash
# Pin every surface to the raw reduction path
ltl -dm raw access.log

# Override just the histogram surface; leave the heatmap on its default
ltl -hgdm raw -hm duration -hg access.log

# Inspect which selectors are active for this run
ltl -V runtime-config -dm raw -hgdm bin access.log
```

### Aggregate export (YAML)

With `-o`, every run also writes `<stamp>-LTL-AGGREGATE.yaml` beside the STATS CSV, sharing its timestamp stamp and carrying no argument text in its name. The file describes the whole analysed population with aggregates only — no message text, no URL, no per-message record — so a `-n 0 -o` run yields a complete machine-readable description of the population with nothing per message on disk. It holds what the run computed and nothing computed for the file alone, in four blocks:

- **provenance** — the ltl version, when the file was generated (UTC), the option lines exactly as the terminal echoes them under the timeline, the population-selection signature `ltl-index.csv` records, the data model resolved for each surface and the precision tier, the duration source unit, and the `-pr` mode or `-lf` pin when given.
- **population** — each matched log format with its event-ledger property and the file counts behind it, the observation window as the run summary heading states it with the population's duration in seconds and in words, the count of files read and matched and the directories they were read from (as the paths were given; the working directory itself is never recorded), and the line accounting: lines read, unmatched by any format, excluded by each criterion in force, included, highlighted.
- **measurements** — the run summary in machine form: the classification totals with the success and failure percentages where the run was eligible for them, the category totals, the run's total time and peak memory, and for each metric `-hg` histogrammed, the population-wide statistics: count, observed extremes and the percentile ladder.
- **series** — the bucket size, bucket count and rate unit, then one entry per time bucket carrying every STATS CSV column family that is active for the run — outcomes, categories, rates, the duration statistics, bytes, count, sessions, users, thread pools, user-defined metrics — with no block for a metric no line in that bucket carried, and, when `-hm` ran, the heatmap's per-bucket percentile ladder under its metric's name.

Every figure is the exact in-memory value: no rounding, no unit escalation, and `-cp` does not apply. Three fields are formatted strings by design — the population duration's readable form, and the run's total time and peak memory as the summary prints them. A percentile is written only when the block's own observation count reaches the sample-size rule (`pN` needs `10/(1-N/100)` observations); the count is written beside it as `occurrences`, so a missing key is explained and a reader renders it as a gap, never as zero. Counts, sums, minimum, mean and maximum are never withheld. Population-wide statistics exclude non-positive values, as the histogram does.

<!-- ltl-test: skip -->
<!-- the example writes files where it runs; the harness runs examples from the repository root -->
```
ltl -n 0 -o -hg duration -bs 240 logs/AccessLogs/localhost_access_log-twx01-twx-thingworx-0.2025-05-07.txt
```

### Distribution shape (CSV columns)

The `-o` CSV outputs (MESSAGES and STATS) carry three distribution-shape statistics alongside the percentile columns, enabling characterization of a latency distribution's *shape* — not just its quantile values:

| Column | Range | Interpretation |
|---|---|---|
| `skewness` | typically -3 to +3 | Distribution asymmetry. 0 = symmetric (e.g. Gaussian); positive = right tail heavier (typical for latencies); negative = left tail heavier. |
| `kurtosis` | typically -2 to ~30 | Excess kurtosis (normal = 0). Positive = heavier tails than a Gaussian; high values (> 10) indicate extreme outliers dominate. |
| `bimodality_coef` | 0 to 1 | Sarle's bimodality coefficient. **Values > 5/9 ≈ 0.555 flag suspect multimodal distributions** (e.g. cache-hit vs. cache-miss populations within a single API). |

Sample-size requirements:
- All three statistics require `n ≥ 4`; emitted blank otherwise (BC denominator requires `n > 3`).
- `bimodality_coef` is a *screening* statistic, not a test. At `n < 100` small-sample noise can produce false positives — treat low-sample bimodality flags as exploratory.
- `p9999` is meaningful at `n ≥ ~100,000`; below that, it collapses toward `max`.
- `p99999` is meaningful at `n ≥ ~1,000,000`; below that, it collapses toward `max` and carries no signal independent of `p9999`.

The body percentiles `p5`, `p10`, and `p25` and the precomputed interquartile range `iqr` (= `p75 − p25`) are emitted in both CSV files, completing the body/tail percentile pairing recommended in the Google SRE book.

For detailed explanations of every statistic ltl emits — including interpretation tables, operational use cases, and worked examples — run `ltl --explain <topic>` (e.g. `ltl --explain kurtosis`, `ltl --explain bimodality_coef`, `ltl --explain percentiles`). The full reference is also available on the [Statistics Reference](Statistics-Reference) wiki page. Use `ltl --help statistics` for a one-line index of all statistics, or `ltl --explain` (no argument) for the list of available `--explain` topics.

`--explain` also carries a second kind of content: **analysis techniques**, the investigative moves you make with ltl rather than explanations of a figure it prints. Nineteen techniques in six groups — Time, Population, Shape, Comparison, Load and Correlation — each answering one question, showing what the signal looks like, how to read it and what would falsify the reading, with the worked command. Each group is a page of its own (`ltl --explain population`) listing its techniques. Start at `ltl --explain` for the full table of contents, or go straight to one: `ltl --explain resolution-zoom`, `ltl --explain outcome-isolation`, `ltl --explain timeout-clustering`. The full reference is also available on the [Analysis Techniques Reference](Analysis-Techniques-Reference) wiki page.

### Heatmap

Heatmap mode replaces the per-bucket latency statistics with a color-intensity visualization showing how values are distributed within each time bucket. Where percentile statistics reduce a distribution to a handful of numbers, the heatmap reveals its full shape — bimodal distributions (cache hits vs. misses), shifting modes over time, outlier clustering, and long tails all become visually apparent. Each cell represents a value range, with color intensity proportional to the number of entries falling within that range. Logarithmic bucket boundaries provide resolution across the full range of values, from sub-millisecond to multi-second durations.

| Option | Description |
|--------|-------------|
| `-hm, --heatmap [metric]` | Replace statistics with a color-intensity histogram showing value distribution per time bucket; `--show stats` keeps both (`duration`, `bytes`, `count`, or a `-udm` metric name; UDM names are case-sensitive) |
| `-hmw, --heatmap-width <N>` | Number of columns for the heatmap display (default: 52) |

```bash
# Duration heatmap with 5-minute buckets
ltl -hm duration -bs 5 access.log
# Bytes heatmap with wider display
ltl -hm bytes -hmw 80 access.log
# Count heatmap on a light terminal background
ltl -hm count -lbg access.log
```

### Histogram

Histograms show the overall distribution shape of a metric across the entire time range. Unlike the heatmap which shows how the distribution evolves per time bucket, a histogram aggregates all values into a single chart — making it easy to identify the most common value ranges, spot outliers, and determine whether the distribution is normal, bimodal, or long-tailed. Multiple histograms (duration, bytes, count) can be displayed side by side for simultaneous comparison.

| Option | Description |
|--------|-------------|
| `-hg, --histogram [metric]` | Show an overall distribution histogram after the bar graph (`duration`, `bytes`, `count`, or a `-udm` metric name; UDM names are case-sensitive) |
| `-hgw, --histogram-width <N>` | Histogram width as percentage of terminal (default: 95) |
| `-hgh, --histogram-height <N>` | Histogram height in rows (default: 8) |
| `-hgb, --histogram-buckets <N>` | Override total histogram bucket count (default: 0 = auto-calculate) |

```bash
# Show duration and bytes histograms side by side
ltl -hg duration,bytes access.log
# Taller histogram for more detail
ltl -hg duration -hgh 15 access.log
# All available metric histograms
ltl -hg access.log
```

### User-Defined Metrics

User-defined metrics allow extraction of arbitrary values from log lines using regex patterns or named field matching. Extracted values are tracked across time buckets and displayed as additional bar graph columns alongside the built-in duration, bytes, and count metrics. This enables ad-hoc exploratory analysis of application-specific data — queue depths, row counts, cache sizes, connection pools, or any value that appears in the log — without requiring a dedicated log format parser. Units, aggregation functions, and delta transforms can be specified to control how numeric values are converted, accumulated, and displayed. Counting aggregations work on text tokens too — user IDs, session tokens, exception class names — turning identity-like fields into per-bucket activity metrics (how many distinct users were active, how often the average value repeated) the same way the built-in sessions column does for session IDs.

| Option | Description |
|--------|-------------|
| `-udm, --user-defined-metrics <spec>` | Extract a custom metric from each log line (see format below). Patterns match against the whole raw line, not only the message. A metric that produces nothing is reported after the read, with how its spec was read |
| `-ucm, --udm-csv-message <cols>` | Name the CSV header columns whose values form the message (default: a fixed label) |
| `-ucs, --udm-csv-separator <sep>` | Set the CSV field delimiter, overriding the one detected from the header (comma, semicolon or tab) |

A CSV file read with `-udm` takes its column names from its header row. Its timestamp is a date and time (`YYYY-MM-DD`, then a space or `T` and `HH:MM` with or without seconds and a fraction), optionally in double quotes as ltl's own CSV output writes it, or an epoch number, whose unit is read from its digits before any fraction: 10 for seconds, 13 for milliseconds, 16 for microseconds, 19 for nanoseconds; `-du` names the unit instead. Its dates are read year, month, day, or year, day, month when the file's own rows are real dates only that way. A row whose date cannot exist is not matched; the run says how many such rows it met.

**UDM spec format:** `name[:unit[:function]][:key|:/regex/]`

| Part | Description |
|------|-------------|
| `name` | Metric name and column label — also used as default pattern to match `name=value` or `name: value` when no `key` or `/regex/` is given |
| `unit` | **Time:** `ns`, `us`, `ms`, `s`, `m`, `h`, `d`, `w`, `month`, `year` — **Bytes:** `B`, `kB`, `MB`, `GB`, `TB` are powers of 1000, `KiB`, `MiB`, `GiB`, `TiB` powers of 1024; case does not matter — **Numbers:** `k`/`K`, `M`, `G`, `T` (powers of 1000) — leave empty for raw numbers (`name::max`, not `name:max`). Ignored for counting aggregations |
| `function` | **Aggregations:** `sum` (default), `min`, `max`, `mean` (alias `avg`) — **Counting:** `count`, `distinct` (alias `dcount`, `unique`), `ratio`, `rate`, `drate` — **Transforms:** `delta` (keeps negative differences), `idelta` (drops negative differences, as at a counter reset) — **Combined:** `sum(delta)`, `mean(delta)`, `max(idelta)`, etc. |
| `key` | Token key — builds the default extraction pattern from this token instead of the metric name, so the name stays a pure column label. e.g. `exception_variety::distinct:JavaException` extracts the `JavaException:` token but labels the column `exception_variety`. A fourth field without `/…/` is always a token key and is matched literally |
| `/regex/` | Custom extraction pattern, recognised by its slashes at the end of the spec — `rows:/…/` and `rows:::/…/` read the same (overrides default name/key matching). A capture group narrows the value; without one the whole match is the value. For `sum`, `min`, `max`, `mean`, `delta` and `idelta` the value must be a number written as `42`, `-5`, `+5`, `1.5`, `.5`, `5.`, `1e3` or `1.5E-2`; any other value (`12abc`, ` : 100`, `1,000`, `0x10`, an empty capture) is skipped for that metric, and the lines skipped are reported after the read. Capture the whole value and let it be checked: `/queue size[\s:=]*(\S+)/` skips the separator and captures up to the next space. A narrower capture cuts a value short with no notice: `(\d+)` reads `1` from `1.5` or `1e3`, and `\D*` before the capture drops a minus sign. e.g. for `[Duration 134ms]`: `/\[Duration (\d+)(?:ms\|Ms)\]/` |

**Counting aggregations** count extracted values per time bucket instead of doing arithmetic on them, and fully support text tokens (IDs, usernames, class names). Without a `/regex/`, an extracted value ends at whitespace or any of `,` `;` `"` `'` `]` `)` `&` `?`, so each parameter of a URL query string is counted on its own; percent-encoded characters and `|` stay part of the value:

| Function | Per-bucket value |
|----------|------------------|
| `count` | Number of extracted occurrences |
| `distinct` | Number of unique extracted values |
| `ratio` | Occurrences per unique value — the repetition factor: how many times the average value repeated |
| `rate` | Occurrences per rate unit (see `-ru`; default per-minute) |
| `drate` | Unique values per rate unit (see `-ru`; default per-minute) |

When two metrics share a name, each name gains what tells them apart — its function, then its unit — so `-udm rows -udm rows::delta` labels its columns `rows:sum` and `rows:delta`, and `-udm rows -udm rows:s` labels them `rows` and `rows:s`. Only the parts that differ are added, so a name no other spec uses is always shown exactly as it was written. Two specs that a name cannot tell apart — differing only in the token key or the pattern they extract with — are reported and one is skipped: give them different names. A spec repeated identically is kept once, and the repeat is reported.

A spec that is wrong in a way provable from the spec alone — a function name in the unit slot, a fixed-string pattern under `distinct`, an invalid regex — is reported immediately and that metric is skipped; the run continues. A well-formed metric that produces nothing is reported after the read with how the spec was read (unit, aggregation, extraction method, the compiled pattern), and, when the token key contains regex characters, a hint to wrap it in slashes. A `/regex/` metric some of whose matching lines were skipped because the value is not a number is reported after the read with the lines recorded, the lines skipped and the skipped share. `-V udm-specs` shows the same interpretation and what each metric produced on every run.

Counting metrics ignore the `unit` field and cannot be combined with `delta`/`idelta` transforms. Highlighting — whether by pattern (`-h`) or by numeric criteria (`-hdmin` and friends) — works as it does for the sessions column: highlighted lines contribute to both the bucket total and the highlight value. In the STATS CSV, each counting metric emits one column named `name_function` (e.g. `users_distinct`), with the rate-unit suffix appended for `rate`/`drate` (e.g. `logins_rate_min`); in the MESSAGES CSV, `count` carries per-message occurrences while `distinct`/`ratio`/`rate`/`drate` are blank — unique values are counted per time bucket, not per message.

```bash
# Track max value of a raw numeric field per bucket
ltl -udm "Send-Q::max" app.log
# Track a time-unit metric with delta transform
ltl -udm "busy:ms:sum(delta)" app.log
# Extract a custom metric by regex pattern
ltl -udm "rows:/(\d+) rows processed/" app.log
# A separator sits between the key and the value ("queue size : 22440",
# "queue size=-5", "queue size1.5E-2"): skip it, capture the whole value
ltl -udm "queue::max:/queue size[\s:=]*(\S+)/" app.log
# Count distinct active users per bucket from an identity token,
# with an intention-revealing column label via the token key
ltl -udm "active_users::distinct:U" -udm "actions_per_user::ratio:U" app.log
```

### Thread Pool Activity

Thread pool activity tracking adds columns to the timeline showing, for each matched pool, how many distinct threads wrote at least one line in each time bucket — in an access log, how many threads finished a request. At wide buckets on a busy server every thread finishes at least one request, so the column reads the pool's size whether the server was busy or quiet. At one-minute buckets it follows the request count, and a count falling below what the same request rate produced in the minutes before is threads held by requests that have not yet finished. How much was in flight is read from the duration column: summed duration divided by the bucket's length is the average number of requests in flight. When application logs include thread names (common in Java/Tomcat logs), this provides a view into the concurrency dimension that is otherwise invisible in the log messages themselves; `ltl --explain load-over-time` works through both readings.

| Option | Description |
|--------|-------------|
| `-tpa, --threadpool-activity <regex>` | Track activity over time for threads whose name matches the given pattern. Can be specified multiple times; patterns are combined with OR. |
| `-tpas, --threadpool-activity-summary` | Show a summary of activity across all detected thread pools based on thread names in the log |

```bash
# Track HTTP thread pool activity
ltl -tpa "http-" access.log
# Show a summary of all detected thread pools
ltl -tpas app.log
# Track multiple thread pools
ltl -tpa "http-" -tpa "async-" app.log
```

### Log formats and classification

`ltl --help formats` lists every log format ltl recognises and, for each, whether it is an *event ledger*, how it classifies its lines as successes and failures, and — for a format that writes categories of its own — which categories those are. Detection is automatic per file; `-lf <name>` reads every file as one named format instead.

A format that writes categories of its own states them in the listing: the garbage-collection format's pause kinds, the access family's HTTP status families, a producer's own severity names beside the usual ones. A format that writes only the usual severity names states nothing there. A line whose category is none ltl recognises is not counted — it appears in `LINES READ` and not in `LINES INCLUDED` — and the end of the run names the format, each unrecognised category it produced and how many lines carried it, so the loss is attributed rather than left as a gap between two totals. `-V format-detection` records the same per file under `unregistered_levels`.

A line that begins with a timestamp but that no format recognises is not included either: it appears in `LINES READ` and not in `LINES INCLUDED`, and the end of the run says how many such lines there were and names each file with the first of them, so a dated line that was left out is never left out silently. A garbage-collection log usually has some, because its format reads the pauses and leaves the other lines it writes unread. A line with no timestamp at its start, such as a stack-trace frame or a `Caused by:` line continuing the line before it, is left out without a word. `-V filter-summary` records the count as `lines_unmatched_timestamped`.

A G1 garbage-collection log written through the JVM's unified logging (`-Xlog:gc*`) is read whichever decorations prefix its lines, as long as the wall-clock time (`time` or `utctime`) is among them, and each set is a format of its own name: `java_gc_g1` reads the time with the level and tags, `java_gc_g1_time` the time alone, `java_gc_g1_time_uptime` the time then the uptime, `java_gc_g1_time_level` the time then the level, and `java_gc_g1_time_pid` the time then the process id or thread id. Whatever the decorations, each pause is read once, from the line that carries its heap transition and pause time; the line the JVM writes when the pause starts is not counted. Other combinations of decorations, and logs without the wall-clock time, are not recognised.

An **event ledger** is a format with maximum coverage of the operations it describes: every operation of that kind produces a line, so a rate computed over its lines is a rate over everything that happened (an access log for requests, a garbage-collection log for pauses). A diagnostics log records what a component chose to log, and is not one. The distinction decides whether a success or failure percentage built on the counts can be read at face value — see `ltl --explain classification` and the [Classification Reference](Classification-Reference) wiki page.

Each format carries a classification declaration beside its pattern, field map and time contract. A criterion names a record field (`status_code`, `category_bucket`, `message`, or `line` for the raw text) and a pattern the field's value must match; an outcome lists criteria, any one of which classifies the line; one criterion may name several fields, all of which must match. Three forms exist:

- a format that declares nothing inherits the default — failure: `category_bucket` matches `^(?:ERROR|FATAL|CRITICAL|SEVERE|ALERT|EMERGENCY)$`; success: none;
- a format that declares `none` declines to classify — no success/failure figure can be produced from it;
- a format that declares one or both outcomes replaces the default for each outcome it names.

A line the rules say nothing about is unclassified — neither a success nor a failure. Every line is classified under the rules of the format that recognised it: if the detected format changes part-way through a file, lines after the change follow the new format's rules, the file's event-ledger property follows the new format, and a note names the line and both formats. The totals appear in the run summary as `SUCCESS CLASSIFIED` and `FAILURE CLASSIFIED` rows beneath `LINES INCLUDED`, each with its share of all classified lines (a row is shown only when its outcome was declared by a detected format or observed; the share is omitted when no line was a success, since failures would always read 100%). An `UNCLASSIFIED` row beside them carries the count of lines that matched neither classification, with its share of included lines. On an event-ledger format the timeline shows a success and a failure percentage column per time bucket — successes (or failures) over the bucket's classified lines, unclassified lines outside the ratio — hidden with `-hcl`, or enabled with `-scl` for a format that declares both classifications without being an event ledger (a notice then explains the coverage caveat). The counts also feed `errRate`, the `successes`/`failures` columns of the MESSAGES and STATS CSVs, and the `classification` sub-section of `-V format-detection` (successes, failures, unclassified share, the overall success and failure percentages, `event_ledger_files`, `rule_changes`).

### Verbose output (`-V`)

The `-V` flag emits diagnostic sections describing internal state — effective configuration (CLI + environment), index pre-seed lookups, bin-counter feature state, message-grouping statistics, log-format detection, the compiled format registry, heatmap palette resolution, where each output section started and how many rows it printed, benchmark data. Each section is named and bracketed by `=== <name> ===` / `=== END <name> ===` markers so it can be extracted by `grep`, `sed`, or `awk`.

| Form | Behavior |
|------|----------|
| `-V` (no argument) | Emit all known sections |
| `-V all` | Same as bare `-V` (explicit) |
| `-V list` | Print known section names + descriptions, exit 0 |
| `-V <name>` | Emit only the named section |
| `-V <a>,<b>,<c>` | Emit a comma-separated list of sections |
| `-V <a> -V <b>` | Repeat the flag — equivalent to `-V a,b` |
| `-V <a>,<unknown>` | Stop with an error naming the unknown section |
| `-V <word that is no section>` | The word is read as a file argument and `-V` emits all sections; if it is not a file either, the run stops with an error naming it |

Section names are stable across releases — renames are breaking changes governed by `tests/HARNESS-DESIGN.md`. Discover the current set with `ltl -V list`.

```bash
# Inspect the bin-counter feature state for a run
ltl -V histogram-bin-counters access.log

# Capture benchmark TSV for a regression run
ltl -V benchmark-data access.log

# Capture two sections at once
ltl -V runtime-config,benchmark-data access.log

# Discover the available sections
ltl -V list
```

Section content is governed by per-section stability contracts — additions are non-breaking, renames and removals are breaking. Test harnesses consume these sections; see `tests/HARNESS-DESIGN.md` for the contributor-facing contract.

### Notices

When a run takes a decision on your behalf, finds something in the data that affects the figures, or has a next step to suggest, `ltl` says so in a notices panel, drawn after the progress line and before the timeline. The panel groups the notices by what you do with them:

| Category | How to read it |
|----------|----------------|
| data anomaly | check the source data or the options before trusting the figures |
| figure caveat | the figures cover less than they appear to |
| your options | command usage warnings |
| decision taken for you | what the run did instead of what was asked |
| runtime condition | a condition of the run's environment |
| guidance | a next step worth trying |

Each notice is one row: what it is about, what happened, its evidence after a dot, and what you can do after an arrow. The panel is part of the output, so a run redirected to a file carries it too. A notice never changes the exit code: the run proceeds. A notice about the options themselves (a malformed `-udm`, a deprecated spelling, a value replaced by its default) is shown before the read starts, with the question *Continue with these options?*: **Continue** (`c`, the default) reads the files, **Stop and correct them** (`s`) ends the run so you can fix the command. In a terminal the question appears in a box below the title and waits ten seconds, then continues; any other key stops the countdown, and Esc continues at once. Once answered, the notices and the answer stay in the output, whether the run continues or stops. With no terminal (output redirected or piped) it is printed once, followed by the notices and the answer, and the run continues. `-V notices` lists every notice the run raised.

| Trigger | What you see |
|---------|--------------|
| `--data-model`, `--histogram-data-model`, `--heatmap-data-model`, `--message-stats-data-model`, or `--bucket-stats-data-model` supplied with a value other than `raw` or `bin` | ltl exits with `<flag>: '<value>' is not a valid data model; valid values are 'raw' and 'bin'`. |
| `-g` combined with the bin counter data model on the per-message-key surface (`-mdm bin`, or `-dm bin`) | A figure caveat reports that percentiles on consolidated rows are approximate — the merged messages' histograms are re-projected onto one shared geometry — and points at `-mdm raw` for exact percentiles on those rows. Every other statistic, and every row that was not consolidated, is unaffected. |

To inspect the resolved configuration after a notice, use `-V runtime-config` and read the `command-line` and `environment-variable` sub-sections.

## Environment

The `LTL_CONFIG` environment variable lets you define default options that apply to every run. This is useful for setting site-specific or personal preferences — a preferred bucket size, default exclusion patterns for health checks, light background mode — without typing them on every command. CLI arguments override scalar options from the environment and combine with additive options (filters, metrics, pattern files).

| Variable | Description |
|----------|-------------|
| `LTL_CONFIG` | Default command-line options. Parsed at startup and merged with command-line arguments. CLI values override environment values for scalar options. Additive options (`-i`, `-e`, `-h`, `-ipf`, `-epf`, `-hpf`, `-tpa`, `-udm`, `-ucm`) combine from both sources. |

### Info

Version, help, and diagnostic options.

| Option | Description |
|--------|-------------|
| `-v, --version` | Print the version number and exit |
| `-?, --help [<topic>]` | Show the help screen and exit; naming a topic shows that topic's index: `statistics` (every statistic ltl computes), `formats` (the log formats it recognises and how each classifies successes and failures), `profile` (every -pr mode: the days it keeps, its window and axis, and what its -alt variant changes) or `units` (the units an option taking a count, a byte size or a duration accepts) |
| `-ex, --explain [<topic>]` | Show long-form documentation for a statistic, a visualization, a method (e.g. `classification`) or an analysis technique (e.g. `resolution-zoom`); with no topic, lists available topics |
| `-mem, --memory-usage [debug]` | Display memory consumption statistics after processing completes, including memory that cannot be attributed to any tracked structure; `debug` adds the per-phase memory diagnostics, printed with every memory reading in the `-V memory-usage` section at the end of the run |
| `-t, --timing` | Show the per-stage timing breakdown (detect, parse, accumulate, finalize, render) in the summary |
| `-D, --debug` | Read every file with the standard path, slower on large files: for reproducing a problem, or profiling the run |

## Alternate Names

LogTimeLine uses precise metric names to avoid ambiguity. `duration` explicitly means a time lapse — how long something took. `count` means an amount of work completed in the metrics sense (e.g. rows processed, items returned), distinct from `occurrences` which is the total number of log entries matched. `bytes` means response or payload size. These distinctions matter because imprecise terms like "time" or "size" could refer to different things depending on context.

That said, logtimeline accepts a few alternates, each on the options listed. Built-in metric names match in any case on every option. `time` and `size` are deprecated: they still work for this release, and a notice before the read names the replacement.

| Canonical Name | Alternates | Accepted by |
|---------------|------------|-------------|
| `duration` | `time` (deprecated) | `-so`, `-hm`, `-hg` |
| `bytes` | `size` (deprecated) | `-so` |
| `occurrences` | `total` (deprecated) | `-so` |
| `mean` | `avg` | `-so`, `--explain`, the `-udm` function |
| `distinct` | `dcount`, `unique` | the `-udm` function |
| `stddev` | `std_dev` (deprecated on `-so`), the spelling CSV headers and YAML keys carry | `-so`, `--explain` |

On `-x` and `-d`, `time` is a key written in the line, never the duration metric.
