#!/usr/bin/env python3
"""adr-capture for Claude Code: automatic capture of decisions as accepted ADRs.

The Claude Code counterpart of hooks/omp/post/adr-capture.ts. Registered as a
command hook for three events (see settings.json next to this file):

  PreCompact, SessionEnd  queue the not-yet-processed part of the transcript
                          and start a detached extract.sh (capture-decisions).
  SessionStart            restart left-behind and failed extractions, and tell
                          the user which ADRs were recorded since last time.

Inactive unless `.claude/adr-memory.json` (or `.omp/adr-memory.json`) is found
in the session working directory or one of its parents. Standard library only.
A hook must never break the session: every error is swallowed and logged.
"""
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

CONFIG_NAMES = (Path(".claude") / "adr-memory.json", Path(".omp") / "adr-memory.json")
CHILD_ENV = "ADR_MEMORY_CHILD"
# Text the harness injects into user turns; it is not something the user said.
INJECTED = re.compile(
    r"<(system-reminder|ide_[a-z_]+|command-[a-z-]+|local-command-[a-z-]+)>.*?</\1>", re.S
)


class Resolved:
    def __init__(self, root: Path, config: dict):
        self.root = root
        self.config = config
        self.adr_dir = (root / config["adrDir"]).resolve()
        self.base = root / ".claude" / "adr-memory"
        self.state_dir = self.base / "state"
        self.queue_dir = self.base / "queue"
        self.log_file = self.base / "extract.log"
        self.skill_dir = self._find_skill_dir()

    def _find_skill_dir(self):
        runner = self.config.get("runner")
        candidates = [
            (self.root / runner).parent if runner else None,
            self.root / ".claude" / "skills" / "capture-decisions",
            Path.home() / ".claude" / "skills" / "capture-decisions",
        ]
        for d in candidates:
            if d and (d / "extract.sh").is_file():
                return d
        return None

    def ensure_dirs(self):
        for d in (self.state_dir, self.queue_dir):
            d.mkdir(parents=True, exist_ok=True)
        ignore = self.base / ".gitignore"
        if not ignore.exists():
            ignore.write_text("*\n")


def resolve(cwd: str):
    d = Path(cwd).resolve()
    while True:
        for name in CONFIG_NAMES:
            f = d / name
            if f.is_file():
                config = json.loads(f.read_text())
                if not isinstance(config.get("adrDir"), str) or not config["adrDir"]:
                    raise ValueError(f'{f}: "adrDir" is required')
                return Resolved(d, config)
        if d.parent == d:
            return None
        d = d.parent


def text_of(content) -> str:
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    parts = [
        b["text"]
        for b in content
        if isinstance(b, dict) and b.get("type") == "text" and isinstance(b.get("text"), str)
    ]
    return "\n\n".join(p for p in parts if p.strip())


def read_entries(transcript_path: str) -> list:
    """Main-thread user and assistant messages; tool calls, results and thinking are left out."""
    entries = []
    with open(transcript_path, encoding="utf-8") as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if e.get("type") not in ("user", "assistant"):
                continue
            if e.get("isSidechain") or e.get("isMeta") or e.get("isCompactSummary"):
                continue
            if not isinstance(e.get("message"), dict) or not e.get("uuid"):
                continue
            entries.append(e)
    return entries


def render(entries: list, max_assistant_chars: int) -> list:
    turns = []
    for e in entries:
        role = e["message"].get("role") or e["type"]
        text = text_of(e["message"].get("content"))
        if role == "user":
            text = INJECTED.sub("", text)
        text = text.strip()
        if not text:
            continue
        if role == "assistant" and len(text) > max_assistant_chars:
            text = text[:max_assistant_chars] + "\n\n[... assistant message cut ...]"
        turns.append(f"## {'User' if role == 'user' else 'Assistant'}\n\n{text}\n")
    return turns


def chunk(turns: list, max_chars: int) -> list:
    chunks, current = [], ""
    for turn in turns:
        if current and len(current) + len(turn) > max_chars:
            chunks.append(current)
            current = ""
        current += turn + "\n"
    if current:
        chunks.append(current)
    return chunks


def delta(entries: list, cursor):
    """Entries after the cursor; falls back to timestamps when the cursor entry is gone."""
    if not cursor:
        return entries
    for i, e in enumerate(entries):
        if e["uuid"] == cursor.get("lastEntryId"):
            return entries[i + 1 :]
    return [e for e in entries if e.get("timestamp", "") > cursor.get("lastTimestamp", "")]


