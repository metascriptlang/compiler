import { errorRows } from "./main";
export function later(): string { return "!"; }
export function again(): string { return errorRows((e) => () => e().message); }
