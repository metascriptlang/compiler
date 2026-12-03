when (js) {
	export extern class URLSearchParams {
		constructor(init: string) {}
		extern forEach(f: (value: string, key: string) => void): void;
		extern get(name: string): string | null;
	}
}
