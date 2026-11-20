// @stdout: element 6
// @stdout: parameter 6
// @stdout: nested 6
// @stdout: own field 3
// @stdout: end
// @exit: 0
// note: an actor method keeps its CALL's lent argument, or an element read from it, across an await without counting it on the actor, so the caller frees it later with no M1 owner violation; the graph is cyclic (a Sendable closure field), so a count taken on the actor would root it there (ULTRALOCK V5, V6; old compiler: `6`, then `M1 owner violation at free`). A field of the actor's own state kept across an await stays counted. The actor stays alive until the program ends, because stopping it first clears its roots and hides the violation
import { sleepAsync } from "std/core/promise";

interface Route {
	name: string;
	handler: Sendable<(r: Route) => int32>;
}

interface Table {
	routes: Route[];
}

interface Holder {
	table: Table;
}

actor Worker {
	own: Route = { name: "own", handler: (r: Route): int32 => 2 };
	element(table: Readonly<Table>, i: int32): int32 {
		const route = table.routes[i];
		await sleepAsync(1);
		return route.name.length;
	}
	parameter(table: Readonly<Table>, i: int32): int32 {
		await sleepAsync(1);
		return table.routes[i].name.length;
	}
	nested(h: Readonly<Holder>): int32 {
		const t = h.table;
		const route = t.routes[0];
		await sleepAsync(1);
		return route.name.length;
	}
	ownField(): int32 {
		const route = this.own;
		await sleepAsync(1);
		return route.name.length;
	}
}

function makeTable(): Table {
	const table: Table = { routes: [] };
	table.routes.push({ name: "socket", handler: (r: Route): int32 => 1 });
	return table;
}

async function main(): Promise<void> {
	const w = new Worker();
	const a = makeTable();
	console.log(`element ${await w.element(a, 0)}`);
	const b = makeTable();
	console.log(`parameter ${await w.parameter(b, 0)}`);
	const h: Holder = { table: makeTable() };
	console.log(`nested ${await w.nested(h)}`);
	console.log(`own field ${await w.ownField()}`);
}

await main();
console.log("end");
