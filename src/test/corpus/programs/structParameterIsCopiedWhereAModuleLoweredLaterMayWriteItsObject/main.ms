// @stdout: pure 14 14 | writer 1 9
// a.ms is lowered before b.ms (the import cycle puts it first), so its routines call b's before b is lowered.
import { Vec2, gv, twice } from "./b";
import { scaled, readsAfter } from "./a";
const v: Vec2 = { x: 3, y: 4 };
const pure = `${scaled(v)} ${twice(v)}`;
const writer = `${readsAfter(gv)} ${gv.x}`;
console.log(`pure ${pure} | writer ${writer}`);
