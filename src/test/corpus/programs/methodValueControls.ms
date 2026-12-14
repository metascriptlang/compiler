// @stdout: false true
// @stdout: 5 6
// A method value is equal by its method alone; a closure keeps equality by its own captures,
// so two arrows from one site with different captures stay unequal.
class Box {
	n: number = 5;
	get(): number { return this.n; }
}

function make(k: number): () => number { return (): number => k; }

function main(): void {
	const x = make(1);
	const y = make(2);
	console.log(`${x === y} ${x === x}`);
	const bx = new Box();
	const g = bx.get;
	const h = make(6);
	console.log(`${g()} ${h()}`);
}

main();
