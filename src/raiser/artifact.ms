// Raiser program artifact — a manifest naming each chunk by its content hash, then the chunks; read back only after every check passed.

import { RaiserOpcode, RaiserInstruction, branchOffset, getSignedAx, isBranchI64 } from "./bytecode";
import { RaiserValueKind, constKindOf, constValueOf } from "./value";
import { RaiserModule } from "./module";
import { HostRoutines, lookupHostIn, declaredOnlyMessage } from "./hostRegistry";
import {
	RaiserChunk, RaiserChunkSet, RaiserChunkRef, RaiserFunctionSource, ChunkReader, CHUNK_IMPORT_BASE,
	encodeRaiserChunk, encodeProgramPart, readChunk, readProgramPart, readFailure, getByte, getText, getCount, getInt,
	ChunkWriter, putByte, putVar, putText, chunkRefKey, linkChunks,
} from "./chunk";
import { sha256 } from "std/crypto/sha256";

export const ARTIFACT_MAGIC = "MSRA";
export const ARTIFACT_FORMAT: int32 = 2;
const HASH_BYTES: int32 = 32;

export enum LoadErrorKind {
	Format,
	Fingerprint,
	Malformed,
	UnknownHost,
	DangerBuild,
	Init,
	RestartRequired,
	Rejected,   // an in-place reload whose handler or initializer threw: the running program was put back as it was
}

export interface LoadError {
	kind: LoadErrorKind;
	message: string;
}

function hashOf(bytes: uint8[]): uint8[] {
	const digest = sha256(bytes[0 .. bytes.length]);
	const out: uint8[] = [];
	for (let i = 0; i < HASH_BYTES; i += 1) out.push(digest.bytes[i]);
	return out;
}

export interface HostRef {
	name: string;
	signature: string;   // "" for a runtime bridge, which the fingerprint covers
}

// The host routines the chunks call, in first-use order, each with the signature its extern declared.
function hostRefs(all: RaiserChunk[]): HostRef[] {
	const refs: HostRef[] = [];
	const seen: string[] = [];
	for (const chunk of all) {
		for (const fn of chunk.functions) {
			const f = fn.source;
			for (const inst of f.code) {
				if (inst.op != RaiserOpcode.CallHost) continue;
				const k = inst.b as int32;
				if (k < 0 || k >= f.constants.length) continue;
				const name = f.constants[k];
				if (typeof name != "string") continue;
				if (seen.includes(name)) continue;
				seen.push(name);
				let signature = "";
				for (let i = 0; i + 1 < f.hostSignatures.length; i += 2) if (f.hostSignatures[i] == name) signature = f.hostSignatures[i + 1];
				refs.push({ name, signature });
			}
		}
	}
	return refs;
}

// `os` is the OS the chunks were compiled for and `defines` the identity of every define they were compiled under.
export interface HeldBody {
	body: uint8[];
	hash: uint8[];
}

let _bodiesEncoded: int32 = 0;

export function bodiesEncodedCount(): int32 {
	return _bodiesEncoded;
}

export function encodeRaiserArtifact(set: RaiserChunkSet, fingerprint: string, os: string, defines: string, held: HashMap<RaiserChunk, HeldBody> | null = null): uint8[] {
	const all: RaiserChunk[] = set.chunks.slice(0);
	all.push(set.program);
	const bodies: uint8[][] = [];
	const hashes: uint8[][] = [];
	for (const c of all) {
		let one = held != null ? held!.get(c) : null;
		if (one == null) {
			const body = encodeRaiserChunk(c);
			one = { body, hash: hashOf(body) };
			_bodiesEncoded += 1;
		}
		bodies.push(one!.body);
		hashes.push(one!.hash);
		if (held != null && c != set.program) held!.set(c, one!);
	}
	const hosts = hostRefs(all);
	const w = new ChunkWriter();
	for (let i = 0; i < ARTIFACT_MAGIC.length; i += 1) putByte(w, ARTIFACT_MAGIC.charCodeAt(i) as int32);
	putVar(w, ARTIFACT_FORMAT as int64);
	putText(w, fingerprint);
	putText(w, os);
	putText(w, defines);
	putVar(w, all.length as int64);
	for (let i = 0; i < all.length; i += 1) {
		putText(w, all[i].id);
		putVar(w, bodies[i].length as int64);
		for (const b of hashes[i]) putByte(w, b as int32);
	}
	const part = encodeProgramPart(set);
	putVar(w, part.length as int64);
	for (const b of hashOf(part)) putByte(w, b as int32);
	for (const b of part) w.bytes.push(b);
	putVar(w, hosts.length as int64);
	for (const h of hosts) {
		putText(w, h.name);
		putText(w, h.signature);
	}
	for (const body of bodies) for (const b of body) w.bytes.push(b);
	return w.bytes;
}

