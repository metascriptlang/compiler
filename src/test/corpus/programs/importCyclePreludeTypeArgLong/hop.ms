import { later } from "./comp";
export function hop(): string { return later().length > 0 ? "" : "?"; }
