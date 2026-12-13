/**
 * adr-capture — automatic capture of decisions as accepted ADRs.
 *
 * Before every compaction, on session switch and on shutdown, this extension
 * writes the not-yet-processed part of the conversation to a queue file and
 * starts a detached extractor (extract.sh from the capture-decisions skill).
 * The extractor proposes records, has a second model run verify them against
 * the transcript, and writes the ones that pass as accepted ADRs. Nobody signs
 * them off; version control is the undo. Session start reports what was added.
 *
 * Inactive unless a config file `.omp/adr-memory.json` is found in the session
 * working directory or one of its parents. Everything project-specific lives
 * in that file; this module contains no paths of its own.
 *
 * Verified against @oh-my-pi/pi-coding-agent 18.18.8.
 */
import { spawn } from "node:child_process";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

const CONFIG_NAME = path.join(".omp", "adr-memory.json");
const CHILD_ENV = "ADR_MEMORY_CHILD";

interface Config {
	/** ADR directory, relative to the project root (the directory holding `.omp`). Required. */
	adrDir: string;
	/** Model for the extractor run. Default: omp's own default. */
	model?: string;
	/** Path to extract.sh. Default: looked up in the project and user skill directories. */
	runner?: string;
	/** A delta shorter than this many characters is not worth an extractor run. Default 500. */
	minChars?: number;
	/** Maximum characters per queue file; longer deltas are split. Default 150000. */
	maxChars?: number;
	/** Assistant messages are cut to this many characters. Default 6000. */
	maxAssistantChars?: number;
	/** Seconds the extractor may run. Default 300. */
	maxTimeSeconds?: number;
	/** How many times to re-run a failed extraction before parking it as .giveup. Default 5. */
	maxRetries?: number;
}

interface Resolved {
	root: string;
	config: Config;
	adrDir: string;
	baseDir: string;
	stateDir: string;
	queueDir: string;
	logFile: string;
	skillDir: string | undefined;
}

interface Cursor {
	lastEntryId: string;
	lastTimestamp: string;
}

/** Minimal structural view of a session entry; see session-entries.ts in omp. */
interface EntryLike {
	type: string;
	id: string;
	timestamp: string;
	message?: { role?: string; content?: unknown };
}

function findConfig(start: string): { root: string; config: Config } | undefined {
	let dir = path.resolve(start);
	for (;;) {
		const file = path.join(dir, CONFIG_NAME);
		if (fs.existsSync(file)) {
			const config = JSON.parse(fs.readFileSync(file, "utf8")) as Config;
			if (typeof config.adrDir !== "string" || config.adrDir.length === 0) {
				throw new Error(`${file}: "adrDir" is required`);
			}
			return { root: dir, config };
		}
		const parent = path.dirname(dir);
		if (parent === dir) return undefined;
		dir = parent;
	}
}

function findSkillDir(root: string, config: Config): string | undefined {
	const candidates = [
		config.runner ? path.dirname(path.resolve(root, config.runner)) : undefined,
		path.join(root, ".omp", "skills", "capture-decisions"),
		path.join(os.homedir(), ".omp", "agent", "skills", "capture-decisions"),
	];
	return candidates.find((dir): dir is string => !!dir && fs.existsSync(path.join(dir, "extract.sh")));
}

function resolve(cwd: string): Resolved | undefined {
	const found = findConfig(cwd);
	if (!found) return undefined;
	const { root, config } = found;
	const adrDir = path.resolve(root, config.adrDir);
	const base = path.join(root, ".omp", "adr-memory");
	return {
		root,
		config,
		adrDir,
		baseDir: base,
		stateDir: path.join(base, "state"),
		queueDir: path.join(base, "queue"),
		logFile: path.join(base, "extract.log"),
		skillDir: findSkillDir(root, config),
	};
}

function textOf(content: unknown): string {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	const parts: string[] = [];
	for (const block of content) {
		if (block && typeof block === "object" && (block as { type?: string }).type === "text") {
			const text = (block as { text?: unknown }).text;
			if (typeof text === "string" && text.trim()) parts.push(text);
		}
	}
	return parts.join("\n\n");
}

/**
 * Renders user and assistant text only. Tool calls, tool results and thinking
 * are left out: decisions and their reasons are stated in the dialogue, and
 * tool output is most of a transcript's size.
 */