interface ChunkEntry {
	id: string;
	length: int32;
	hash: uint8[];
}

function refuse(kind: LoadErrorKind, message: string): Result<LoadedArtifact, LoadError> {
	return Result.err({ kind, message });
}

// A read artifact: its chunks with the manifest hash of each (program chunk last), and which of them this read decoded and checked.
export interface LoadedArtifact {
	set: RaiserChunkSet;
	os: string;
	defines: string;
	ids: string[];
	hashes: string[];
	fresh: boolean[];
	hosts: HostRef[];
}

export function unservedHost(hosts: HostRef[], routines: HostRoutines | null): string {
	for (const h of hosts) {
		const entry = lookupHostIn(routines, h.name);
		if (entry != null && entry.declared) return declaredOnlyMessage(h.name);
		if (h.signature == "") continue;
		if (entry == null) return `the program calls host routine '${h.name}' ${h.signature}, which this runtime does not register`;
		if (entry.signature != h.signature) {
			const declared = entry.signature == "" ? "registered without a signature" : `registered as ${entry.signature}`;
			return `the program calls host routine '${h.name}' as ${h.signature}; it is ${declared}`;
		}
	}
	return "";
}

function hashText(hash: uint8[]): string {
	const digits = "0123456789abcdef";
	let out = "";
	for (const b of hash) out += digits.charAt((b >> 4) as int32) + digits.charAt((b & 15) as int32);
	return out;
}

// Reads, checks and links an artifact; a refusal names what was wrong and where, and nothing reached the VM.
export function loadRaiserArtifact(bytes: uint8[], fingerprint: string, os: string, routines: HostRoutines | null): Result<RaiserModule, LoadError> {
	const read = readRaiserArtifact(bytes, fingerprint, os, routines);
	if (!read.ok) return Result.err(read.error);
	try {
		return Result.ok(linkChunks(read.value).module);
	} catch (e) {
		return Result.err({ kind: LoadErrorKind.Malformed, message: `the chunks do not link: ${e.message}` });
	}
}

// The hash offsets and body ranges of an artifact's chunks, read from its manifest without checking the bodies.
interface ManifestLayout {
	hashAt: int32[];
	bodyAt: int32[];
	length: int32[];
}

function manifestLayout(bytes: uint8[]): ManifestLayout {
	const r = new ChunkReader(bytes, ARTIFACT_MAGIC.length as int32, bytes.length as int32);
	getInt(r, 0, 65535, "the format");
	getText(r);
	getText(r);
	getText(r);
	const layout: ManifestLayout = { hashAt: [], bodyAt: [], length: [] };
	for (let n = getCount(r, "a chunk count"); n > 0; n -= 1) {
		getText(r);
		layout.length.push(getCount(r, "a chunk length"));
		layout.hashAt.push(r.at);
		r.at += HASH_BYTES;
	}
	r.at += getCount(r, "the program part length") + HASH_BYTES;
	for (let n = getCount(r, "a host count"); n > 0; n -= 1) {
		getText(r);
		getText(r);
	}
	for (const length of layout.length) {
		layout.bodyAt.push(r.at);
		r.at += length;
	}
	return layout;
}

