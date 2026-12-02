import { LongErr } from "./b0";

export function relay(): void { throw new LongErr(3); }