function render(entries: EntryLike[], maxAssistantChars: number): string[] {
	const turns: string[] = [];
	for (const entry of entries) {
		if (entry.type !== "message" || !entry.message) continue;
		const role = entry.message.role;
		if (role !== "user" && role !== "assistant") continue;
		let text = textOf(entry.message.content).trim();
		if (!text) continue;
		if (role === "assistant" && text.length > maxAssistantChars) {
			text = `${text.slice(0, maxAssistantChars)}\n\n[... assistant message cut ...]`;
		}
		turns.push(`## ${role === "user" ? "User" : "Assistant"}\n\n${text}\n`);
	}
	return turns;
}

function chunk(turns: string[], maxChars: number): string[] {
	const chunks: string[] = [];
	let current = "";
	for (const turn of turns) {
		if (current && current.length + turn.length > maxChars) {
			chunks.push(current);
			current = "";
		}
		current += `${turn}\n`;
	}
	if (current) chunks.push(current);
	return chunks;
}

function readCursor(file: string): Cursor | undefined {
	try {
		return JSON.parse(fs.readFileSync(file, "utf8")) as Cursor;
	} catch {
		return undefined;
	}
}

/** Entries after the cursor. Falls back to timestamps when the cursor entry is not on this branch. */
function delta(entries: EntryLike[], cursor: Cursor | undefined): EntryLike[] {
	if (!cursor) return entries;
	const index = entries.findIndex(entry => entry.id === cursor.lastEntryId);
	if (index >= 0) return entries.slice(index + 1);
	return entries.filter(entry => entry.timestamp > cursor.lastTimestamp);
}

function startExtractor(r: Resolved, queueFile: string): void {
	if (!r.skillDir) return;
	const env: NodeJS.ProcessEnv = {
		...process.env,
		[CHILD_ENV]: "1",
		ADR_MEMORY_ADR_DIR: r.adrDir,
		ADR_MEMORY_STATE_DIR: r.baseDir,
		ADR_MEMORY_SKILL_DIR: r.skillDir,
		ADR_MEMORY_LOG: r.logFile,
		ADR_MEMORY_MAX_TIME: String(r.config.maxTimeSeconds ?? 300),
	};
	if (r.config.model) env.ADR_MEMORY_MODEL = r.config.model;
	const child = spawn("sh", [path.join(r.skillDir, "extract.sh"), queueFile], {
		cwd: r.root,
		detached: true,
		stdio: "ignore",
		env,
	});
	child.on("error", () => {});
	child.unref();
}

/** Queues everything on the branch that no earlier capture has seen, and starts the extractor. */
function capture(ctx: ExtensionContext, entries: EntryLike[]): void {
	const r = resolve(ctx.cwd);
	if (!r || entries.length === 0) return;

	const sessionId = ctx.sessionManager.getSessionId();
	const cursorFile = path.join(r.stateDir, `${sessionId}.json`);
	const fresh = delta(entries, readCursor(cursorFile));
	if (fresh.length === 0) return;

	const turns = render(fresh, r.config.maxAssistantChars ?? 6000);
	const hasUserTurn = turns.some(turn => turn.startsWith("## User"));
	const size = turns.reduce((sum, turn) => sum + turn.length, 0);
	// Too little to decide anything: leave the cursor where it is so the next
	// capture sees these turns together with what follows.
	if (!hasUserTurn || size < (r.config.minChars ?? 500)) return;

	fs.mkdirSync(r.stateDir, { recursive: true });
	fs.mkdirSync(r.queueDir, { recursive: true });

	const stamp = new Date().toISOString().replace(/[:.]/g, "-");
	const files = chunk(turns, r.config.maxChars ?? 150_000).map((text, index) => {
		const file = path.join(r.queueDir, `${stamp}-${sessionId.slice(0, 8)}-${index}.md`);
		fs.writeFileSync(file, text);
		return file;
	});

	// Advance the cursor only once the queue files exist. A crash before this
	// line repeats the delta next time; a crash after it leaves queue files
	// that session_start picks up.
	const last = fresh[fresh.length - 1];
	fs.writeFileSync(cursorFile, JSON.stringify({ lastEntryId: last.id, lastTimestamp: last.timestamp } satisfies Cursor));

	for (const file of files) startExtractor(r, file);
}