// The same bytes with each chunk's manifest hash recomputed, so a check can hand the verifier a changed chunk.
export function rehashedArtifact(bytes: uint8[]): uint8[] {
	const out = bytes.slice(0);
	const layout = manifestLayout(bytes);
	for (let i = 0; i < layout.hashAt.length; i += 1) {
		const end = Math.min(layout.bodyAt[i] + layout.length[i], bytes.length) as int32;
		const hash = hashOf(bytes.slice(layout.bodyAt[i], end));
		for (let k = 0; k < HASH_BYTES; k += 1) out[layout.hashAt[i] + k] = hash[k];
	}
	return out;
}

export function chunkBodyRanges(bytes: uint8[]): int32[] {
	const layout = manifestLayout(bytes);
	const out: int32[] = [];
	for (let i = 0; i < layout.bodyAt.length; i += 1) {
		out.push(layout.bodyAt[i]);
		out.push(layout.bodyAt[i] + layout.length[i]);
	}
	return out;
}

export function readRaiserArtifact(bytes: uint8[], fingerprint: string, os: string, routines: HostRoutines | null): Result<RaiserChunkSet, LoadError> {
	const read = readArtifactOver(bytes, fingerprint, os, null, routines);
	return read.ok ? Result.ok(read.value.set) : Result.err(read.error);
}

// A changed program for a running one: chunks whose id and hash the running program already holds are taken from it unread;
// a changed, added or removed library chunk needs a restart; the rest is checked as a first load is, links included.
export function reloadRaiserArtifact(bytes: uint8[], fingerprint: string, os: string, running: LoadedArtifact, routines: HostRoutines | null): Result<LoadedArtifact, LoadError> {
	const read = readArtifactOver(bytes, fingerprint, os, running, routines);
	if (!read.ok) return read;
	const next = read.value;
	const all = next.set.chunks.slice(0);
	all.push(next.set.program);
	for (let i = 0; i < all.length; i += 1) {
		if (!next.fresh[i] || i == all.length - 1) continue;
		const before = running.ids.indexOf(next.ids[i]);
		const library = all[i].library || (before >= 0 && runningChunk(running, before as int32).library);
		if (library) return refuse(LoadErrorKind.RestartRequired, `library chunk '${next.ids[i]}' changed; a library change needs a restart`);
	}
	for (let i = 0; i < running.ids.length - 1; i += 1) {
		if (!next.ids.includes(running.ids[i]) && runningChunk(running, i as int32).library) return refuse(LoadErrorKind.RestartRequired, `library chunk '${running.ids[i]}' is gone; a library change needs a restart`);
	}
	return read;
}

function runningChunk(running: LoadedArtifact, i: int32): RaiserChunk {
	return i < running.set.chunks.length ? running.set.chunks[i] : running.set.program;
}

// The defines one identity holds and the other does not, each as `-d:name=value`.
function definesOnlyIn(identity: string, other: string): string[] {
	const others = other.split(" ");
	return identity.split(" ").filter((d: string): boolean => d != "" && !others.includes(d));
}

