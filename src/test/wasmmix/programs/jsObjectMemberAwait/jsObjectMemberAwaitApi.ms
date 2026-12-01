when (js) {
	export extern class Response {
		constructor(body: string) {}
		readonly status: number;
		readonly ok: boolean;
		extern text(): Promise<string>;
		extern clone(): Response;
	}
	export extern class URL {
		readonly href: string;
		static extern parse(url: string): URL | null;
	}
}
