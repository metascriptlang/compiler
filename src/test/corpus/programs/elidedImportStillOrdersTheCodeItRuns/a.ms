import { Tally } from "./tally";

const t: Tally = { n: 2 };
export const first: string = t.label();
console.log(`a reads ${first}`);
