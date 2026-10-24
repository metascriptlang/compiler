interface Lists { Item: string; Home: null; }

function screenName<K extends keyof Lists>(props: { name: K; }): string { return "name " + props.name; }
function nestedName<K extends keyof Lists>(props: { inner: { name: K; }; }): string { return "nested " + props.inner.name; }
function route<K extends keyof Lists, M extends keyof Lists>(props: { from: K; to: M; }): string { return props.from + ">" + props.to; }
function pickName<K extends "a" | "b">(props: { name: K; }): string { return "pick " + props.name; }
function screenWith<K extends keyof Lists>(props: { name: K; label: (p: K) => string; }): string { return props.label(props.name); }
function plain<T>(props: { name: T; }): T { return props.name; }

class Nav<L> {
	screen<K extends keyof L>(props: { name: K; }): string { return "screen " + props.name; }
}

test "a key-constrained type parameter keeps the literal of an object literal property" {
	assert screenName({ name: "Item" }) == "name Item";
	assert pickName({ name: "a" }) == "pick a";
}

test "a key-constrained type parameter keeps the literal of a nested property" {
	assert nestedName({ inner: { name: "Home" } }) == "nested Home";
}

test "two key-constrained type parameters keep both literals" {
	assert route({ from: "Item", to: "Home" }) == "Item>Home";
}

test "a key-constrained method type parameter of a generic class keeps the literal" {
	const nav = new Nav<Lists>();
	assert nav.screen({ name: "Item" }) == "screen Item";
}

test "a key-constrained type parameter types a callback beside its property" {
	assert screenWith({ name: "Item", label: (p: "Item") => "label " + p }) == "label Item";
}

test "an unconstrained type parameter still widens the literal of a property" {
	let v = plain({ name: "Item" });
	v = "other";
	assert v == "other";
}
