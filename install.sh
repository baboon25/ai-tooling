#!/bin/sh
set -eu

PROJECT_NAME="ai-tooling"
DEFAULT_ARCHIVE_URL="https://codeload.github.com/baboon25/ai-tooling/tar.gz/refs/heads/main"
ARCHIVE_URL=${AI_TOOLING_ARCHIVE_URL:-$DEFAULT_ARCHIVE_URL}
SOURCE_DIR=${AI_TOOLING_SOURCE_DIR:-}
HARNESS=""
FORCE=0
DRY_RUN=0
TMP_DIR=""

SRC=""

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
  --archive-url URL  Download the repository tarball from another URL.
  --help             Show this help.

Environment:
  AI_TOOLING_ARCHIVE_URL Repository tarball URL override.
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
		--archive-url)
			[ "$#" -gt 1 ] || die "--archive-url requires a URL"
			ARCHIVE_URL=$2
			shift
			;;
		--archive-url=*) ARCHIVE_URL=${1#*=} ;;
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
	for tool in awk sed mkdir cp cmp; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
	done
fi

TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/${PROJECT_NAME}.install.XXXXXX") || die "cannot create a temporary directory"
trap 'rm -rf "$TMP_DIR"' EXIT HUP INT TERM

# Obtain the whole source tree so files are discovered, not listed by hand.
if [ -n "$SOURCE_DIR" ]; then
	SRC=$SOURCE_DIR
else
	command -v tar >/dev/null 2>&1 || die "tar is required"
	archive="$TMP_DIR/source.tar.gz"
	case "$ARCHIVE_URL" in
		file://*) cp "${ARCHIVE_URL#file://}" "$archive" ;;
		*)
			if command -v curl >/dev/null 2>&1; then
				curl -fsSL --retry 3 "$ARCHIVE_URL" -o "$archive"
			elif command -v wget >/dev/null 2>&1; then
				wget -qO "$archive" "$ARCHIVE_URL"
			else
				die "curl or wget is required"
			fi
			;;
	esac
	SRC="$TMP_DIR/src"
	mkdir -p "$SRC"
	tar -xzf "$archive" -C "$SRC" --strip-components=1 || die "cannot extract $ARCHIVE_URL"
fi
[ -d "$SRC/agents" ] && [ -d "$SRC/skills" ] || die "source tree at $SRC has no agents/ or skills/ directory"

# Prints repo-relative paths of regular files under a directory, sorted.
list_files() {
	(cd "$SRC" && find "$1" -type f ! -name '.*' | LC_ALL=C sort)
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
	list_files agents | while IFS= read -r omp_rel; do
		case "$omp_rel" in *.md) ;; *) continue ;; esac
		install_file "$SRC/$omp_rel" "$OMP_HOME/$omp_rel" plain
	done
}

# install_hooks <harness>: copies hooks/<harness>/ to <home>/hooks/. A
# settings.json there is a fragment to merge, not a hook, and is skipped.
install_hooks() {
	hooks_src="hooks/$1"
	hooks_dest=$2
	[ -d "$SRC/$hooks_src" ] || return 0
	list_files "$hooks_src" | while IFS= read -r hook_rel; do
		hook_name=${hook_rel#"$hooks_src"/}
		[ "$hook_name" = settings.json ] && continue
		hook_mode=plain
		case "$hook_name" in *.sh|*.py) hook_mode=executable ;; esac
		install_file "$SRC/$hook_rel" "$hooks_dest/$hook_name" "$hook_mode"
	done
}

# Project config is a starting point the project owns: copy it once, never
# overwrite it, not even with --force.
install_config() {
	config_name=$1
	config_dest=$2
	[ -f "$SRC/$config_name" ] || return 0
	if [ -e "$config_dest" ]; then
		log "kept existing $config_dest"
		return
	fi
	install_file "$SRC/$config_name" "$config_dest" plain
}

# Adds the hook entries of hooks/claude/settings.json to .claude/settings.json,
# keeping everything already there. An entry whose command is already
# registered for that event is not added twice.
merge_claude_settings() {
	fragment="$SRC/hooks/claude/settings.json"
	settings="$CLAUDE_HOME/settings.json"
	[ -f "$fragment" ] || return 0
	if [ "$DRY_RUN" -eq 1 ]; then
		log "would merge hooks into $settings"
		return
	fi
	command -v python3 >/dev/null 2>&1 || {
		log "skipped hooks in $settings: python3 is required; add the entries of hooks/claude/settings.json by hand"
		return
	}
	mkdir -p "$CLAUDE_HOME"
	python3 - "$fragment" "$settings" <<'PY' || die "cannot merge hooks into $settings"
import json, os, sys
fragment_path, settings_path = sys.argv[1], sys.argv[2]
with open(fragment_path) as f:
    fragment = json.load(f)
settings = {}
if os.path.exists(settings_path):
    with open(settings_path) as f:
        settings = json.load(f)
hooks = settings.setdefault("hooks", {})
changed = False
for event, groups in fragment.get("hooks", {}).items():
    existing = hooks.setdefault(event, [])
    known = {h.get("command") for g in existing for h in g.get("hooks", [])}
    for group in groups:
        if all(h.get("command") in known for h in group.get("hooks", [])):
            continue
        existing.append(group)
        changed = True
if changed:
    tmp = settings_path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(settings, f, indent=2)
        f.write("\n")
    os.replace(tmp, settings_path)
print(("updated " if changed else "unchanged ") + settings_path)
PY
}

install_claude_agent() {
	claude_rel=$1
	claude_dest="$CLAUDE_HOME/agents/${claude_rel#agents/}"
	if [ "$DRY_RUN" -eq 1 ]; then
		install_file "" "$claude_dest"
		return
	fi
	claude_src="$SRC/$claude_rel"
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
	list_files skills | while IFS= read -r skill_rel; do
		skill_mode=plain
		case "$skill_rel" in *.sh) skill_mode=executable ;; esac
		install_file "$SRC/$skill_rel" "$skill_root/${skill_rel#skills/}" "$skill_mode"
	done
}

log "Installing $PROJECT_NAME for $HARNESS"
if [ "$HARNESS" = omp ]; then
	install_omp_agents
	install_skills "$OMP_HOME/skills"
	install_hooks omp "$OMP_HOME/hooks"
	install_config adr-memory.json "$OMP_HOME/adr-memory.json"
	log "OMP hooks installed under $OMP_HOME/hooks."
else
	list_files agents | while IFS= read -r rel; do
		case "$rel" in *.md) install_claude_agent "$rel" ;; esac
	done
	install_skills "$CLAUDE_HOME/skills"
	# Claude Code auto-loads every .md in .claude/rules/; it has no RULES.md.
	# Rewrite omp skill invocations (/skill:name) to Claude's (/name).
	rules_transformed="$TMP_DIR/claude-RULES.md"
	sed 's#/skill:\([A-Za-z0-9_-]*\)#/\1#g' "$SRC/RULES.md" > "$rules_transformed"
	install_file "$rules_transformed" "$CLAUDE_HOME/rules/$PROJECT_NAME.md" plain
	install_hooks claude "$CLAUDE_HOME/hooks"
	install_config adr-memory.json "$CLAUDE_HOME/adr-memory.json"
	merge_claude_settings
	log "Claude Code agents, skills, rules and hooks installed under $CLAUDE_HOME."
fi

log "Done. Restart the harness if it does not detect the new files automatically."
