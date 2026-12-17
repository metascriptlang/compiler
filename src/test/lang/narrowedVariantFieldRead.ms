// A guarded variant field read keeps the declared type of the variant the guard pinned,
// through every receiver shape: local, array element, field path and Result payload.

import { JsonKind, JsonValue } from "std/serialize/json";
import { sleepAsync } from "std/core/promise";

enum PaneKind { Optional, Scoped, Scalar }

struct PaneTarget { host: int32; pane: int32; }

struct PaneCommand = match (kind: PaneKind) {
	PaneKind.Optional => { pane: PaneTarget | null },
	PaneKind.Scoped => { pane: PaneTarget },
	PaneKind.Scalar => { pane: int32 },
};

struct PaneHolder { items: PaneCommand[]; inner: PaneInner; }

struct PaneInner { items: PaneCommand[]; }

function paneCommands(): PaneCommand[] {
	return [
		{ kind: PaneKind.Scoped, pane: { host: 7, pane: 2 } },
		{ kind: PaneKind.Scalar, pane: 1 },
		{ kind: PaneKind.Optional, pane: { host: 9, pane: 4 } },
	];
}

test "narrowed variant read: a struct payload through an array element" {
	const commands = paneCommands();
	let host = 0;
	if (commands[0].kind == PaneKind.Scoped) host = commands[0].pane.host;
	assert host == 7;
}

test "narrowed variant read: a scalar payload through an array element" {
	const commands = paneCommands();
	let pane = 0;
	if (commands[1].kind == PaneKind.Scalar) pane = commands[1].pane;
	assert pane == 1;
}

test "narrowed variant read: a variable index is the same reference" {
	const commands = paneCommands();
	const i = 1;
	let pane = 0;
	if (commands[i].kind == PaneKind.Scalar) pane = commands[i].pane + 1;
	assert pane == 2;
}

test "narrowed variant read: an array reached through fields" {
	const holder: PaneHolder = { items: paneCommands(), inner: { items: paneCommands() } };
	let outer = 0;
	let nested = 0;
	if (holder.items[0].kind == PaneKind.Scoped) outer = holder.items[0].pane.pane;
	if (holder.inner.items[1].kind == PaneKind.Scalar) nested = holder.inner.items[1].pane;
	assert outer == 2;
	assert nested == 1;
}

test "narrowed variant read: the nullable variant still reads through its carrier" {
	const commands = paneCommands();
	let host = 0;
	if (commands[2].kind == PaneKind.Optional) {
		const target = commands[2].pane;
		if (target != null) host = target.host;
	}
	assert host == 9;
	let direct = 0;
	if (commands[2].kind == PaneKind.Optional && commands[2].pane != null) direct = commands[2].pane.pane;
	assert direct == 4;
}

test "narrowed variant read: a local binding agrees with the array element" {
	const commands = paneCommands();
	const c = commands[0];
	let host = 0;
	if (c.kind == PaneKind.Scoped) host = c.pane.host;
	assert host == 7;
}

interface ShapeCircle { kind: "circle"; r: float64; }

interface ShapeSquare { kind: "square"; side: float64; }

type Shape = ShapeCircle | ShapeSquare;

enum ClickKind { Click, Key }

struct ClickEvent = match (kind: ClickKind) {
	ClickKind.Click => { x: int32 },
	ClickKind.Key => { code: int32 },
};

function squareResult(): Result<Shape, string> {
	const s: ShapeSquare = { kind: "square", side: 3.0 };
	return Result.ok(s);
}

function clickResult(): Result<ClickEvent, string> {
	const e: ClickEvent = { kind: ClickKind.Click, x: 7 };
	return Result.ok(e);
}

test "narrowed variant read: a Result payload narrowed in one condition" {
	const r = squareResult();
	let side = 0.0;
	if (r.ok && r.value.kind == "square") side = r.value.side;
	assert side == 3.0;
}

test "narrowed variant read: a Result payload narrowed in a nested condition" {
	const r = squareResult();
	let side = 0.0;
	if (r.ok) {
		if (r.value.kind == "square") side = r.value.side;
	}
	assert side == 3.0;
}

