import { reload } from "std/hcr";
import { TimerHandle, Shape } from "./handle";

function label(h: TimerHandle | null, s: Shape | null): string {
	return h == null && s == null ? "none" : "some";
}

reload();
console.log(`HCR-TYPE-ONLY entry ${label(null, null)}`);
