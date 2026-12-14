import { register } from "./registry";

export interface Session {
	name: string;
}

export const sessionName: string = "main";

console.log("session registers");
register((n: int32): int32 => n * 2);
