#!/bin/sh
# Turns one queued transcript file into ADR drafts.
#
# Started detached by the adr-capture extension; can also be run by hand:
#   ADR_MEMORY_ADR_DIR=... ADR_MEMORY_DRAFTS_DIR=... ADR_MEMORY_SKILL_DIR=... sh extract.sh <transcript.md>
#
# The model gets no tools. It reads the skill, the template, a listing of the
# existing ADRs and the transcript, and prints drafts between marker lines.
# This script, not the model, writes the files.
set -eu

src="${1:?usage: extract.sh <transcript.md>}"
adr_dir="${ADR_MEMORY_ADR_DIR:?ADR_MEMORY_ADR_DIR is not set}"
drafts_dir="${ADR_MEMORY_DRAFTS_DIR:?ADR_MEMORY_DRAFTS_DIR is not set}"
skill_dir="${ADR_MEMORY_SKILL_DIR:?ADR_MEMORY_SKILL_DIR is not set}"
log="${ADR_MEMORY_LOG:-/dev/null}"
omp_bin="${ADR_MEMORY_OMP_BIN:-omp}"
max_time="${ADR_MEMORY_MAX_TIME:-300}"
today="$(date +%F)"

say() { printf '%s %s\n' "$(date +%FT%T)" "$*" >>"$log"; }

# Claim the file. A second extractor started for the same file finds it gone.
work="$src.work"
mv "$src" "$work" 2>/dev/null || exit 0

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
	say "FAILED $(basename "$src"): $*"
	mv "$work" "$src.failed" 2>/dev/null || true
	exit 1
}

# One line per existing ADR and draft, so the model can tell new from known.
{
	echo "Existing decision records (file | title | status):"
	for f in "$adr_dir"/*.md "$drafts_dir"/*.md; do
		[ -f "$f" ] || continue
		title="$(grep -m1 '^# ' "$f" || true)"
		status="$(grep -m1 -i '^status:' "$f" || true)"
		printf '%s | %s | %s\n' "$(basename "$f")" "$title" "$status"
	done
} >"$tmp/existing-adrs.txt"

cp "$work" "$tmp/transcript.md"
cp "$skill_dir/SKILL.md" "$tmp/capture-decisions.md"
cp "$skill_dir/template.md" "$tmp/template.md"

set -- -p --no-session --no-extensions --no-skills --no-rules --no-context-files \
	--no-tools --no-title --max-time "$max_time"
if [ -n "${ADR_MEMORY_MODEL:-}" ]; then
	set -- "$@" --model "$ADR_MEMORY_MODEL"
fi

prompt="Run the batch mode of the attached capture-decisions instructions on transcript.md. \
Today's date is $today. Use template.md for every draft and existing-adrs.txt to recognise \
decisions that are already recorded. Print only what batch mode specifies."

attempts="${ADR_MEMORY_RETRIES:-3}"
n=1
while :; do
	if "$omp_bin" "$@" \
		"@$tmp/capture-decisions.md" "@$tmp/template.md" "@$tmp/existing-adrs.txt" "@$tmp/transcript.md" \
		"$prompt" >"$tmp/out.txt" 2>>"$log"; then
		break
	fi
	# Transient backend drops (ECONNRESET, event-loop drain) are common; retry the whole run.
	if [ "$n" -ge "$attempts" ]; then
		fail "omp exited with an error after $n attempt(s)"
	fi
	say "omp attempt $n/$attempts failed; retrying in $((n * 5))s"
	sleep "$((n * 5))"
	n=$((n + 1))
done

# Split the output at the marker lines into numbered parts.
mkdir -p "$tmp/parts"
awk -v dir="$tmp/parts" '
	/^=== ADR-DRAFT: .* ===$/ {
		slug = $0
		sub(/^=== ADR-DRAFT: /, "", slug); sub(/ ===$/, "", slug)
		slug = tolower(slug); gsub(/[^a-z0-9]+/, "-", slug); gsub(/^-+|-+$/, "", slug)
		if (slug == "") slug = "untitled"
		n++; file = sprintf("%s/%03d__%s", dir, n, slug); open = 1; next
	}
	/^=== END ADR-DRAFT ===$/ { if (open) close(file); open = 0; next }
	open { print > file }
' "$tmp/out.txt"

count=0
for part in "$tmp/parts"/*; do
	[ -f "$part" ] || continue
	slug="${part##*__}"
	mkdir -p "$drafts_dir"
	target="$drafts_dir/$today-$slug.md"
	i=2
	while [ -e "$target" ] || [ -e "$adr_dir/$(basename "$target")" ]; do
		target="$drafts_dir/$today-$slug-$i.md"
		i=$((i + 1))
	done
	cp "$part" "$target"
	count=$((count + 1))
	say "draft $(basename "$target")"
done

if [ "$count" -eq 0 ] && ! grep -q '^NO_DECISIONS$' "$tmp/out.txt"; then
	cp "$tmp/out.txt" "$src.output" 2>/dev/null || true
	fail "output had neither drafts nor NO_DECISIONS (kept as $(basename "$src").output)"
fi

say "ok $(basename "$src"): $count draft(s)"
rm -f "$work"
