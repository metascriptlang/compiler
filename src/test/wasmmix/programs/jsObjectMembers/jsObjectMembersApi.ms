when (js) {
	export extern class URLSearchParams {
		constructor(init: string) {}
		readonly size: number;
		extern get(name: string): string | null;
		extern has(name: string): boolean;
		extern append(name: string, value: string): void;
		extern toString(): string;
	}
	export extern class URL {
		constructor(url: string) {}
		href: string;
		pathname: string;
		readonly host: string;
		readonly searchParams: URLSearchParams = new URLSearchParams("");
		static extern canParse(url: string): boolean;
	}
}
