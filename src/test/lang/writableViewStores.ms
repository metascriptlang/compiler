struct WvNote { text: string; }

function wvSetAll(s: Span<WvNote>, t: string): void {
	for (let i = 0; i < s.length; i += 1) s[i] = { text: t };
}

function wvViaRef(ref v: Vec<WvNote>): void { wvSetAll(v, "z"); }

test "a store through a writable view of a ref Vec parameter reaches the caller's Vec" {
	let notes: Vec<WvNote> = [{ text: "a" }, { text: "b" }];
	wvViaRef(notes);
	assert notes[0].text == "z" && notes[1].text == "z";
}

let wvShared: int32[] = [1, 2];

function wvReplaceThenStore(s: Span<int32>): void {
	wvShared = [7, 8];
	s[0] = 9;
}

test "a store through a writable view lands in the shared array the callee replaced, as in TS" {
	const old = wvShared;
	wvReplaceThenStore(wvShared);
	assert wvShared[0] == 7 && old[0] == 9;
}
