// @stdout: 1false|2false|afalse|1
function* ones() {
	yield 1;
}
function* twos() {
	yield 2;
	yield 3;
}
function* names() {
	yield "a";
}
class B {
	last = ones().next();
	set() {
		this.last = twos().next();
	}
}
class D {
	last = names().next();
}
const out: string[] = [];
function run() {
	const b = new B();
	out.push(`${b.last.value}${b.last.done}`);
	b.set();
	out.push(`${b.last.value}${b.last.done}`);
	const d = new D();
	out.push(`${d.last.value}${d.last.done}`);
}
run();
const g = new B();
out.push(`${g.last.value}`);
console.log(out.join("|"));
