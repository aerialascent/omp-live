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
		ttl: phase === "done" ? 30 : 0, // Seconds it stays up, 0 = until something changes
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

/** omp answers some questions by itself, or goes straight on with something else. That shouldn't flash by. */
function saveSoon() {
	clearTimeout(later);
	later = setTimeout(safely(save), 200);
	later.unref?.();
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

function finish() {
	clearTimeout(quiet);
	if (!turn) return;
	turn.phase = "done";
	turn.resting = false;
	save();
}

/** The reply is finished, but subagents may still be going. omp usually picks the work up again after them. */
function rest() {
	clearTimeout(quiet);
	if (!turn?.resting || agents.size) return;
	quiet = setTimeout(safely(() => turn?.resting && !agents.size && finish()), 3000);
	quiet.unref?.();
}

const newId = () => `${process.pid}-${Date.now()}-${++count}`;

/** All the app wants to know about a question. It counts on every part being there. */
const question = known => ({
	text: "", options: [], multi: false, picked: [], other: false, optional: false, start: "", hint: "", long: false, ...known,
});

/**
 * Puts questions on the pill, or just that omp waits for you if "ask" is empty. "answer" gets what the app
 * sent back. It returns false if omp didn't take it, or a list of questions to ask again.
 */
function wait(key, ask, answer) {
	waiting.push({ key, id: newId(), ask, answer, asked: now() });
	saveSoon();
	if (clicks || !ask) return;
	clicks = setInterval(safely(look), 200);
	clicks.unref?.();
}

/** Asks for one of a few choices. Each has a label and what omp calls it. */
const choose = (key, text, choices, take) => wait(key, [question({ text, options: choices.map(([label]) => label) })],
	([{ picks }]) => picks.length === 1 && take(choices[picks[0]][1]));

function settle(key) {
	const item = waiting.find(item => item.key === key);
	if (!item) return;
	waiting = waiting.filter(other => other !== item);
	if (!waiting.some(item => item.ask)) { clearInterval(clicks); clicks = undefined; }
	rmSync(join(answers, `${item.id}.json`), { force: true });
	saveSoon();
}

/** The app saves an answer as a list with { picks, text } for each question. */
function look() {
	const fits = (reply, asked) => typeof reply.text === "string" && (asked.multi || reply.picks.length <= 1)
		&& reply.picks.every(pick => typeof asked.options[pick] === "string");
	for (const item of [...waiting]) {
		const path = join(answers, `${item.id}.json`);
		if (!item.ask || !existsSync(path)) continue;
		let next = false;
		try {
			const replies = JSON.parse(readFileSync(path, "utf8"));
			if (replies.length === item.ask.length && replies.every((reply, index) => fits(reply, item.ask[index]))) next = item.answer(replies);
		} catch {}
		rmSync(path, { force: true });
		if (next !== false && !Array.isArray(next)) {
			settle(item.key);
			continue;
		}
		// Ask again, or leave it to the terminal if the answer made no sense
		Object.assign(item, { ask: next || null, id: newId(), asked: now() });
		save();
	}
}

/** Nothing in here may ever get in omp's way. */
const safely = run => (...args) => {
	try { run(...args); } catch {}
};

/** Has the pill join in when omp opens something in the terminal that waits for you. */
function shareDialogs(ui) {
	const shared = Object.hasOwn(ui, "formDialog") ? ui : Object.getPrototypeOf(ui);
	const change = (name, wrap) => {
		const real = Object.getOwnPropertyDescriptor(shared, name)?.value;
		if (typeof real === "function" && !real.sharedWithPill) shared[name] = Object.assign(wrap(real), { sharedWithPill: true });
	};
	for (const name of ["formDialog", "declinableFormDialog"]) change(name, shareForm); // The second is for MCP servers, since omp 19.8
	for (const name of ["select", "searchSelect", "confirm", "input", "editor", "askDialog"]) change(name, showDialog);
}

/** Lets the pill answer a form too. Whoever is first wins, and the other one closes. */
const shareForm = real => function (html, options) {
	const stop = new AbortController();
	const signal = options?.signal ? AbortSignal.any([options.signal, stop.signal]) : stop.signal;
	const inTerminal = real.call(this, html, { ...options, signal });
	const key = Symbol("form");
	let over = false;
	const inPill = new Promise(done => {
		formQuestions(html).catch(() => undefined).then(safely(form => {
			if (over) return;
			wait(key, form?.ask ?? null, replies => {
				const again = form.take(replies);
				if (again.length) return again;
				done({ data: form.data });
			});
		}));
	});
	const end = safely(() => { over = true; settle(key); });
	return Promise.race([inTerminal, inPill]).then(
		answer => { end(); stop.abort(); inTerminal.catch(() => {}); return answer; },
		error => { end(); throw error; },
	);
};

/** Other dialogs only have an answer in the terminal, so the pill just says that omp waits for you. */
const showDialog = real => function (...args) {
	const answer = real.apply(this, args);
	if (turn?.phase !== "working") return answer; // You opened it yourself
	const key = Symbol("dialog");
	const end = safely(() => settle(key));
	safely(wait)(key, null);
	Promise.resolve(answer).then(end, end);
	return answer;
};

/** Turns a form into questions, or nothing if you'd have to see the form itself to answer it. */
async function formQuestions(html) {
	const { parseHtmlForm, spansText } = await import("@oh-my-pi/pi-coding-agent/tools/html-form/parse");
	const {
		cardContext, cardQuestion, choiceValue, defaultFormData, fieldContexts, fieldError, fieldQuestions, formContext, textValue,
	} = await import("@oh-my-pi/pi-coding-agent/tools/html-form/data");
	const form = parseHtmlForm(html);
	const cards = (form.cards ?? []).filter(card => card.name); // Only since omp 19.8
	const fields = form.fields.filter(field => field.name && (field.kind === "text" || field.options.some(option => !option.disabled)));
	const drawn = block => ["image", "svg", "mermaid"].includes(block.kind);
	if ([...form.sections, ...cards].some(part => part.blocks.some(drawn))) return;
	if (fields.some(field => field.type === "password")) return; // Answers go through a file
	if (!fields.length === !cards.length) return; // Nothing to answer, or a mix omp doesn't have either

	const titles = fieldQuestions(form);
	const contexts = fieldContexts(form);
	const fromField = field => {
		const known = {
			name: field.name,
			title: plain(titles.get(field) || field.name, 240),
			context: contexts.get(field) ?? "",
			wrong: value => fieldError(field, value),
		};
		if (field.kind === "text") {
			return {
				...known,
				ask: { optional: !field.required, start: field.value, hint: plain(field.placeholder, 200), long: field.multiline },
				value: ({ text }) => textValue(field, field.multiline ? text : text.replace(/\s*\n\s*/g, " ")),
			};
		}
		// The app only gets the options you can pick, so they need their own numbers there
		const open = field.options.map((_, index) => index).filter(index => !field.options[index].disabled);
		const options = open.map(index => plain(spansText(field.options[index].label) || field.options[index].value, 200) || `${index + 1}`);
		const ticked = options.map((_, pick) => pick).filter(pick => field.options[open[pick]].checked);
		if (field.multi && field.options.length === 1) {
			// One lonely checkbox is a yes or no question
			return {
				...known,
				title: known.title === options[0] ? known.title : `${known.title}: ${options[0]}`,
				ask: { options: ["Yes", "No"], picked: [ticked.length ? 0 : 1] },
				value: ({ picks }) => choiceValue(field, new Set(picks[0] === 0 ? [0] : [])),
			};
		}
		return {
			...known,
			ask: { options, multi: field.multi, picked: field.multi ? ticked : ticked.slice(-1), other: field.other, optional: !field.required },
			value: ({ picks, text }) => choiceValue(field, new Set(picks.map(pick => open[pick])), text),
		};
	};
	const fromCard = (card, index) => ({
		name: card.name,
		title: plain(cardQuestion(card), 240),
		context: [index ? "" : formContext(form).join("\n\n"), cardContext(card)].filter(Boolean).join("\n\n"),
		ask: { options: [plain(card.yes, 200), plain(card.no, 200)], optional: true },
		value: ({ picks }) => [true, false][picks[0]],
		wrong: () => undefined,
	});

	let parts = [...fields.map(fromField), ...cards.map(fromCard)];
	const data = defaultFormData(form);
	const asked = ({ title, context, ask }) => question({ ...ask, text: withContext(context, title) });
	/** Keeps the good answers and returns what has to be asked again, with the reason. */
	const take = replies => {
		const again = [];
		parts = parts.filter((part, index) => {
			const value = part.value(replies[index]);
			const reason = part.wrong(value);
			if (reason) {
				again.push(asked({ ...part, title: `${reason}. ${part.title}`, ask: { ...part.ask, picked: replies[index].picks, start: replies[index].text } }));
			} else if (value === undefined) delete data[part.name];
			else data[part.name] = value;
			return reason;
		});
		return again;
	};
	const ask = parts.map(asked);
	if (JSON.stringify(ask).length <= 50_000) return { ask, data, take }; // The app reads it again on every change
}

/** The text around a question can matter for the answer. The pill has room for 300 letters. */
function withContext(context, title) {
	const room = 298 - title.length;
	const note = "… (more in the terminal)";
	const start = context.length > room ? context.slice(0, Math.max(0, room - note.length)).trim() + note : context;
	return start ? `${start}\n\n${title}` : title;
}

/** Yes or no to a command or edit. Only with buttons if all of what you'd allow fits on the pill. */
function approval(event, ctx) {
	if (ctx.hasUI === false) return; // Subagents can't ask, omp says no for you
	const id = event.approvalId ?? event.toolCallId;
	const text = event.prompt?.full ?? "";
	const whole = text && text.length <= 280 && (!event.prompt.shellCommand || text.includes(event.prompt.shellCommand));
	if (!event.answerable || !whole || typeof ctx.resolveToolApproval !== "function") return wait(id, null);
	const choices = [["Approve", "once"], ["Deny", "deny"]];
	if (event.prompt.session) choices.splice(1, 0, [plain(event.prompt.session, 80), "session"]);
	choose(id, text, choices, choice => ctx.resolveToolApproval(id, choice));
}

function planReview(event, ctx) {
	const id = event.reviewId;
	titles.set(id, plain(event.title, 200));
	// Changing the plan takes words, and saving it leaves the question open
	const choices = (event.options ?? []).filter(option => !option.disabled && option.id !== "refine" && option.id !== "save");
	if (!choices.length || typeof ctx.resolvePlanReview !== "function") return wait(id, null);
	choose(id, `The plan is ready: ${plain(event.title, 200)}`, choices.map(option => [plain(option.label, 80), option.id]),
		choice => ctx.resolvePlanReview(id, choice));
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
	const reset = () => { turn = undefined; waiting = []; agents.clear(); clearTimeout(quiet); clearInterval(clicks); clicks = undefined; saveSoon(); };

	on("session_start", (_, ctx, sub) => { if (!sub) shareDialogs(ctx.ui); });
	for (const event of ["session_switch", "session_branch", "session_clear"]) on(event, (_, ctx, sub) => { if (!sub) reset(); });
	on("session_shutdown", (_, ctx, sub) => {
		if (!sub) { reset(); return clear(); }
		if (agents.delete(ctx.agent.id)) { save(); rest(); }
	});

	on("before_agent_start", (event, ctx, sub) => {
		if (sub) return;
		prompt = plan ?? event.prompt; // omp starts on a plan with a prompt of its own
		plan = undefined;
		// A message sent while omp is working belongs to the same turn
		if (turn?.phase !== "working" || turn.resting) begin();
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
			turn = undefined; // You stopped it, it broke, or a plan is ready. Nothing to show for the reply itself
			return saveSoon();
		}
		if (agents.size) { turn.resting = true; return save(); }
		finish();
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
