#!/bin/sh
set -eu

PROJECT_NAME="ai-tooling"
DEFAULT_BASE_URL="https://raw.githubusercontent.com/baboon25/ai-tooling/main"
BASE_URL=${AI_TOOLING_BASE_URL:-$DEFAULT_BASE_URL}
SOURCE_DIR=${AI_TOOLING_SOURCE_DIR:-}
HARNESS=""
FORCE=0
DRY_RUN=0
TMP_DIR=""

AGENT_FILES="agents/architect.md
agents/chain-discovery.md
agents/grill.md
agents/spec-reviewer.md
agents/standards-reviewer.md
agents/threads-reviewer.md"

SKILL_FILES="skills/capture-decisions/SKILL.md
skills/capture-decisions/template.md
skills/capture-decisions/extract.sh
skills/code-review/SKILL.md
skills/compress-adrs/SKILL.md
skills/grill/SKILL.md
skills/pr-review/SKILL.md"

usage() {
	cat <<'EOF'
Install ai-tooling without cloning the repository.

Usage:
  curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh
  curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh -s -- omp
  curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh -s -- claude

Options:
  omp | claude       Select a harness without prompting.
  --harness NAME     Same as the positional harness argument.
  --force            Overwrite files already installed by another version.
  --dry-run          Print the planned file operations without changing files.
  --base-url URL     Fetch source files from another raw-file base URL.
  --help             Show this help.

Environment:
  AI_TOOLING_BASE_URL   Default source base URL override.
  AI_TOOLING_SOURCE_DIR Read source files from a local checkout (for testing).
  AI_TOOLING_PROJECT_ROOT Install into this project directory (default: current directory).
  AI_TOOLING_OMP_HOME Override the project .omp destination.
  AI_TOOLING_CLAUDE_HOME Override the project .claude destination.
EOF
}

die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

log() {
	printf '%s\n' "$*"
}

normalize_harness() {
	case "$1" in
		omp|oh-my-pi) HARNESS=omp ;;
		claude|claude-code) HARNESS=claude ;;
		*) die "unknown harness '$1' (expected omp or claude)" ;;
	esac
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		omp|oh-my-pi|claude|claude-code)
			[ -z "$HARNESS" ] || die "harness selected more than once"
			normalize_harness "$1"
			;;
		--harness)
			[ "$#" -gt 1 ] || die "--harness requires omp or claude"
			[ -z "$HARNESS" ] || die "harness selected more than once"
			normalize_harness "$2"
			shift
			;;
		--harness=*)
			[ -z "$HARNESS" ] || die "harness selected more than once"
			normalize_harness "${1#*=}"
			;;
		--base-url)
			[ "$#" -gt 1 ] || die "--base-url requires a URL"
			BASE_URL=$2
			shift
			;;
		--base-url=*) BASE_URL=${1#*=} ;;
		--force|-f) FORCE=1 ;;
		--dry-run) DRY_RUN=1 ;;
		--help|-h) usage; exit 0 ;;
		*) die "unknown argument '$1' (use --help for usage)" ;;
	esac
	shift
done

if [ -z "$HARNESS" ]; then
	if [ -r /dev/tty ]; then
		printf 'Choose a harness:\n  1) omp\n  2) claude\nSelection [1-2]: ' > /dev/tty
		IFS= read -r selection < /dev/tty || selection=
		case "$selection" in
			1|omp) HARNESS=omp ;;
			2|claude|claude-code) HARNESS=claude ;;
			*) die "choose 1 for omp or 2 for claude" ;;
		esac
	else
		die "no interactive terminal; pass omp or claude as an argument"
	fi
fi

if [ -n "${AI_TOOLING_PROJECT_ROOT:-}" ]; then
	PROJECT_ROOT=$AI_TOOLING_PROJECT_ROOT
else
	PROJECT_ROOT=$(pwd)
fi
OMP_HOME=${AI_TOOLING_OMP_HOME:-$PROJECT_ROOT/.omp}
CLAUDE_HOME=${AI_TOOLING_CLAUDE_HOME:-$PROJECT_ROOT/.claude}

if [ "$DRY_RUN" -eq 0 ]; then
	command -v awk >/dev/null 2>&1 || die "awk is required"
	command -v mkdir >/dev/null 2>&1 || die "mkdir is required"
	command -v cp >/dev/null 2>&1 || die "cp is required"
	command -v cmp >/dev/null 2>&1 || die "cmp is required"
	if [ -z "$SOURCE_DIR" ] && [ "${BASE_URL#file://}" = "$BASE_URL" ]; then
		if command -v curl >/dev/null 2>&1; then
			FETCHER=curl
		elif command -v wget >/dev/null 2>&1; then
			FETCHER=wget
		else
			die "curl or wget is required"
		fi
	else
		FETCHER=local
	fi
	TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/${PROJECT_NAME}.install.XXXXXX") || die "cannot create a temporary directory"
	trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM
