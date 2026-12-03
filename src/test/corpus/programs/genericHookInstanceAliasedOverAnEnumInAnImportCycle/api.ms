import { Box } from "./box";
import { keep } from "./glue";

export enum Color { Red, Green }

export type KB = Box<(c: Color) => Color>;

export function install(b: KB): int32 {
	return keep(b);
}
