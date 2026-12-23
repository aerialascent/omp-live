// OMP Live: shows in the menu bar what omp is doing, and brings back the answers clicked there.
// install.sh copies this into omp's extensions folder. omp loads it once and runs it again for
// every subagent, in the same process, so everything outside the last function is shared.
import { execFile } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const testing = process.env.OMP_LIVE_DIR;
const home = testing || join(homedir(), "Library/Application Support/OMP Live");
const app = [join(homedir(), "Applications/OMP Live.app"), "/Applications/OMP Live.app"].find(path => existsSync(path));
const sessions = join(home, "sessions");
const answers = join(home, "answers");
const file = join(sessions, `${process.pid}.json`); // One omp, one file. The app deletes it if omp crashes

let main;              // The extension API and context of the chat itself, not of a subagent
let turn;              // What the chat is doing, or nothing if there's nothing to show
let prompt = "";       // What you asked last, the chat's name until omp gives it one
let plan;              // The plan you just approved
let waiting = [];      // Everything that waits for you, oldest first
let agents = new Set(); // Subagents at work
const titles = new Map(); // Of the plans waiting for a yes
let count = 0;
let shown = "";
let updated = 0;
let later, quiet, clicks;

const now = () => Date.now() / 1000;
const plain = (text, most) => {
	const words = String(text ?? "").split(/\s+/).filter(Boolean).join(" ");
	return words.length > most ? `${words.slice(0, most - 1)}…` : words;
};

/** Writes down what's going on. The app looks at the file as soon as it changes. */
function save() {
	clearTimeout(later);
	later = undefined;
	const open = waiting.find(item => item.ask) ?? waiting[0];
	if (!turn && !open) return clear();

	const phase = open ? "question" : turn.phase;
	// Only real changes count, or two busy chats would keep taking the pill from each other
	const key = [phase, turn?.start, open?.id].join();
	if (key !== shown) updated = now();
	if (key !== shown && phase !== "done") wake();
	shown = key;

	const tokens = turn ? turn.tokens + writing() : 0;
	const record = {
		phase,
		updated,
		// Seconds it stays up, 0 = until something changes. A reply that ends in a question stops asking after a while
		ttl: open || phase === "working" ? 0 : phase === "done" ? 30 : 600,
		pid: process.pid,
		start: turn?.start ?? open.asked,
		name: plain(main?.ctx.sessionManager.getSessionName?.() || prompt, 48) || "New chat",
		model: modelName(),
		effort: effortName(),
		tokens,
		guessing: tokens > (turn?.tokens ?? 0),
		agents: agents.size,
		ask: open?.ask ? { id: open.id, questions: open.ask } : null,
		asked: open?.asked ?? 0,
	};
	mkdirSync(sessions, { recursive: true, mode: 0o700 });
	writeFileSync(`${file}.new`, JSON.stringify(record), { mode: 0o600 });
	renameSync(`${file}.new`, file); // In one go, so the app never reads half a file
}

function clear() {
	clearTimeout(later);
	later = undefined;
	shown = "";
	rmSync(file, { force: true });
}

/** Starts the app if it isn't running. */
function wake() {
	if (testing || !app) return;
	execFile("/usr/bin/pgrep", ["-xq", "OMP Live"], error => {
		if (error) execFile("/usr/bin/open", ["-g", app, "--args", "--quiet"], () => {}); // Quiet = no settings window
	});
}

/** "Claude Opus 5.6" is just "Opus 5.6" here, there isn't much room. */
const modelName = () => plain((main?.ctx.model?.name || main?.ctx.model?.id || "").replace(/^(Anthropic: )?Claude /, ""), 40);

function effortName() {
	const level = main?.pi.getThinkingLevel?.() ?? "";
	if (!level || level === "off" || level === "inherit") return "";
	return level === "xhigh" ? "xHigh" : level[0].toUpperCase() + level.slice(1);
}

/** The reply being written has no final count yet. About four letters make a token. */
const writing = () => (turn?.phase === "working" ? Math.max(turn.counted, Math.round(turn.letters / 4)) : 0);

function begin() {
	turn = { phase: "working", start: now(), tokens: 0, letters: 0, counted: 0, resting: false };
}

function finish(phase) {
	clearTimeout(quiet);
	if (!turn) return;
	turn.phase = phase;
	turn.resting = false;
	save();
}

/** The reply is finished, but subagents may still be going. omp usually picks the work up again after them. */
function rest() {
	clearTimeout(quiet);
	if (!turn?.resting || agents.size) return;
	quiet = setTimeout(safely(() => turn?.resting && !agents.size && finish("done")), 3000);
	quiet.unref?.();
}

