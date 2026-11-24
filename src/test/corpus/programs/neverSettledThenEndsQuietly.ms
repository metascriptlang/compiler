// @stdout: waiting
// @exit: 0
// note: a callback registered on a promise nothing settles is still held by that promise when the
//   program ends, as in Node, which exits 0 without running it; it is not a leak.

new Promise<string>((resolve: (value: string) => void): void => {}).then((value: string): void => { console.log(value); });
console.log("waiting");