export function readArtifactOver(bytes: uint8[], fingerprint: string, os: string, running: LoadedArtifact | null, routines: HostRoutines | null): Result<LoadedArtifact, LoadError> {
	const r = new ChunkReader(bytes, 0, bytes.length as int32);
	let set: RaiserChunkSet | null = null;
	let savedFor = "";
	let defines = "";
	const ids: string[] = [];
	const hashes: string[] = [];
	const fresh: boolean[] = [];
	const hosts: HostRef[] = [];
	try {
		r.section = "header";
		let magic = "";
		for (let i = 0; i < ARTIFACT_MAGIC.length; i += 1) magic += String.fromCharCode(getByte(r));
		if (magic != ARTIFACT_MAGIC) return refuse(LoadErrorKind.Format, `not a Raiser program: the bytes start '${magic}', not '${ARTIFACT_MAGIC}'`);
		const format = getInt(r, 0, 65535, "the format");
		if (format != ARTIFACT_FORMAT) return refuse(LoadErrorKind.Format, `the program is format ${format}; this runtime reads format ${ARTIFACT_FORMAT}`);
		const found = getText(r);
		if (found != fingerprint) return refuse(LoadErrorKind.Fingerprint, `the program was built for runtime ${found}; this runtime is ${fingerprint}`);
		savedFor = getText(r);
		if (savedFor != os) return refuse(LoadErrorKind.Fingerprint, `this program was saved for ${savedFor}; this interpreter runs ${os}`);
		defines = getText(r);
		if (running != null && defines != running!.defines) {
			const added = definesOnlyIn(defines, running!.defines);
			const dropped = definesOnlyIn(running!.defines, defines);
			const change = [...added.map((d: string): string => `${d} added`), ...dropped.map((d: string): string => `${d} dropped`)].join(", ");
			return refuse(LoadErrorKind.RestartRequired, `the program was compiled under other defines than the running one (${change}); a define change needs a restart`);
		}
		r.section = "manifest";
		const entries: ChunkEntry[] = [];
		for (let n = getCount(r, "a chunk count"); n > 0; n -= 1) {
			const id = getText(r);
			const length = getCount(r, "a chunk length");
			const hash: uint8[] = [];
			for (let i = 0; i < HASH_BYTES; i += 1) hash.push(getByte(r) as uint8);
			entries.push({ id, length, hash });
		}
		if (entries.length == 0) throw readFailure(r, "no program chunk");
		const partLength = getCount(r, "the program part length");
		const partHash: uint8[] = [];
		for (let i = 0; i < HASH_BYTES; i += 1) partHash.push(getByte(r) as uint8);
		if (r.end - r.at < partLength) throw readFailure(r, `the program part needs ${partLength} bytes`);
		const partBytesHash = hashOf(bytes.slice(r.at, r.at + partLength));
		for (let i = 0; i < HASH_BYTES; i += 1) if (partBytesHash[i] != partHash[i]) throw readFailure(r, "the program part does not hash to the manifest's hash");
		const part = new ChunkReader(bytes, r.at, r.at + partLength);
		part.section = "program part";
		r.at += partLength;
		const program = readProgramPart(part);
		if (part.at != part.end) throw readFailure(part, "bytes left after the program part");
		for (let n = getCount(r, "a host count"); n > 0; n -= 1) hosts.push({ name: getText(r), signature: getText(r) });
		const chunks: RaiserChunk[] = [];
		for (const e of entries) {
			if (r.end - r.at < e.length) throw readFailure(r, `chunk '${e.id}' needs ${e.length} bytes`);
			const named = hashText(e.hash);
			ids.push(e.id);
			hashes.push(named);
			const held = running != null ? running!.ids.indexOf(e.id) : -1;
			const programHere = chunks.length == entries.length - 1;
			if (held >= 0 && running!.hashes[held] == named && (held == running!.ids.length - 1) == programHere) {
				chunks.push(runningChunk(running!, held as int32));
				fresh.push(false);
				r.at += e.length;
				continue;
			}
			fresh.push(true);
			const body = bytes.slice(r.at, r.at + e.length);
			const hash = hashOf(body);
			for (let i = 0; i < HASH_BYTES; i += 1) if (hash[i] != e.hash[i]) throw readFailure(r, `chunk '${e.id}' does not hash to the manifest's hash`);
			const cr = new ChunkReader(bytes, r.at, r.at + e.length);
			cr.section = `chunk '${e.id}'`;
			const chunk = readChunk(cr);
			if (cr.at != cr.end) throw readFailure(cr, "bytes left after the chunk");
			if (chunk.id != e.id) throw readFailure(cr, `the chunk names itself '${chunk.id}'`);
			chunks.push(chunk);
			r.at += e.length;
		}
		if (r.at != r.end) throw readFailure(r, "bytes left after the last chunk");
		const called = hostRefs(chunks);
		let sameHosts = called.length == hosts.length;
		for (let i = 0; sameHosts && i < hosts.length; i += 1) sameHosts = called[i].name == hosts[i].name && called[i].signature == hosts[i].signature;
		if (!sameHosts) return refuse(LoadErrorKind.Malformed, "the manifest's host routines are not the ones the chunks call");
		const programChunk = chunks.pop()!;
		set = { chunks, program: programChunk, entry: program.entry, records: program.records, exports: program.exports };
		const unserved = unservedHost(hosts, routines);
		if (unserved != "") return refuse(LoadErrorKind.UnknownHost, unserved);
		const refusal = verifyChunkSet(set!, fresh);
		if (refusal != "") return refuse(LoadErrorKind.Malformed, refusal);
	} catch (e) {
		return refuse(LoadErrorKind.Malformed, e.message);
	}
	return Result.ok({ set: set!, os: savedFor, defines, ids, hashes, fresh, hosts });
}

