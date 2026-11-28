// @stdout: 14 X
// @stdout: 9 n8
// @stdout: 15 1
// @stdout: 12 1 n6
// note: a member a `satisfies` literal keeps in another module (an exported const and the result of an exported function) reads, stores, destructures and passes into a Readonly<T> parameter in the importer as it does where it was written, accepted by tsc 5.9.2 and printing node's lines.
import { Item, shared, make } from "./heldItems";
function show(x: Readonly<Item>): string { return typeof x.id == "number" ? "n" + x.id : "s" + x.id; }
console.log(shared.id * 2, shared.label.toUpperCase());
shared.id = 8;
console.log(shared.id + 1, show(shared));
const made = make();
console.log(made.id * 3, made.label.length);
made.id += 1;
const { id: did, label: dlabel } = made;
console.log(did * 2, dlabel.length, show(made));
