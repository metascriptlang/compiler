import { jmsHypot, jmsShout, jmsFind, jmsFail } from "./jmsCallDom";
import { jmsAnswer } from "./jmsCallTwin";

@wasm
export function measure(a: float64, b: float64): float64 {
	return jmsHypot(a, b);
}

@wasm
export function shouted(s: string): string {
	return `${jmsShout(s)}|${jmsFind(s, "b+") ?? "none"}|${jmsFind(s, "z") ?? "none"}`;
}

@wasm
export function twin(): int32 {
	return jmsAnswer() + 1;
}

@wasm
export function recover(label: string): string {
	try {
		return `ok ${jmsFail(label)}`;
	} catch (e) {
		return `caught [${e.message}]`;
	}
}