test "narrowed variant read: a Result payload with an enum discriminant" {
	const r = clickResult();
	let x = 0;
	if (r.ok && r.value.kind == ClickKind.Click) x = r.value.x;
	assert x == 7;
}

function pickJsonArray(): JsonValue | null {
	return { kind: JsonKind.Array, items: [{ kind: JsonKind.Null }] };
}

async function countJsonItems(): Promise<int32> {
	const held = pickJsonArray();
	let n = 0;
	if (held != null && held.kind == JsonKind.Array) n = held.items.length;
	await sleepAsync(1);
	return n;
}

test "narrowed variant read: a nullable union local in an async frame keeps its variant slot" {
	assert await countJsonItems() == 1;
}

enum GlyphKind { Dot, Line, Poly }

struct Glyph = match (kind: GlyphKind) {
	GlyphKind.Dot => { x: int32 },
	GlyphKind.Line => { x: int32, y: int32 },
	GlyphKind.Poly => { points: int32[] },
};

type MaybeGlyph = Glyph | null;

function pickGlyph(): MaybeGlyph {
	return { kind: GlyphKind.Poly, points: [1, 2, 3] };
}

async function countPoints(): Promise<int32> {
	const held = pickGlyph();
	let n = 0;
	if (held != null && held.kind == GlyphKind.Poly) n = held.points.length;
	await sleepAsync(1);
	return n;
}

test "narrowed variant read: a nullable alias of a variant union in an async frame keeps its slot" {
	assert await countPoints() == 3;
}

enum LeaseKind { Always, Turns }

type Lease = match (kind: LeaseKind) {
	LeaseKind.Always => { flag: boolean },
	LeaseKind.Turns => { left: int32 },
};

enum GrantKind { Buff, Ward, Draw, Mixed, Maybe }

type Grant = match (kind: GrantKind) {
	GrantKind.Buff => { lease: Lease, amount: int32 },
	GrantKind.Ward => { lease: Lease },
	GrantKind.Draw => { count: int32 },
	GrantKind.Mixed => { held: int32 | string },
	GrantKind.Maybe => { lease: Lease | null },
};

function grants(): Grant[] {
	return [
		{ kind: GrantKind.Buff, lease: { kind: LeaseKind.Turns, left: 5 }, amount: 1 },
		{ kind: GrantKind.Ward, lease: { kind: LeaseKind.Turns, left: 6 } },
		{ kind: GrantKind.Draw, count: 1 },
		{ kind: GrantKind.Mixed, held: "ab" },
		{ kind: GrantKind.Maybe, lease: { kind: LeaseKind.Turns, left: 8 } },
	];
}

function leaseLeft(all: readonly Grant[], i: int32): int32 {
	return match (all[i].kind) {
		GrantKind.Buff => match (all[i].lease.kind) {
			LeaseKind.Turns => all[i].lease.left,
			LeaseKind.Always => 0,
		},
		_ => 0,
	};
}

test "narrowed variant read: a tagged payload of an element whose other variants lack it" {
	assert leaseLeft(grants(), 0) == 5;
}

test "narrowed variant read: a tagged payload of an element narrowed to several variants" {
	const all = grants();
	let left = 0;
	if (all[1].kind == GrantKind.Buff || all[1].kind == GrantKind.Ward) {
		if (all[1].lease.kind == LeaseKind.Turns) left = all[1].lease.left;
	}
	assert left == 6;
}

test "narrowed variant read: a scalar union payload of an element" {
	const all = grants();
	let text = "";
	if (all[3].kind == GrantKind.Mixed && typeof all[3].held == "string") text = all[3].held + "!";
	assert text == "ab!";
}

test "narrowed variant read: a nullable tagged payload of an element" {
	const all = grants();
	let left = 0;
	if (all[4].kind == GrantKind.Maybe && all[4].lease != null && all[4].lease.kind == LeaseKind.Turns) left = all[4].lease.left;
	assert left == 8;
}

test "narrowed variant write: a tagged payload of an element is written in place" {
	const all = grants();
	if (all[0].kind == GrantKind.Buff && all[0].lease.kind == LeaseKind.Turns) all[0].lease.left += 2;
	assert leaseLeft(all, 0) == 7;
}