// --- Verification ---

enum Operand {
	Raw,
	Const,
	ConstText,
	ConstInt,
	ConstBx,
	Function,
	Global,
	GlobalBx,
	ClassType,
	CopyPlan,
	ModuleName,
	Skip,
	Branch,
}

// What each operand of a pre-layout instruction names beyond a register, as the VM reads it.
function operandsOf(op: RaiserOpcode): Operand[] {
	return match (op) {
		RaiserOpcode.LoadConst | RaiserOpcode.LoadConstW | RaiserOpcode.Trap => [Operand.Raw, Operand.ConstBx, Operand.Raw],
		RaiserOpcode.ModuleImport => [Operand.Raw, Operand.ModuleName, Operand.Raw],
		RaiserOpcode.CallHost => [Operand.Raw, Operand.ConstText, Operand.Raw],
		RaiserOpcode.Call | RaiserOpcode.CallDirect => [Operand.Raw, Operand.Function, Operand.Raw],
		RaiserOpcode.LoadGlobal | RaiserOpcode.StoreGlobal => [Operand.Raw, Operand.Global, Operand.Raw],
		RaiserOpcode.AddrGlobal => [Operand.Raw, Operand.GlobalBx, Operand.Raw],
		RaiserOpcode.NewObject => [Operand.Raw, Operand.ClassType, Operand.Raw],
		RaiserOpcode.NewBlockArray => [Operand.Raw, Operand.Raw, Operand.ClassType],
		RaiserOpcode.LoadField | RaiserOpcode.LoadFieldRequired | RaiserOpcode.LoadSlot | RaiserOpcode.LoadSlotW | RaiserOpcode.LoadSlotR | RaiserOpcode.LoadSlotWN | RaiserOpcode.AddrField => [Operand.Raw, Operand.Raw, Operand.ConstText],
		RaiserOpcode.StoreField | RaiserOpcode.StoreSlot | RaiserOpcode.StoreSlotW | RaiserOpcode.StoreSlotR | RaiserOpcode.StoreSlotWN => [Operand.Raw, Operand.ConstText, Operand.Raw],
		RaiserOpcode.InstanceOf => [Operand.Raw, Operand.Raw, Operand.ConstInt],
		RaiserOpcode.BrNotInstance => [Operand.Raw, Operand.ConstInt, Operand.Branch],
		RaiserOpcode.ObjConv => [Operand.Raw, Operand.ConstInt, Operand.ConstText],
		RaiserOpcode.LitConv | RaiserOpcode.UnionConv => [Operand.Raw, Operand.ConstText, Operand.ConstText],
		RaiserOpcode.CopyValue | RaiserOpcode.DestroyValue | RaiserOpcode.SinkValue | RaiserOpcode.AssignInPlace => [Operand.Raw, Operand.Raw, Operand.CopyPlan],
		RaiserOpcode.BeqI64 | RaiserOpcode.BneI64 | RaiserOpcode.BltI64 | RaiserOpcode.BleI64 | RaiserOpcode.BgtI64 | RaiserOpcode.BgeI64
			| RaiserOpcode.BltU64 | RaiserOpcode.BleU64 | RaiserOpcode.BeqF64 | RaiserOpcode.BneF64 | RaiserOpcode.BltF64 | RaiserOpcode.BleF64
			| RaiserOpcode.BgtF64 | RaiserOpcode.BgeF64 | RaiserOpcode.EqStr | RaiserOpcode.NeStr | RaiserOpcode.LtStr | RaiserOpcode.LeStr
			| RaiserOpcode.BeqI64Imm | RaiserOpcode.BneI64Imm | RaiserOpcode.BltI64Imm | RaiserOpcode.BleI64Imm | RaiserOpcode.BgtI64Imm | RaiserOpcode.BgeI64Imm
			| RaiserOpcode.BeqR | RaiserOpcode.BneR | RaiserOpcode.EqVal | RaiserOpcode.NeVal | RaiserOpcode.BTruthy => [Operand.Raw, Operand.Raw, Operand.Skip],
		_ => isBranchI64(op) ? [Operand.Raw, Operand.Raw, Operand.Branch] : [Operand.Raw, Operand.Raw, Operand.Raw],
	};
}

