#!/bin/sh
# Turns one queued transcript file into accepted ADRs, without human sign-off.
#
# Started detached by the adr-capture hook of omp or Claude Code; can also be run by hand:
#   ADR_MEMORY_ADR_DIR=... ADR_MEMORY_SKILL_DIR=... sh extract.sh <transcript.md>
#
# ADR_MEMORY_HARNESS selects the model CLI: omp (default) or claude.
#
# Three model runs, none with tools; this script, not a model, writes every file:
#   1. extract: batch mode of the skill proposes records.
#   2. verify:  verification mode checks each record against the transcript;
#               only records it keeps are written. This replaces the sign-off.
#   3. compress: the compress-adrs skill, if installed, rewrites GUIDELINES.md.
# Runs for one project are serialized by a lock, so two extractors never write
# the same decision twice or supersede the same record concurrently.
set -eu

src="${1:?usage: extract.sh <transcript.md>}"
adr_dir="${ADR_MEMORY_ADR_DIR:?ADR_MEMORY_ADR_DIR is not set}"
skill_dir="${ADR_MEMORY_SKILL_DIR:?ADR_MEMORY_SKILL_DIR is not set}"
state_dir="${ADR_MEMORY_STATE_DIR:-$(dirname "$(dirname "$src")")}"
compress_skill="${ADR_MEMORY_COMPRESS_SKILL:-$(dirname "$skill_dir")/compress-adrs/SKILL.md}"
log="${ADR_MEMORY_LOG:-/dev/null}"
harness="${ADR_MEMORY_HARNESS:-omp}"
case "$harness" in
	omp) model_bin="${ADR_MEMORY_OMP_BIN:-omp}" ;;
	claude) model_bin="${ADR_MEMORY_CLAUDE_BIN:-claude}" ;;
	*) echo "unknown ADR_MEMORY_HARNESS '$harness' (expected omp or claude)" >&2; exit 2 ;;
esac
# The model runs below must not trigger the capture hook themselves.
ADR_MEMORY_CHILD=1
export ADR_MEMORY_CHILD
max_time="${ADR_MEMORY_MAX_TIME:-300}"
today="$(date +%F)"

say() { printf '%s %s\n' "$(date +%FT%T)" "$*" >>"$log"; }

# Claim the file. A second extractor started for the same file finds it gone.
work="$src.work"
mv "$src" "$work" 2>/dev/null || exit 0

