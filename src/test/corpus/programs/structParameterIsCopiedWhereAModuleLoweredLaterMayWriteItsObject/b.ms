import { scaled } from "./a";
export struct Vec2 { x: int32; y: int32; }
export let gv: Vec2 = { x: 1, y: 1 };
export function total(x: int32, y: int32): int32 { return x + y; }
export function bump(): void { gv.x = 9; }
export function twice(p: Vec2): int32 { return scaled(p); }
