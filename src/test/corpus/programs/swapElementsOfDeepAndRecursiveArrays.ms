// @stdout: tree 2 1 | helper 1 2 | deep 3 a | table 40 live 28 first 3 last 39 hooks 10
// @exit: 0
// note: swap exchanges two elements of one array whatever their type holds (a class reaching its own array, a deep class with closures and maps), on every backend, and a table of such values compacts through it.

class TreeNode {
	n: int32;
	kids: TreeNode[] = [];
	constructor(n: int32) { this.n = n; }
}

struct Job { run: ((n: int32) => void) | null; n: int32 }

class Cell {
	n: int32;
	name: string;
	jobs: Job[] = [];
	peers: (Cell | null)[] = [];
	handlers: Map<int32, int32[]> = new Map<int32, int32[]>();
	hook: ((n: int32) => void) | null = null;
	constructor(n: int32, name: string) { this.n = n; this.name = name; }
}

struct Entry<K, V> { hcode: int64; key: K; value: V }

class Table<K, V> {
	entries: Vec<Entry<K, V>> = [];
	live: int32 = 0;
}

function exchange<T>(ref a: T, ref b: T): void {
	swap(a, b);
}

function flip(t: TreeNode): void {
	swap(t.kids[0], t.kids[1]);
}

function compact<K, V>(m: Table<K, V>): void {
	let live: int32 = 0;
	let i: int32 = 0;
	while (i < m.entries.length) {
		if (m.entries[i].hcode != 0) {
			if (i != live) swap(m.entries[live], m.entries[i]);
			live = live + 1;
		}
		i = i + 1;
	}
	m.live = live;
}

const t = new TreeNode(0);
t.kids.push(new TreeNode(1));
t.kids.push(new TreeNode(2));
t.kids[0].kids.push(new TreeNode(3));
flip(t);
const tree = `${t.kids[0].n} ${t.kids[1].n}`;
exchange(t.kids[0], t.kids[1]);
const helper = `${t.kids[0].n} ${t.kids[1].n}`;

const cells: Cell[] = [new Cell(1, "a"), new Cell(2, "b"), new Cell(3, "c")];
cells[1].peers.push(cells[0]);
swap(cells[0], cells[2]);
exchange(cells[1], cells[2]);
const deep = `${cells[0].n} ${cells[1].name}`;

let hooked: int32 = 0;
const table = new Table<int32, Cell>();
for (let k: int32 = 0; k < 40; k += 1) {
	const c = new Cell(k, `c${k}`);
	c.handlers.set(k, [k]);
	if (k % 4 == 0) c.hook = (n: int32): void => { hooked = hooked + 1; };
	table.entries.push({ hcode: (k + 1) as int64, key: k, value: c });
}
for (let k: int32 = 0; k < 40; k += 4) table.entries[k].hcode = 0;
for (let k: int32 = 1; k < 3; k += 1) table.entries[k].hcode = 0;
compact(table);
for (const e of table.entries) {
	const h = e.value.hook;
	if (h != null) h(e.key);
}
console.log(`tree ${tree} | helper ${helper} | deep ${deep} | table ${table.entries.length} live ${table.live} first ${table.entries[0].key} last ${table.entries[table.live - 1].key} hooks ${hooked}`);
