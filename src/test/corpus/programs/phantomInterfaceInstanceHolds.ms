// @stdout: generic a! b
// @stdout: alias first? second
// @stdout: nested k!
// @stdout: cycle home!
// @stdout: struct cycle home?
// @exit: 0
// note: an instance of a generic interface whose fields never name its type parameter, `Seed<Params>`, as a typed navigator's route seed is: written through a generic function's parameter, through a type alias of the instance held in an array, as a field of an instance of another phantom interface, and when the interface's own field type refers back to it before its fields resolve (`ScreenProps<PL>` holding `Nav<PL>` whose config takes a `ScreenProps<PL>`), it builds with every field and runs (a struct in the same cycle too) as an instance of any generic interface does (old compiler: internal error, the write-effects holder of the instance had no body). Same output on C and JS.

interface Seed<PL> {
	key: string;
	name: string;
}

interface Params {
	a: int32;
}

interface Other {
	b: string;
}

function make<PL>(key: string, name: string): Seed<PL> {
	return { key, name };
}

function rename<PL>(seed: Seed<PL>): void {
	seed.key = seed.key + "!";
}

const first = make<Params>("a", "first");
const second = make<Other>("b", "second");
rename<Params>(first);
console.log(`generic ${first.key} ${second.key}`);

type ParamSeed = Seed<Params>;
const list: ParamSeed[] = [first, make<Params>("c", "second")];
list[0].name = list[0].name + "?";
console.log(`alias ${list[0].name} ${list[1].name}`);

interface Entry<PL> {
	seed: Seed<PL>;
}

const entry: Entry<Params> = { seed: make<Params>("k", "nested") };
entry.seed.key = entry.seed.key + "!";
console.log(`nested ${entry.seed.key}`);

interface ScreenProps<PL> {
	navigation: Nav<PL>;
	route: string;
}

interface ScreenConfig<PL> {
	component: (props: ScreenProps<PL>) => string;
}

class Nav<PL> {
	config: ScreenConfig<PL>;
	constructor(config: ScreenConfig<PL>) {
		this.config = config;
	}
}

function show<PL>(nav: Nav<PL>): string {
	const props: ScreenProps<PL> = { navigation: nav, route: "home" };
	return nav.config.component(props);
}

const nav = new Nav<Params>({ component: (props: ScreenProps<Params>): string => props.route + "!" });
console.log(`cycle ${show<Params>(nav)}`);

struct ValueProps<PL> {
	navigation: ValueNav<PL>;
	route: string;
}

interface ValueConfig<PL> {
	component: (props: ValueProps<PL>) => string;
}

class ValueNav<PL> {
	config: ValueConfig<PL>;
	constructor(config: ValueConfig<PL>) {
		this.config = config;
	}
}

function showValue<PL>(nav: ValueNav<PL>): string {
	const props: ValueProps<PL> = { navigation: nav, route: "home" };
	return nav.config.component(props);
}

const valueNav = new ValueNav<Params>({ component: (props: ValueProps<Params>): string => props.route + "?" });
console.log(`struct cycle ${showValue<Params>(valueNav)}`);
