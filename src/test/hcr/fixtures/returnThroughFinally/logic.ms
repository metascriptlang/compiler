export class Gate {
	open: boolean = false;
}

function through<T>(g: Gate, run: () => T): T {
	if (g.open) { throw new Error("the gate is still open from a call that returned"); }
	g.open = true;
	try {
		return run();
	} finally {
		g.open = false;
	}
}

export function passGeneric(g: Gate): string {
	return through(g, (): string => "logic generic");
}
