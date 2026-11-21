import { pick } from "../lib/pick";
const a = pick(0);
const b = pick(1);
console.log(`${a.color} ${a.bold} ${b.color} ${b.bold}`);