/** Puts a question on the pill. "answer" gets the picks and returns false if omp didn't take them. */
function wait(key, ask, answer) {
	waiting.push({ key, id: `${process.pid}-${Date.now()}-${++count}`, ask, answer, asked: now() });
	save();
	if (clicks || !ask) return;
	clicks = setInterval(safely(look), 200);
	clicks.unref?.();
}

function settle(key) {
	const item = waiting.find(item => item.key === key);
	if (!item) return;
	waiting = waiting.filter(other => other !== item);
	if (!waiting.some(item => item.ask)) { clearInterval(clicks); clicks = undefined; }
	rmSync(join(answers, `${item.id}.json`), { force: true });
	save();
}

/** The app saves the answer to a question as a list of picks for each part of it. */
function look() {
	for (const item of [...waiting]) {
		const path = join(answers, `${item.id}.json`);
		if (!item.ask || !existsSync(path)) continue;
		let picks;
		try { picks = JSON.parse(readFileSync(path, "utf8")); } catch {}
		const fits = Array.isArray(picks) && picks.length === item.ask.length && picks.every((list, index) =>
			Array.isArray(list) && list.length > 0 && list.every(pick => typeof item.ask[index].options[pick] === "string"));
		if (fits && item.answer(picks) !== false) {
			settle(item.key);
		} else {
			// Leave it to the terminal
			item.ask = null;
			rmSync(path, { force: true });
			save();
		}
	}
}

/** Nothing in here may ever get in omp's way. */
const safely = run => (...args) => {
	try { run(...args); } catch {}
};

/** Lets the pill answer omp's forms. Whoever is first wins, and the other one closes. */
function shareForms(ui) {
	const shared = Object.hasOwn(ui, "formDialog") ? ui : Object.getPrototypeOf(ui);
	const real = shared?.formDialog;
	if (typeof real !== "function" || real.sharedWithPill) return;
	shared.formDialog = function (html, options) {
		const stop = new AbortController();
		const signal = options?.signal ? AbortSignal.any([options.signal, stop.signal]) : stop.signal;
		const inTerminal = real.call(this, html, { ...options, signal });
		const key = Symbol("form");
		let over = false;
		const inPill = new Promise(done => {
			formQuestions(html).catch(() => undefined).then(safely(form => {
				if (!over) wait(key, form?.ask ?? null, picks => done({ data: form.data(picks) }));
			}));
		});
		const end = safely(() => { over = true; settle(key); });
		return Promise.race([inTerminal, inPill]).then(
			answer => { end(); stop.abort(); inTerminal.catch(() => {}); return answer; },
			error => { end(); throw error; },
		);
	};
	shared.formDialog.sharedWithPill = true;
}

/** Turns a form into questions for the pill, if all of it can be answered with a few buttons. */
async function formQuestions(html) {
	const { parseHtmlForm, spansText } = await import("@oh-my-pi/pi-coding-agent/tools/html-form/parse");
	const { choiceValue, defaultFormData, fieldQuestions } = await import("@oh-my-pi/pi-coding-agent/tools/html-form/data");
	const form = parseHtmlForm(html);
	const fields = form.fields.filter(field => field.name);
	const easy = field => field.kind === "choice" && field.options.length > 0 && field.options.length <= 6
		&& !field.options.some(option => option.disabled);
	if (!fields.length || fields.length > 6 || form.cards?.length || !fields.every(easy)) return;

	const titles = fieldQuestions(form);
	const single = field => field.multi && field.options.length === 1;
	const ask = fields.map(field => {
		const text = plain(titles.get(field) || field.name, 300);
		const options = field.options.map((option, index) => plain(spansText(option.label) || option.value, 80) || `${index + 1}`);
		if (!single(field)) return { text, options, multi: field.multi };
		// One lonely checkbox is a yes or no question
		return { text: text === options[0] ? text : `${text}: ${options[0]}`, options: ["Yes", "No"], multi: false };
	});
	const data = picks => {
		const all = defaultFormData(form);
		fields.forEach((field, index) => {
			const ticked = single(field) ? (picks[index][0] === 0 ? [0] : []) : picks[index];
			const value = choiceValue(field, new Set(ticked));
			if (value === undefined) delete all[field.name];
			else all[field.name] = value;
		});
		return all;
	};
	return { ask, data };
}

/** Yes or no to a command or edit. Only with buttons if all of what you'd allow fits on the pill. */
function approval(event, ctx) {
	const id = event.approvalId ?? event.toolCallId;
	const text = event.prompt?.full ?? "";
	const whole = text && text.length <= 280 && (!event.prompt.shellCommand || text.includes(event.prompt.shellCommand));
	if (!event.answerable || !whole || typeof ctx.resolveToolApproval !== "function") return wait(id, null);
	const choices = [["Approve", "once"], ["Deny", "deny"]];
	if (event.prompt.session) choices.splice(1, 0, [plain(event.prompt.session, 80), "session"]);
	wait(id, [{ text, options: choices.map(choice => choice[0]), multi: false }],
		picks => ctx.resolveToolApproval(id, choices[picks[0][0]][1]));
}