fi

fetch_file() {
	fetch_rel=$1
	fetch_dest=$2
	mkdir -p "$(dirname "$fetch_dest")"
	if [ -n "$SOURCE_DIR" ]; then
		cat "$SOURCE_DIR/$fetch_rel" > "$fetch_dest"
		return
	fi
	case "$BASE_URL" in
		file://*) cat "${BASE_URL#file://}/$fetch_rel" > "$fetch_dest" ;;
		*)
			case "$FETCHER" in
				curl) curl -fsSL --retry 3 "$BASE_URL/$fetch_rel" -o "$fetch_dest" ;;
				wget) wget -qO "$fetch_dest" "$BASE_URL/$fetch_rel" ;;
				*) die "internal error: unknown fetcher" ;;
			esac
			;;
	esac
}

install_file() {
	install_src=$1
	install_dest=$2
	install_mode=${3:-plain}
	if [ "$DRY_RUN" -eq 1 ]; then
		log "would install $install_dest"
		return
	fi
	mkdir -p "$(dirname "$install_dest")"
	if [ -e "$install_dest" ] && cmp -s "$install_src" "$install_dest"; then
		log "unchanged $install_dest"
		return
	fi
	if [ -e "$install_dest" ] && [ "$FORCE" -ne 1 ]; then
		die "$install_dest already exists and differs; rerun with --force to overwrite"
	fi
	install_tmp="$install_dest.tmp.$$"
	cp "$install_src" "$install_tmp"
	mv "$install_tmp" "$install_dest"
	if [ "$install_mode" = executable ]; then
		chmod 755 "$install_dest"
	fi
	log "installed $install_dest"
}

install_omp_agents() {
	for omp_rel in $AGENT_FILES; do
		if [ "$DRY_RUN" -eq 1 ]; then
			install_file "" "$OMP_HOME/agents/${omp_rel#agents/}"
		else
			omp_src="$TMP_DIR/$omp_rel"
			fetch_file "$omp_rel" "$omp_src"
			install_file "$omp_src" "$OMP_HOME/agents/${omp_rel#agents/}" plain
		fi
	done
}

install_claude_agent() {
	claude_rel=$1
	claude_dest="$CLAUDE_HOME/agents/${claude_rel#agents/}"
	if [ "$DRY_RUN" -eq 1 ]; then
		install_file "" "$claude_dest"
		return
	fi
	claude_src="$TMP_DIR/$claude_rel"
	fetch_file "$claude_rel" "$claude_src"
	claude_transformed="$TMP_DIR/claude-${claude_rel#agents/}"
	awk '
		NR == 1 && $0 == "---" { frontmatter = 1; print; next }
		frontmatter && $0 == "---" { frontmatter = 0; print; next }
		frontmatter && $0 ~ /^model:[[:space:]]/ { next }
		frontmatter && $0 ~ /^read-summarize:[[:space:]]/ { next }
		frontmatter && $0 == "tools: [read, grep, glob, bash]" {
			print "tools: Read, Grep, Glob, Bash"
			next
		}
		{ print }
	' "$claude_src" > "$claude_transformed"
	install_file "$claude_transformed" "$claude_dest" plain
}

install_skills() {
	skill_root=$1
	for skill_rel in $SKILL_FILES; do
		skill_dest="$skill_root/${skill_rel#skills/}"
		if [ "$DRY_RUN" -eq 1 ]; then
			install_file "" "$skill_dest" plain
		else
			skill_src="$TMP_DIR/$skill_rel"
			fetch_file "$skill_rel" "$skill_src"
			skill_mode=plain
			[ "$skill_rel" = "skills/capture-decisions/extract.sh" ] && skill_mode=executable
			install_file "$skill_src" "$skill_dest" "$skill_mode"
		fi
	done
}

log "Installing $PROJECT_NAME for $HARNESS"
if [ "$HARNESS" = omp ]; then
	install_omp_agents
	install_skills "$OMP_HOME/skills"
	if [ "$DRY_RUN" -eq 1 ]; then
		install_file "" "$OMP_HOME/hooks/post/adr-capture.ts" plain
	else
		hook_src="$TMP_DIR/hooks/post/adr-capture.ts"
		fetch_file "hooks/post/adr-capture.ts" "$hook_src"
		install_file "$hook_src" "$OMP_HOME/hooks/post/adr-capture.ts" plain
	fi
	log "OMP hook installed under $OMP_HOME/hooks/post."
	log "ADR capture remains project-configured; provide <project>/.omp/adr-memory.json to enable it."
else
	for rel in $AGENT_FILES; do
		install_claude_agent "$rel"
	done
	install_skills "$CLAUDE_HOME/skills"
	log "Claude Code agents and skills installed under $CLAUDE_HOME."
	log "Skipped hooks/post/adr-capture.ts: it is an OMP extension, not a Claude Code command hook."
fi

log "Done. Restart the harness if it does not detect the new files automatically."
