// A closure argument followed by an argument that borrows a nullable function field of the object the
// closure captures: the closure keeps its environment on every backend, whether the callee keeps it,
// calls it at once or takes it through a nullable parameter, and nothing it holds leaks.
// @stdout: kept position 4
// @stdout: now position 4
// @stdout: nullable position 4

interface Props {
	position?: (() => number) | null;
	children?: (() => void) | null;
}

function keep(bind: () => void, children: (() => void) | null): () => void {
	return (): void => { bind(); };
}

function now(bind: () => void, children: (() => void) | null): void {
	bind();
}

function maybe(bind: (() => void) | null, children: (() => void) | null): void {
	if (bind != null) bind!();
}

function show(label: string, props: Props): void {
	const read = props.position;
	console.log(read == null ? `${label} none` : `${label} position ${read!()}`);
}

function kept(props: Props): () => void {
	return keep((): void => { show("kept", props); }, props.children);
}

function called(props: Props): void {
	now((): void => { show("now", props); }, props.children);
}

function nullable(props: Props): void {
	maybe((): void => { show("nullable", props); }, props.children);
}

kept({ position: (): number => 4 })();
called({ position: (): number => 4 });
nullable({ position: (): number => 4 });