function planReview(event, ctx) {
	const id = event.reviewId;
	titles.set(id, plain(event.title, 200));
	// Changing the plan takes words, and saving it leaves the question open
	const choices = (event.options ?? []).filter(option => !option.disabled && option.id !== "refine" && option.id !== "save");
	if (!choices.length || typeof ctx.resolvePlanReview !== "function") return wait(id, null);
	wait(id, [{ text: `The plan is ready: ${plain(event.title, 200)}`, options: choices.map(option => plain(option.label, 80)), multi: false }],
		picks => ctx.resolvePlanReview(id, choices[picks[0][0]].id));
}

export default function (pi) {
	if (!testing && !app) return; // The app is gone
	const on = (event, run) => pi.on(event, safely((data, ctx) => {
		const sub = ctx.agent?.kind === "sub";
		// Only for chats in a terminal, not for scripts or editors that run omp
		if (!sub && ctx.mode !== "tui") return;
		if (!sub) main = { pi, ctx };
		if (main) run(data, ctx, sub);
	}));
	const reset = () => { turn = undefined; waiting = []; agents.clear(); clearTimeout(quiet); clearInterval(clicks); clicks = undefined; clear(); };

	on("session_start", (_, ctx, sub) => { if (!sub) shareForms(ctx.ui); });
	for (const event of ["session_switch", "session_branch", "session_clear"]) on(event, (_, ctx, sub) => { if (!sub) reset(); });
	on("session_shutdown", (_, ctx, sub) => {
		if (!sub) return reset();
		if (agents.delete(ctx.agent.id)) { save(); rest(); }
	});

	on("before_agent_start", (event, ctx, sub) => {
		if (sub) return;
		prompt = plan ?? event.prompt; // omp starts on a plan with a prompt of its own
		plan = undefined;
		// A message sent while omp is working belongs to the same turn
		if ( (turn?.phase !== "working" || turn.resting)) begin();
	});
	on("agent_start", (_, ctx, sub) => {
		if (sub) agents.add(ctx.agent.id);
		else if (turn?.phase !== "working") begin();
		else turn.resting = false;
		clearTimeout(quiet);
		// A subagent can start its work after the reply is finished
		if (sub && turn?.phase === "done") { turn.phase = "working"; turn.resting = true; }
		save();
	});
	on("agent_end", (event, ctx, sub) => {
		if (sub) {
			if (event.willContinue) return;
			agents.delete(ctx.agent.id);
			if (turn) save();
			return rest();
		}
		if (!turn) return;
		const reply = event.messages?.findLast(message => message.role === "assistant");
		if (event.willContinue && !event.awaitingAsyncWork) return;
		if (reply?.stopReason === "aborted" || reply?.stopReason === "error") {
			turn = undefined; // You stopped it, or it broke. There's nothing to show for it
			return save();
		}
		if (agents.size) { turn.resting = true; return save(); }
		const text = (reply?.content ?? []).filter(part => part.type === "text").map(part => part.text).join("");
		finish(/\?[\s*_)"]*$/.test(text) ? "question" : "done");
	});

	on("message_start", (event, ctx, sub) => {
		if (sub || !turn || event.message?.role !== "assistant") return;
		turn.tokens += writing(); // omp can drop a reply half way and start over
		turn.letters = turn.counted = 0;
	});
	on("message_update", (event, ctx, sub) => {
		if (sub || turn?.phase !== "working") return;
		turn.letters += event.assistantMessageEvent?.delta?.length ?? 0;
		turn.counted = event.message?.usage?.output ?? 0;
		if (later) return;
		later = setTimeout(safely(save), 1000);
		later.unref?.();
	});
	on("message_end", (event, ctx, sub) => {
		if (sub || turn?.phase !== "working" || event.message?.role !== "assistant") return;
		turn.tokens += event.message.usage?.output || writing();
		turn.letters = turn.counted = 0;
		save();
	});

	on("tool_approval_requested", approval);
	on("tool_approval_resolved", event => settle(event.approvalId ?? event.toolCallId));
	on("plan_review_requested", planReview);
	on("plan_review_resolved", event => {
		plan = ["execute", "compact", "keep"].includes(event.choice) ? titles.get(event.reviewId) : undefined;
		titles.delete(event.reviewId);
		settle(event.reviewId);
	});
}
