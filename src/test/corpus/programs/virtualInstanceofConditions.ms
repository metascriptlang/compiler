// @stdout: dog cat animal nil | D C | not-dog dog | iface-dog iface-other | dog other other | 2 3 | dc no
// @stdout: 3
// note: an instanceof used as a condition answers the same for a nullable class value, a union of classes, a value typed by an interface, a value of type unknown, under negation, in a loop with else and joined with && and ||. Same output on every lane.
class Animal {
	tag: string = "animal";
	name(): string { return "animal"; }
}
class Dog extends Animal {
	name(): string { return "dog"; }
}
class Cat extends Animal {
	name(): string { return "cat"; }
}
interface Tagged {
	tag: string;
}
function kind(a: Animal | null): string {
	if (a instanceof Dog) return "dog";
	if (a instanceof Cat) return "cat";
	if (a instanceof Animal) return "animal";
	return "nil";
}
function unionKind(a: Dog | Cat): string {
	if (a instanceof Dog) {
		return "D";
	} else {
		return "C";
	}
}
function notKind(a: Animal): string {
	if (!(a instanceof Dog)) return "not-dog";
	return "dog";
}
function viaInterface(n: Tagged): string {
	if (n instanceof Dog) return "iface-dog";
	return "iface-other";
}
function viaUnknown(x: unknown): string {
	if (x instanceof Dog) return "dog";
	return "other";
}
function both(a: Animal, b: Animal): string {
	if (a instanceof Dog && b instanceof Cat) return "dc";
	return "no";
}
let dogs = 0;
let others = 0;
const zoo: Animal[] = [new Dog(), new Cat(), new Animal(), new Dog(), new Cat()];
for (const z of zoo) {
	if (z instanceof Dog) {
		dogs += 1;
	} else {
		others += 1;
	}
}
let eitherCount = 0;
let i = 0;
while (i < zoo.length) {
	if (zoo[i] instanceof Cat || zoo[i] instanceof Animal && !(zoo[i] instanceof Dog)) eitherCount += 1;
	i += 1;
}
console.log(kind(new Dog()), kind(new Cat()), kind(new Animal()), kind(null), "|", unionKind(new Dog()), unionKind(new Cat()), "|", notKind(new Cat()), notKind(new Dog()), "|", viaInterface(new Dog()), viaInterface(new Cat()), "|", viaUnknown(new Dog()), viaUnknown(new Cat()), viaUnknown(new Animal()), "|", dogs, others, "|", both(new Dog(), new Cat()), both(new Cat(), new Dog()));
console.log(eitherCount);