// Which of a, b and c the verifier checks against an index space or the code for this opcode.
export function checkedOperands(op: RaiserOpcode): boolean[] {
	const kinds = operandsOf(op);
	return [kinds[0] != Operand.Raw, kinds[1] != Operand.Raw, kinds[2] != Operand.Raw];
}

function jumpTarget(inst: RaiserInstruction, pc: int32): int64 {
	if (inst.op == RaiserOpcode.Jump) return (pc + 1) as int64 + (getSignedAx(inst) as int64);
	return -1;
}

interface VerifyState {
	set: RaiserChunkSet;
	all: RaiserChunk[];
	exports: HashSet<string>;
	copies: HashSet<string>;
}

function where(c: RaiserChunk, fi: int32, pc: int32): string {
	return `chunk '${c.id}' function ${fi} (${c.functions[fi].source.name}) pc ${pc}`;
}

function verifyFunction(vs: VerifyState, ci: int32, fi: int32): string {
	const c = vs.all[ci];
	const f = c.functions[fi].source;
	const n = f.code.length as int32;
	if (n == 0) return `${where(c, fi, 0)}: a function with no code`;
	for (const k of f.routineRefs) {
		if (k >= f.constants.length || constKindOf(f.constants[k]) != RaiserValueKind.Int) return `${where(c, fi, 0)}: routine reference ${k} is no integer constant`;
		const refused = functionOperand(vs, ci, constValueOf(f.constants[k]).intVal);
		if (refused != "") return `${where(c, fi, 0)}: routine reference ${k}: ${refused}`;
	}
	for (const t of f.classTypes) {
		if (t.depth >= 0 && t.display.length != (t.depth + 1) as int32) return `${where(c, fi, 0)}: class type '${t.name}' has depth ${t.depth} and ${t.display.length} display ids`;
		for (const id of t.display) if (id < 1 || id > (c.classes.length as int64)) return `${where(c, fi, 0)}: class type '${t.name}' names class ${id} of ${c.classes.length}`;
		if (t.destroyFn >= 0) {
			const refused = functionOperand(vs, ci, t.destroyFn as int64);
			if (refused != "") return `${where(c, fi, 0)}: destroy routine of '${t.name}': ${refused}`;
		}
	}
	for (const p of f.copyPlans) {
		for (const child of p.children) if (child < -1 || child >= f.copyPlans.length) return `${where(c, fi, 0)}: a copy plan names plan ${child} of ${f.copyPlans.length}`;
	}
	for (const site of f.inlineSites) if (site.parent > f.inlineSites.length) return `${where(c, fi, 0)}: inline site parent ${site.parent} of ${f.inlineSites.length}`;
	for (let pc: int32 = 0; pc < n; pc += 1) {
		const inst = f.code[pc];
		if (inst.site > f.inlineSites.length) return `${where(c, fi, pc)}: inline site ${inst.site} of ${f.inlineSites.length}`;
		const target = jumpTarget(inst, pc);
		if (inst.op == RaiserOpcode.Jump && (target < 0 || target >= (n as int64))) return `${where(c, fi, pc)}: a jump to ${target} outside 0..${n - 1}`;
		const kinds = operandsOf(inst.op);
		const fields = [inst.a, inst.b, inst.c];
		for (let i = 0; i < 3; i += 1) {
			const v = fields[i] as int64;
			const refused = checkOperand(vs, ci, f, kinds[i], v, inst, pc, n);
			if (refused != "") return `${where(c, fi, pc)}: operand ${"abc".charAt(i)} ${refused}`;
		}
	}
	const last = f.code[n - 1].op;
	if (last != RaiserOpcode.Ret && last != RaiserOpcode.RetN && last != RaiserOpcode.Halt && last != RaiserOpcode.Jump && last != RaiserOpcode.Throw && last != RaiserOpcode.Trap) {
		return `${where(c, fi, n - 1)}: the code can run past its end`;
	}
	return "";
}