/** Records the extractor wrote since the last session start; reading them consumes the list. */
function takeRecorded(r: Resolved): string[] {
	const file = path.join(r.baseDir, "recorded.txt");
	const taken = `${file}.${process.pid}`;
	try {
		// Rename first so an extractor appending right now starts a new list.
		fs.renameSync(file, taken);
	} catch {
		return [];
	}
	try {
		return fs.readFileSync(taken, "utf8").split("\n").filter(Boolean);
	} finally {
		fs.rmSync(taken, { force: true });
	}
}

/** Queue files left behind by a session that ended before its extractor ran. */
function orphans(r: Resolved): string[] {
	try {
		const cutoff = Date.now() - 10 * 60 * 1000;
		return fs
			.readdirSync(r.queueDir)
			.filter(name => name.endsWith(".md"))
			.map(name => path.join(r.queueDir, name))
			.filter(file => fs.statSync(file).mtimeMs < cutoff);
	} catch {
		return [];
	}
}

/** Re-dispatches failed extractor files up to maxRetries, then parks them as .giveup. */
function reviveFailed(r: Resolved): void {
	const stateFile = path.join(r.queueDir, ".retries.json");
	let state: Record<string, number>;
	try {
		state = JSON.parse(fs.readFileSync(stateFile, "utf8")) as Record<string, number>;
	} catch {
		state = {};
	}

	let names: string[];
	try {
		names = fs.readdirSync(r.queueDir);
	} catch {
		return;
	}

	const max = r.config.maxRetries ?? 5;
	for (const name of names.filter(n => n.endsWith(".md.failed"))) {
		const base = name.slice(0, -".failed".length);
		const attempts = state[base] ?? 0;
		const failedPath = path.join(r.queueDir, name);
		if (attempts >= max) {
			try {
				fs.renameSync(failedPath, path.join(r.queueDir, `${base}.giveup`));
			} catch {}
			delete state[base];
			continue;
		}
		const mdPath = path.join(r.queueDir, base);
		try {
			fs.renameSync(failedPath, mdPath);
			const now = new Date();
			fs.utimesSync(mdPath, now, now);
		} catch {
			continue;
		}
		state[base] = attempts + 1;
		startExtractor(r, mdPath);
	}

	for (const base of Object.keys(state)) {
		const gone = !fs.existsSync(path.join(r.queueDir, base))
			&& !fs.existsSync(path.join(r.queueDir, `${base}.failed`))
			&& !fs.existsSync(path.join(r.queueDir, `${base}.work`));
		if (gone) delete state[base];
	}

	try {
		fs.writeFileSync(stateFile, JSON.stringify(state));
	} catch {}
}

export default function adrCapture(pi: ExtensionAPI) {
	// The extractor is itself an omp run. It is started with --no-extensions;
	// this guard covers the case where that flag is ever dropped.
	if (process.env[CHILD_ENV]) return;

	const guarded = (ctx: ExtensionContext, run: () => void) => {
		if (ctx.agent.kind !== "main") return;
		try {
			run();
		} catch (error) {
			pi.logger.warn("adr-capture failed", { error: String(error) });
		}
	};

	pi.on("session_start", (_event, ctx) => {
		guarded(ctx, () => {
			const r = resolve(ctx.cwd);
			if (!r) return;
			if (!r.skillDir) {
				if (ctx.hasUI) ctx.ui.notify("adr-capture: extract.sh of the capture-decisions skill not found", "warning");
				return;
			}
			for (const file of orphans(r)) startExtractor(r, file);
			reviveFailed(r);
			const recorded = takeRecorded(r);
			if (recorded.length > 0 && ctx.hasUI) {
				const where = path.relative(r.root, r.adrDir) || r.adrDir;
				ctx.ui.notify(`${recorded.length} ADR(s) recorded in ${where}: ${recorded.join(", ")}`, "info");
			}
		});
	});

	pi.on("session_before_compact", (event, ctx) => {
		guarded(ctx, () => capture(ctx, event.branchEntries as EntryLike[]));
	});

	pi.on("session_before_switch", (_event, ctx) => {
		guarded(ctx, () => capture(ctx, ctx.sessionManager.getBranch() as EntryLike[]));
	});

	// Two-second budget: capture() only writes small files and starts a detached process.
	pi.on("session_shutdown", (_event, ctx) => {
		guarded(ctx, () => capture(ctx, ctx.sessionManager.getBranch() as EntryLike[]));
	});
}