tmp="$(mktemp -d)"
lock="$state_dir/lock"
locked=0
cleanup() {
	if [ "$locked" -eq 1 ]; then rm -rf "$lock"; fi
	rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

fail() {
	say "FAILED $(basename "$src"): $*"
	mv "$work" "$src.failed" 2>/dev/null || true
	exit 1
}

# --- lock -------------------------------------------------------------------

mkdir -p "$state_dir"
waited=0
until mkdir "$lock" 2>/dev/null; do
	holder="$(cat "$lock/pid" 2>/dev/null || true)"
	if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
		say "removing stale lock of pid $holder"
		rm -rf "$lock"
		continue
	fi
	if [ "$waited" -ge "$((max_time * 4))" ]; then
		fail "lock held by pid ${holder:-?} for ${waited}s"
	fi
	sleep 5
	waited=$((waited + 5))
done
locked=1
echo "$$" >"$lock/pid"

# --- frontmatter helpers ----------------------------------------------------

# Prints the scalar value of a frontmatter key.
fm_get() {
	awk -v key="$2" '
		NR == 1 && $0 == "---" { fm = 1; next }
		fm && $0 == "---" { exit }
		fm && index($0, key ":") == 1 {
			v = substr($0, length(key) + 2); gsub(/^[ \t"]+|[ \t"]+$/, "", v); print v; exit
		}
	' "$1"
}

# Prints the items of a frontmatter list, inline ([a, b]) or block (- a), one per line.
fm_list() {
	awk -v key="$2" '
		NR == 1 && $0 == "---" { fm = 1; next }
		fm && $0 == "---" { exit }
		fm && index($0, key ":") == 1 {
			v = substr($0, length(key) + 2); inlist = 1
			gsub(/[][]/, "", v); n = split(v, items, ",")
			for (i = 1; i <= n; i++) { x = items[i]; gsub(/^[ \t"\047]+|[ \t"\047]+$/, "", x); if (x != "") print x }
			next
		}
		fm && inlist && /^[ \t]+-/ { x = $0; sub(/^[ \t]+-[ \t]*/, "", x); gsub(/^["\047]+|["\047 \t]+$/, "", x); if (x != "") print x; next }
		{ inlist = 0 }
	' "$1"
}

# Replaces a frontmatter list with the given items (newline-separated in $3).
fm_set_list() {
	items="$(printf '%s\n' "$3" | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }')"
	awk -v key="$2" -v items="$items" '
		NR == 1 && $0 == "---" { fm = 1; print; next }
		fm && $0 == "---" { fm = 0; print; next }
		fm && index($0, key ":") == 1 { print key ": [" items "]"; skip = 1; next }
		fm && skip && /^[ \t]+-/ { next }
		{ skip = 0; print }
	' "$1" >"$1.new" && mv "$1.new" "$1"
}

# Marks an accepted record as superseded by another; changes nothing else.
mark_superseded() {
	awk -v by="$2" '
		NR == 1 && $0 == "---" { fm = 1; print; next }
		fm && $0 == "---" { fm = 0; print; next }
		fm && /^status:/ { print "status: superseded"; print "superseded_by: " by; next }
		!fm && !done && /^Status:/ { print "Status: Superseded by [" by "](" by ")"; done = 1; next }
		{ print }
	' "$1" >"$1.new" && mv "$1.new" "$1"
}

# --- model runs -------------------------------------------------------------

set -- -p --no-session --no-extensions --no-skills --no-rules --no-context-files \
	--no-tools --no-title --max-time "$max_time"
if [ -n "${ADR_MEMORY_MODEL:-}" ]; then
	set -- "$@" --model "$ADR_MEMORY_MODEL"
fi
omp_flags="$*"

# No tools, no MCP servers, nothing saved. --bare would also skip hooks and
# CLAUDE.md, but it only accepts an API key, not a claude.ai login; the hook
# skips itself through ADR_MEMORY_CHILD instead.
claude_run() {
	if [ -n "${ADR_MEMORY_MODEL:-}" ]; then
		"$model_bin" -p --tools "" --strict-mcp-config --no-session-persistence --model "$ADR_MEMORY_MODEL"
	else
		"$model_bin" -p --tools "" --strict-mcp-config --no-session-persistence
	fi
}

# Runs one model call with its output in $1. omp attaches files itself and
# enforces --max-time; claude gets the files inlined on stdin and a watchdog.
call_model() {
	cm_out="$1"
	cm_prompt="$2"
	shift 2
	if [ "$harness" = omp ]; then
		cm_files=""
		for cm_f in "$@"; do cm_files="$cm_files @$cm_f"; done
		# shellcheck disable=SC2086 # flags and @-files contain no spaces (temp dir paths).
		"$model_bin" $omp_flags $cm_files "$cm_prompt" >"$cm_out" 2>>"$log"
		return
	fi
	{
		for cm_f in "$@"; do
			printf '<file name="%s">\n' "$(basename "$cm_f")"
			cat "$cm_f"
			printf '</file>\n\n'
		done
		printf '%s\n' "$cm_prompt"
	} >"$cm_out.in"
	claude_run <"$cm_out.in" >"$cm_out" 2>>"$log" &
	cm_pid=$!
	( sleep "$max_time"; kill "$cm_pid" 2>/dev/null ) &
	cm_watch=$!
	cm_status=0
	wait "$cm_pid" || cm_status=$?
	kill "$cm_watch" 2>/dev/null || true
	return "$cm_status"
}

# run_model <name> <prompt> <file>...: output goes to $tmp/<name>.txt.
# Transient backend drops (ECONNRESET, event-loop drain) are common; retry the whole run.
run_model() {
	rm_name="$1"
	rm_prompt="$2"
	shift 2
	attempts="${ADR_MEMORY_RETRIES:-3}"
	n=1
	while :; do
		if call_model "$tmp/$rm_name.txt" "$rm_prompt" "$@"; then
			return 0
		fi
		if [ "$n" -ge "$attempts" ]; then
			return 1
		fi
		say "$rm_name attempt $n/$attempts failed; retrying in $((n * 5))s"
		sleep "$((n * 5))"
		n=$((n + 1))
	done
}

# One line per existing record, so the model can tell new from known.
{
	echo "Existing decision records (file | title | status | summary):"
	for f in "$adr_dir"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-*.md; do
		[ -f "$f" ] || continue
		title="$(grep -m1 '^# ' "$f" || true)"
		printf '%s | %s | %s | %s\n' "$(basename "$f")" "$title" "$(fm_get "$f" status)" "$(fm_get "$f" summary)"
	done
} >"$tmp/existing-adrs.txt"

cp "$work" "$tmp/transcript.md"
cp "$skill_dir/SKILL.md" "$tmp/capture-decisions.md"
cp "$skill_dir/template.md" "$tmp/template.md"

# --- 1. extract -------------------------------------------------------------

run_model extract "Run the batch mode of the attached capture-decisions instructions on transcript.md. \
Today's date is $today. Use template.md for every record and existing-adrs.txt to recognise \
decisions that are already recorded. Print only what batch mode specifies." \
	"$tmp/capture-decisions.md" "$tmp/template.md" "$tmp/existing-adrs.txt" "$tmp/transcript.md" \
	|| fail "extract run failed"

# Split the output at the marker lines into one file per slug.
mkdir -p "$tmp/parts"
awk -v dir="$tmp/parts" '
	/^=== ADR: .* ===$/ {
		slug = $0
		sub(/^=== ADR: /, "", slug); sub(/ ===$/, "", slug)
		slug = tolower(slug); gsub(/[^a-z0-9]+/, "-", slug); gsub(/^-+|-+$/, "", slug)
		if (slug == "") slug = "untitled"
		if (seen[slug]++) slug = slug "-" seen[slug]
		file = dir "/" slug; open = 1; next
	}
	/^=== END ADR ===$/ { if (open) close(file); open = 0; next }
	open { print > file }
' "$tmp/extract.txt"

if [ -z "$(ls "$tmp/parts")" ]; then
	if grep -q '^NO_DECISIONS$' "$tmp/extract.txt"; then
		say "ok $(basename "$src"): no decisions"
		rm -f "$work"
		exit 0
	fi
	cp "$tmp/extract.txt" "$src.output" 2>/dev/null || true
	fail "output had neither records nor NO_DECISIONS (kept as $(basename "$src").output)"
fi

# --- 2. verify --------------------------------------------------------------

for part in "$tmp/parts"/*; do
	printf '=== ADR: %s ===\n' "$(basename "$part")"
	cat "$part"
	printf '=== END ADR ===\n\n'
done >"$tmp/candidates.md"

run_model verify "Run the verification mode of the attached capture-decisions instructions on \
candidates.md, using transcript.md as the only source of truth and existing-adrs.txt for records \
that already exist. Print only what verification mode specifies." \
	"$tmp/capture-decisions.md" "$tmp/existing-adrs.txt" "$tmp/transcript.md" "$tmp/candidates.md" \
	|| fail "verify run failed"

# --- write accepted records -------------------------------------------------

mkdir -p "$adr_dir"
count=0
for part in "$tmp/parts"/*; do
	slug="$(basename "$part")"
	# Anything the verifier did not explicitly keep is dropped.
	if ! grep -qx "KEEP $slug" "$tmp/verify.txt"; then
		reason="$(grep -m1 "^DROP $slug:" "$tmp/verify.txt" | sed "s/^DROP $slug: *//" || true)"
		say "dropped $slug: ${reason:-no verdict}"
		continue
	fi
	if [ "$(head -n1 "$part")" != "---" ]; then
		say "dropped $slug: no frontmatter"
		continue
	fi

	name="$today-$slug.md"
	i=2
	while [ -e "$adr_dir/$name" ]; do
		name="$today-$slug-$i.md"
		i=$((i + 1))
	done

	# Keep only references to records that exist; a superseded target must still be accepted.
	supersedes=""
	for ref in $(fm_list "$part" supersedes); do
		if [ -f "$adr_dir/$ref" ] && [ "$(fm_get "$adr_dir/$ref" status)" = accepted ]; then
			supersedes="$supersedes$ref
"
		else
			say "$name: ignored supersedes $ref (missing or not accepted)"
		fi
	done
	amends=""
	for ref in $(fm_list "$part" amends); do
		if [ -f "$adr_dir/$ref" ]; then
			amends="$amends$ref
"
		else
			say "$name: ignored amends $ref (missing)"
		fi
	done
	fm_set_list "$part" supersedes "$supersedes"
	fm_set_list "$part" amends "$amends"

	cp "$part" "$adr_dir/.$name.tmp"
	mv "$adr_dir/.$name.tmp" "$adr_dir/$name"
	for ref in $supersedes; do
		mark_superseded "$adr_dir/$ref" "$name"
		say "superseded $ref by $name"
	done
	echo "$name" >>"$state_dir/recorded.txt"
	count=$((count + 1))
	say "recorded $name"
done

say "ok $(basename "$src"): $count record(s)"
rm -f "$work"

# --- 3. compress ------------------------------------------------------------
# Records are already written; a failure here is logged, not retried.

[ "$count" -gt 0 ] && [ -f "$compress_skill" ] || exit 0

mkdir -p "$tmp/adrs"
for f in "$adr_dir"/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-*.md; do
	[ -f "$f" ] && cp "$f" "$tmp/adrs/"
done
cp "$compress_skill" "$tmp/compress-adrs.md"

if ! run_model compress "Run the batch mode of the attached compress-adrs instructions on the \
attached ADR files. Print only what batch mode specifies." \
	"$tmp/compress-adrs.md" "$tmp/adrs"/*.md; then
	say "compress run failed; GUIDELINES.md unchanged"
	exit 0
fi

if grep -q '^GUIDELINES_BLOCKED:' "$tmp/compress.txt"; then
	say "GUIDELINES.md unchanged: $(grep -m1 '^GUIDELINES_BLOCKED:' "$tmp/compress.txt")"
	exit 0
fi
awk '
	/^=== GUIDELINES ===$/ { open = 1; next }
	/^=== END GUIDELINES ===$/ { open = 0; next }
	open { print }
' "$tmp/compress.txt" >"$tmp/GUIDELINES.md"
if [ -s "$tmp/GUIDELINES.md" ]; then
	cp "$tmp/GUIDELINES.md" "$adr_dir/.GUIDELINES.md.tmp"
	mv "$adr_dir/.GUIDELINES.md.tmp" "$adr_dir/GUIDELINES.md"
	say "GUIDELINES.md updated"
else
	say "compress output had no GUIDELINES block; GUIDELINES.md unchanged"
fi
