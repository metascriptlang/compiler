import {
	Interpreter, RaiserValue, HostCall,
	createInterpreter, evalModule, selectRoutine, callRoutine, implementRoutine,
	runDueTimers, runReadyWork, nextTimerDelayMs, pendingHostPromises, hostString, unboxString,
	HostPromise, hostPromise, hostPromiseValue, resolveHostPromise, rejectHostPromise,
} from "../../embed/index";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `extern function later(tag: string): Promise<string> from "embedHostReplyLands.later";\n`
	+ `extern function answered(tag: string): Promise<string> from "embedHostReplyLands.answered";\n`
	+ `const log: string[] = [];\n`
	+ `export function askThen(): void { later("then").then((v: string): void => { log.push(v); }, (e: Error): void => { log.push(e.message); }); }\n`
	+ `async function awaited(): Promise<void> { try { log.push(await later("await")); } catch (e) { log.push(e.message); } }\n`
	+ `export function askAwait(): void { awaited(); }\n`
	+ `export function answeredThen(): void { answered("answered then").then((v: string): void => { log.push(v); }); }\n`
	+ `async function awaitedAnswer(): Promise<void> { log.push(await answered("answered await")); }\n`
	+ `export function answeredAwait(): void { awaitedAnswer(); }\n`
	+ `export function ownJob(): void { Promise.resolve("own").then((v: string): void => { log.push(v); }); }\n`
	+ `export function seen(): string { return log.join(","); }\n`;

function guestFile(): string {
	const dir = tmpDir() + "/ms-embedHostReplyLands-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	const file = dir + "/main.ms";
	if (!writeFile(file, GUEST).ok) throw new Error(`cannot write ${file}`);
	return file;
}

function evaluated(file: string, held: HostPromise[]): Interpreter {
	const created = createInterpreter(resolveRuntimeDir());
	if (!created.ok) throw new Error(created.error);
	const interp = created.value;
	implementRoutine(interp, "embedHostReplyLands.later", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const promise = hostPromise(call);
		held.push(promise);
		return hostPromiseValue(promise);
	});
	implementRoutine(interp, "embedHostReplyLands.answered", (call: HostCall, args: RaiserValue[]): RaiserValue => {
		const promise = hostPromise(call);
		resolveHostPromise(promise, hostString(unboxString(call, args[0])));
		return hostPromiseValue(promise);
	});
	const r = evalModule(interp, file);
	if (!r.ok) throw new Error(r.error[0].message);
	return interp;
}

function called(interp: Interpreter, name: string): string {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) throw new Error(routine.error);
	const r = callRoutine(interp, routine.value, []);
	if (!r.ok) throw new Error(r.error);
	return name == "seen" ? r.value.text() : "";
}

test "a host call after the host answered a reply lands nothing, by then and by await, resolved and rejected" {
	const file = guestFile();
	for (const ask of ["askThen", "askAwait"]) {
		for (const rejects of [false, true]) {
			const held: HostPromise[] = [];
			const interp = evaluated(file, held);
			called(interp, ask);
			if (rejects) rejectHostPromise(held[0], "refused");
			else resolveHostPromise(held[0], hostString("answer"));
			assert called(interp, "seen") == "", `${ask} rejects=${rejects}: the first read landed ${called(interp, "seen")}`;
			assert called(interp, "seen") == "", `${ask} rejects=${rejects}: the second read landed ${called(interp, "seen")}`;
			assert nextTimerDelayMs(interp) == 0, `${ask}: ${nextTimerDelayMs(interp)} ms while an answer waits to land`;
		}
	}
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "the host's next turn lands the replies answered between calls, in the order they were answered, a ready-work and a timer turn" {
	const file = guestFile();
	for (const timerTurn of [false, true]) {
		const held: HostPromise[] = [];
		const interp = evaluated(file, held);
		called(interp, "askThen");
		called(interp, "askAwait");
		resolveHostPromise(held[1], hostString("await"));
		resolveHostPromise(held[0], hostString("then"));
		assert pendingHostPromises(interp) == 0, `${pendingHostPromises(interp)} pending once both were answered`;
		called(interp, "seen");
		assert called(interp, "seen") == "", `timerTurn=${timerTurn}: a read landed ${called(interp, "seen")}`;
		assert nextTimerDelayMs(interp) == 0, `${nextTimerDelayMs(interp)} ms while two answers wait to land`;
		const turn = timerTurn ? runDueTimers(interp) : runReadyWork(interp);
		if (!turn.ok) throw new Error(turn.error);
		assert called(interp, "seen") == "await,then", `timerTurn=${timerTurn}: ${called(interp, "seen")}`;
		assert nextTimerDelayMs(interp) == -1, `${nextTimerDelayMs(interp)} ms once every answer landed`;
	}
	removeAll(file.slice(0, file.lastIndexOf("/")));
}

test "a host call still runs the jobs it queued, and the continuation of a reply its own routine answered before returning" {
	const file = guestFile();
	for (const name of ["ownJob", "answeredThen", "answeredAwait"]) {
		const interp = evaluated(file, []);
		called(interp, name);
		const want = name == "ownJob" ? "own" : name == "answeredThen" ? "answered then" : "answered await";
		assert called(interp, "seen") == want, `${name}: ${called(interp, "seen")}`;
	}
	removeAll(file.slice(0, file.lastIndexOf("/")));
}
