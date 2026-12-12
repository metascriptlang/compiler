// @stdout: alias 305 callee 6 replace 11 pop 3 setlen 1 callback 6 arrayAlias 5 clean 21

class N { children: N[] = []; tag: number = 0; }

function node(tag: number): N {
	const n = new N();
	n.tag = tag;
	return n;
}
function grow(n: N): void { if (n.children.length < 6) n.children.push(node(0)); }
function replace(n: N, to: N[]): void { n.children = to; }
function tagOf(n: N): number { return n.tag; }

function viaAlias(): number {
	const p = node(0);
	p.children = [node(1), node(2), node(3)];
	const q = p;
	let seen: number = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		seen += p.children[i].tag;
		if (i == 1) q.children = [node(0), node(0), node(0), node(0), node(0)];
	}
	return seen * 100 + p.children.length;
}

function viaCallee(): number {
	const p = node(0);
	p.children = [node(0), node(0)];
	let passes = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		grow(p);
		passes += 1;
	}
	return passes;
}

function viaReplace(): number {
	const p = node(0);
	p.children = [node(1), node(1)];
	let sum: number = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		sum += tagOf(p.children[i]);
		if (i == 0) replace(p, [node(5), node(5), node(5)]);
	}
	return sum;
}

function viaPop(): number {
	const p = node(0);
	p.children = [node(1), node(2), node(3), node(4)];
	let sum: number = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		sum += p.children[i].tag;
		p.children.pop();
	}
	return sum;
}

function viaSetLength(): number {
	const p = node(0);
	p.children = [node(1), node(2), node(3)];
	let n = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		n += 1;
		p.children.length = 0;
	}
	return n;
}

function viaCallback(cb: (n: N) => void): number {
	const p = node(0);
	p.children = [node(0)];
	let passes = 0;
	for (let i = 0; i < p.children.length; i += 1) {
		cb(p);
		passes += 1;
	}
	return passes;
}

function viaArrayAlias(): number {
	const p = node(0);
	p.children = [node(1), node(2)];
	const arr = p.children;
	let n = 0;
	while (n < p.children.length && n < 5) {
		arr.push(node(0));
		n += 1;
	}
	return n;
}

function clean(): number {
	const p = node(0);
	for (let k = 1; k <= 6; k += 1) p.children.push(node(k));
	let sum: number = 0;
	for (let i = 0; i < p.children.length; i += 1) sum += tagOf(p.children[i]);
	return sum;
}

console.log("alias " + viaAlias() + " callee " + viaCallee() + " replace " + viaReplace() + " pop " + viaPop() + " setlen " + viaSetLength() + " callback " + viaCallback(grow) + " arrayAlias " + viaArrayAlias() + " clean " + clean());