function constantOf(f: RaiserFunctionSource, k: int64, kind: RaiserValueKind | null): string {
	if (k < 0 || k >= (f.constants.length as int64)) return `names constant ${k} of ${f.constants.length}`;
	if (kind != null && constKindOf(f.constants[k as int32]) != kind) return `names constant ${k} of kind ${constKindOf(f.constants[k as int32]) as int32}, not ${kind as int32}`;
	return "";
}

function checkOperand(vs: VerifyState, ci: int32, f: RaiserFunctionSource, kind: Operand, v: int64, inst: RaiserInstruction, pc: int32, n: int32): string {
	return match (kind) {
		Operand.Raw => "",
		Operand.Const => constantOf(f, v, null),
		Operand.ConstText => constantOf(f, v, RaiserValueKind.String),
		Operand.ConstInt => constantOf(f, v, RaiserValueKind.Int),
		Operand.ConstBx => constantOf(f, (inst.b * 256 + inst.c) as int64, null),
		Operand.Function => functionOperand(vs, ci, v),
		Operand.Global => globalOperand(vs, ci, v),
		Operand.GlobalBx => globalOperand(vs, ci, (inst.b * 256 + inst.c) as int64),
		Operand.ClassType => v < 0 || v > (f.classTypes.length as int64) ? `names class type ${v - 1} of ${f.classTypes.length}` : "",
		Operand.CopyPlan => v < 0 || v >= (f.copyPlans.length as int64) ? `names copy plan ${v} of ${f.copyPlans.length}` : "",
		Operand.ModuleName => constantOf(f, (inst.b * 256 + inst.c) as int64, RaiserValueKind.String),
		Operand.Skip => v < 0 || ((pc + 1) as int64) + v >= (n as int64) ? `skips ${v} past the end at ${n}` : "",
		Operand.Branch => {
			const to = (pc + 1) as int64 + branchOffset(v as number);
			return to < 0 || to >= (n as int64) ? `branches to ${to} outside 0..${n - 1}` : "";
		},
	};
}

function functionOperand(vs: VerifyState, ci: int32, v: int64): string {
	const c = vs.all[ci];
	if (v >= 0 && v < (c.functions.length as int64)) return "";
	const at = v - CHUNK_IMPORT_BASE as int64;
	if (at < 0 || at >= (c.imports.length as int64)) return `names function ${v}: ${c.functions.length} functions, ${c.imports.length} imports`;
	const imp = c.imports[at as int32];
	if (imp.kind == RaiserChunkRef.Global) return `imports global ${imp.symbol} as a function`;
	if (imp.module == "" && imp.kind == RaiserChunkRef.Routine) return vs.copies.has(imp.symbol) ? "" : `imports carried routine ${imp.symbol}, which no chunk carries`;
	return vs.exports.has(chunkRefKey(imp.kind, imp.module, imp.symbol, imp.key)) ? "" : `imports ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`;
}