def start_extractor(r: Resolved, queue_file: Path):
    if not r.skill_dir:
        return
    c = r.config
    env = dict(os.environ)
    env.update(
        {
            CHILD_ENV: "1",
            "ADR_MEMORY_HARNESS": "claude",
            "ADR_MEMORY_ADR_DIR": str(r.adr_dir),
            "ADR_MEMORY_SKILL_DIR": str(r.skill_dir),
            "ADR_MEMORY_STATE_DIR": str(r.base),
            "ADR_MEMORY_LOG": str(r.log_file),
            "ADR_MEMORY_MAX_TIME": str(c.get("maxTimeSeconds", 300)),
        }
    )
    if c.get("model"):
        env["ADR_MEMORY_MODEL"] = c["model"]
    subprocess.Popen(
        ["sh", str(r.skill_dir / "extract.sh"), str(queue_file)],
        cwd=r.root,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def capture(r: Resolved, session_id: str, transcript_path: str):
    if not transcript_path or not os.path.isfile(transcript_path):
        return
    entries = read_entries(transcript_path)
    cursor_file = r.state_dir / f"{session_id}.json"
    try:
        cursor = json.loads(cursor_file.read_text())
    except (OSError, ValueError):
        cursor = None
    fresh = delta(entries, cursor)
    if not fresh:
        return

    c = r.config
    turns = render(fresh, c.get("maxAssistantChars", 6000))
    # Too little to decide anything: leave the cursor so the next capture sees
    # these turns together with what follows.
    if not any(t.startswith("## User") for t in turns):
        return
    if sum(len(t) for t in turns) < c.get("minChars", 500):
        return

    r.ensure_dirs()
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H-%M-%S-%f")
    files = []
    for i, text in enumerate(chunk(turns, c.get("maxChars", 150_000))):
        f = r.queue_dir / f"{stamp}-{session_id[:8]}-{i}.md"
        f.write_text(text, encoding="utf-8")
        files.append(f)

    # Advance the cursor only once the queue files exist.
    last = fresh[-1]
    cursor_file.write_text(json.dumps({"lastEntryId": last["uuid"], "lastTimestamp": last.get("timestamp", "")}))
    for f in files:
        start_extractor(r, f)


def orphans(r: Resolved) -> list:
    """Queue files left behind by a session that ended before its extractor ran."""
    cutoff = time.time() - 10 * 60
    try:
        return [f for f in r.queue_dir.glob("*.md") if f.stat().st_mtime < cutoff]
    except OSError:
        return []


def revive_failed(r: Resolved):
    """Re-dispatches failed extractions up to maxRetries, then parks them as .giveup."""
    state_file = r.queue_dir / ".retries.json"
    try:
        state = json.loads(state_file.read_text())
    except (OSError, ValueError):
        state = {}
    max_retries = r.config.get("maxRetries", 5)
    for failed in r.queue_dir.glob("*.md.failed"):
        base = failed.name[: -len(".failed")]
        attempts = state.get(base, 0)
        if attempts >= max_retries:
            failed.rename(r.queue_dir / f"{base}.giveup")
            state.pop(base, None)
            continue
        md = r.queue_dir / base
        failed.rename(md)
        os.utime(md)
        state[base] = attempts + 1
        start_extractor(r, md)
    for base in list(state):
        if not any((r.queue_dir / f"{base}{s}").exists() for s in ("", ".failed", ".work")):
            del state[base]
    state_file.write_text(json.dumps(state))


def take_recorded(r: Resolved) -> list:
    """Records written since the last session start; reading them consumes the list."""
    f = r.base / "recorded.txt"
    taken = r.base / f"recorded.txt.{os.getpid()}"
    try:
        # Rename first so an extractor appending right now starts a new list.
        f.rename(taken)
    except OSError:
        return []
    try:
        return [line for line in taken.read_text().splitlines() if line]
    finally:
        taken.unlink(missing_ok=True)


def session_start(r: Resolved):
    if not r.skill_dir:
        print(json.dumps({"systemMessage": "adr-capture: extract.sh of the capture-decisions skill not found"}))
        return
    if r.queue_dir.is_dir():
        for f in orphans(r):
            start_extractor(r, f)
        revive_failed(r)
    recorded = take_recorded(r)
    if recorded:
        where = os.path.relpath(r.adr_dir, r.root)
        print(json.dumps({"systemMessage": f"{len(recorded)} ADR(s) recorded in {where}: {', '.join(recorded)}"}))


def main():
    # The extractor's own `claude -p` run would otherwise capture itself.
    if os.environ.get(CHILD_ENV):
        return
    event = json.load(sys.stdin)
    r = resolve(event.get("cwd") or os.getcwd())
    if not r:
        return
    try:
        name = event.get("hook_event_name")
        if name == "SessionStart":
            session_start(r)
        elif name in ("PreCompact", "SessionEnd"):
            capture(r, event.get("session_id", "unknown"), event.get("transcript_path", ""))
    except Exception as error:  # noqa: BLE001 - a hook must not break the session
        r.ensure_dirs()
        with open(r.log_file, "a") as log:
            log.write(f"{datetime.now().isoformat(timespec='seconds')} hook {name} failed: {error!r}\n")


if __name__ == "__main__":
    try:
        main()
    except Exception:  # noqa: BLE001
        pass
