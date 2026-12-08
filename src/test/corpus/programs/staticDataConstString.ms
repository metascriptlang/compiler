// Parity program — a module `const` struct, or sized array of structs, whose fields are number and string
// literals is static data on C, and reads the same on JS and the Raiser. A const computed at start keeps its
// start-time value beside them.
//
// @stdout: tbl 7
// @stdout: b 2
// @stdout: computed 9
// @exit: 0

struct Row { label: string; n: int32 }

const ONE: Row = { label: "tbl", n: 7 };
const ROWS: Row[2] = [{ label: "a", n: 1 }, { label: "b", n: 2 }];
function nine(): int32 { return 9; }
const LATE: Row = { label: "computed", n: nine() };

function show(r: Readonly<Row>): void { console.log(`${r.label} ${r.n}`); }

show(ONE);
show(ROWS[1]);
show(LATE);