function globalOperand(vs: VerifyState, ci: int32, v: int64): string {
	const c = vs.all[ci];
	if (v >= 0 && v < (c.globals.length as int64)) return "";
	const at = v - CHUNK_IMPORT_BASE as int64;
	if (at < 0 || at >= (c.globalImports.length as int64)) return `names global ${v}: ${c.globals.length} globals, ${c.globalImports.length} imports`;
	const imp = c.globalImports[at as int32];
	if (imp.kind != RaiserChunkRef.Global) return `imports ${imp.symbol} as a global`;
	return vs.exports.has(chunkRefKey(RaiserChunkRef.Global, imp.module, imp.symbol, imp.key)) ? "" : `imports global ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`;
}

// `fresh[i]` false: chunk i was checked when it first loaded, so only its imports are resolved again, against this set.
export function verifyChunkSet(set: RaiserChunkSet, fresh: boolean[] | null = null): string {
	const all: RaiserChunk[] = set.chunks.slice(0);
	all.push(set.program);
	const vs: VerifyState = { set, all, exports: new HashSet<string>(), copies: new HashSet<string>() };
	for (const c of all) {
		for (const e of c.exports) {
			const named = chunkRefKey(e.kind, e.module != "" ? e.module : c.id, e.symbol, e.key);
			if (vs.exports.has(named)) return `two chunks export ${named}`;
			vs.exports.add(named);
			const global = e.kind == RaiserChunkRef.Global;
			const held = e.local >= CHUNK_IMPORT_BASE
				? e.local - CHUNK_IMPORT_BASE < (global ? c.globalImports.length : c.imports.length)
				: e.local < (global ? c.globals.length : c.functions.length);
			if (!held) return `chunk '${c.id}' exports ${e.symbol} from slot ${e.local}, which it does not hold`;
		}
		for (const fn of c.functions) if (fn.copyKey != "") vs.copies.add(fn.copyKey);
		if (c.init >= c.functions.length || c.deinit >= c.functions.length) return `chunk '${c.id}' names an init or deinit it does not hold`;
	}
	for (let ci: int32 = 0; ci < all.length; ci += 1) {
		if (fresh != null && !fresh![ci]) {
			const c = all[ci];
			for (let i = 0; i < c.imports.length; i += 1) {
				const refused = functionOperand(vs, ci, (CHUNK_IMPORT_BASE + i) as int64);
				if (refused != "") return `chunk '${c.id}' ${refused}`;
			}
			for (let i = 0; i < c.globalImports.length; i += 1) {
				const refused = globalOperand(vs, ci, (CHUNK_IMPORT_BASE + i) as int64);
				if (refused != "") return `chunk '${c.id}' ${refused}`;
			}
			continue;
		}
		for (let fi: int32 = 0; fi < all[ci].functions.length; fi += 1) {
			const refused = verifyFunction(vs, ci, fi);
			if (refused != "") return refused;
		}
	}
	const programAt = (all.length - 1) as int32;
	if (set.entry < 0 || set.entry >= set.program.functions.length) return `the entry names function ${set.entry} of the program chunk's ${set.program.functions.length}`;
	for (const r of set.records) {
		if (r.init >= 0 && functionOperand(vs, programAt, r.init as int64) != "") return `module record '${r.name}' names init ${r.init}`;
		for (const q of r.requested) if (q >= set.records.length) return `module record '${r.name}' requests record ${q} of ${set.records.length}`;
	}
	for (const e of set.exports) {
		if (e.funcIdx >= 0 && functionOperand(vs, programAt, e.funcIdx as int64) != "") return `export '${e.name}' names routine ${e.funcIdx}`;
		if (e.global >= 0 && globalOperand(vs, programAt, e.global as int64) != "") return `export '${e.name}' names global ${e.global}`;
		if (e.sinks.length != e.arity) return `export '${e.name}' has arity ${e.arity} and ${e.sinks.length} sink flags`;
	}
	return "";
}
