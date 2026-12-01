when (js) {
	export extern class Event {
		constructor(type: string) {}
		readonly type: string;
	}
	export extern class EventTarget {
		extern dispatchEvent(e: Event): boolean;
	}
	export extern class AbortSignal extends EventTarget {
		readonly aborted: boolean;
	}
	export extern class AbortController {
		readonly signal: AbortSignal = new AbortSignal();
		extern abort(): void;
	}
	export extern function jsTarget(): EventTarget from "new AbortController().signal";
}
