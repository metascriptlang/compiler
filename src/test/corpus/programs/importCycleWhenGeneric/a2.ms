import { pick } from "./a0";

export function other(): number { return pick<string>("b"); }
