// @stdout: rebound 90 7,8,9 | X r,s,t | 90 7,8,9 | X r,s,t | 90 7,7,7,7 4,5,6 | 90 7,7,7,7 4,5,6
// @skip-raiser: the Raiser keeps a view source as a copy of a value array, so it refuses a writable view whose array another path replaces; C and JS keep the replaced array alive under the view and print this result
struct Item { tags: int32[]; }

let nums: int32[] = [1, 2, 3];
let words: string[] = ["a", "b", "c"];
let items: Item[] = [{ tags: [1, 2, 3] }, { tags: [4, 5, 6] }];

function churn(): int32 {
	const spare: int32[][] = [];
	for (let i = 0; i < 64; i++) spare.push([0, 0, 0, 0, 0, 0, 0, 0]);
	return spare.length;
}

function storeAfterReplace(view: Span<int32>): int32 { nums = [7, 8, 9]; churn(); view[0] = 90; return view[0]; }
function storeWordAfterReplace(view: Span<string>): string { words = ["r", "s", "t"]; churn(); view[0] = "X"; return view[0]; }
function viaRef(ref a: int32[]): int32 { return storeAfterReplace(a); }
function viaRefWords(ref a: string[]): string { return storeWordAfterReplace(a); }

function replaceThroughClosure(): string {
	let local: int32[] = [1, 2, 3];
	const replace = (): void => { local = [7, 8, 9]; };
	const store = (view: Span<int32>, k: () => void): int32 => { k(); churn(); view[0] = 90; return view[0]; };
	const stored = store(local, replace);
	return `${stored} ${local.join(",")}`;
}

function replaceWordsThroughClosure(): string {
	let local: string[] = ["a", "b", "c"];
	const replace = (): void => { local = ["r", "s", "t"]; };
	const store = (view: Span<string>, k: () => void): string => { k(); churn(); view[0] = "X"; return view[0]; };
	const stored = store(local, replace);
	return `${stored} ${local.join(",")}`;
}

function storeBesideOwner(view: Span<int32>, owners: Span<Item>): int32 { owners[0] = { tags: [7, 7, 7, 7] }; churn(); view[0] = 90; return view[0]; }
function viaOwnerSpan(ref tags: int32[]): int32 { return storeBesideOwner(tags, items); }
function storeAfterOwnerReplaced(view: Span<int32>): int32 { items[0] = { tags: [7, 7, 7, 7] }; churn(); view[0] = 90; return view[0]; }
function viaOwnerArray(ref tags: int32[]): int32 { return storeAfterOwnerReplaced(tags); }

const first = viaRef(nums);
const second = viaRefWords(words);
const third = viaOwnerSpan(items[0].tags);
const ownerSpan = `${third} ${items[0].tags.join(",")} ${items[1].tags.join(",")}`;
items = [{ tags: [1, 2, 3] }, { tags: [4, 5, 6] }];
const fourth = viaOwnerArray(items[0].tags);
console.log(`rebound ${first} ${nums.join(",")} | ${second} ${words.join(",")} | ${replaceThroughClosure()} | ${replaceWordsThroughClosure()} | ${ownerSpan} | ${fourth} ${items[0].tags.join(",")} ${items[1].tags.join(",")}`);
