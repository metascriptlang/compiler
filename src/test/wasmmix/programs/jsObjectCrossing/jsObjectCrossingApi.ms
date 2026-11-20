when (js) {
	export extern class Bag {}
	export extern function jsBag(label: string): Bag from "({ label: #, hits: 0 })";
	export extern function jsHit(b: Bag): int32 from "(++(#).hits)";
	export extern function jsLabel(b: Bag): string from "(#).label";
	export extern function jsTick(): Promise<void>
		from "new Promise((done) => setTimeout(done, 1))";
}
