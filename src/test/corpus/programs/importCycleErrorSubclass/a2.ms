import { ExcErr } from "./a0";

export function thrower(): void { throw new ExcErr(3); }
