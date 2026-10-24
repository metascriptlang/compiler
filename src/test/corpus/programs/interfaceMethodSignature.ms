// A method signature in an interface is the function-typed property of the same name:
// `onPress(): void` is `onPress: () => void`, `label?(n: int32): string` is `label?: (n: int32) => string`.
// @stdout: press=1 label=#7 absent=none base=3 sub=5 each=6 find=b len=3 sum=9

class Item { name: string = ""; constructor(name: string) { this.name = name; } }

interface Props {
	onPress(): void;
	label?(n: int32): string;
}

interface Base { score(a: int32, b: int32): int32; }
interface Sub extends Base { bonus(): int32; }

interface Walker {
	each(visit: (n: int32) => void): void;
	find(items: Item[], pick: (it: Item) => boolean): string;
	len?(items: string[]): int32;
}

let pressed = 0;
const full: Props = { onPress: () => { pressed = pressed + 1; }, label: (n: int32): string => `#${n}` };
const bare: Props = { onPress: () => { pressed = pressed + 10; } };

function describe(p: Props): string {
	p.onPress();
	const f = p.label;
	if (f) return f(7);
	return "none";
}

const sub: Sub = { score: (a: int32, b: int32): int32 => a + b, bonus: (): int32 => 2 };
function total(s: Sub): int32 { return s.score(1, 2) + s.bonus(); }

let seen = 0;
const walker: Walker = {
	each: (visit: (n: int32) => void): void => { visit(1); visit(2); visit(3); },
	find: (items: Item[], pick: (it: Item) => boolean): string => {
		for (const it of items) if (pick(it)) return it.name;
		return "";
	},
	len: (items: string[]): int32 => items.length,
};

const label = describe(full);
const absent = describe(bare);
walker.each((n: int32) => { seen = seen + n; });
const found = walker.find([new Item("a"), new Item("b")], (it: Item) => it.name == "b");
const lenFn = walker.len;
const length = lenFn ? lenFn(["x", "y", "z"]) : -1;

console.log(`press=${pressed == 11 ? 1 : pressed} label=${label} absent=${absent} base=${sub.score(1, 2)} sub=${total(sub)} each=${seen} find=${found} len=${length} sum=${seen + length}`);
