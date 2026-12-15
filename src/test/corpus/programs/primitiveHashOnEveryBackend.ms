// Parity program — `x.hash()` on every primitive receiver, a struct, a class instance, an enum,
// a nullable and a tuple resolves on every backend and gives the same value: the JS twin of the
// prelude carries the C prelude's hash set (string, float64, float32, boolean, char, int8..uint64,
// references) and the helpers the generic hash expands to.
//
// @stdout: 7707678244570155511 true 4464408832737858642 1749478419778270207
// @stdout: -5528939962900187677 5799120529764292453 3439647354527272255 -4180807484578341596 9001971122424596627
// @stdout: 8641844181895329213 -5940405725068231575 2530230247324136056
// @stdout: -7289413589633454718 7758622523620997168 5939363669930050165 3500917993314908855
// @stdout: -1940346007030980774 6032418331269070709 1942088072468689167 8231874320669540605
// @stdout: 8607070828476607831
// @stdout: true true
// @stdout: 8641844181895329213 -1421628222655828136 -4114244091694051573
// @stdout: -5940405725068231575 8037157307204177204 5748992208231598184
// @exit: 0

struct Point { x: int32; label: string; }
enum Color { Red, Green }
class Box { n: int32 = 0; }

function keys(): void {
	const n: number = 1.5;
	const zero: number = 0.0;
	const negZero: number = -zero;
	const nan = zero / zero;
	const f: float32 = 2.5;
	console.log(n.hash(), negZero.hash() == zero.hash(), nan.hash(), f.hash());
	const short = "a";
	const mid = "seventeen bytes!!";
	const wide = "thirty-three bytes of text, ok!!!";
	let long = "";
	for (let i = 0; i < 20; i++) long += "long text ";
	console.log(short.hash(), mid.hash(), wide.hash(), long.hash(), "héllo wörld".hash());
	const yes = true;
	const no = false;
	const c: char = 122 as char;
	console.log(yes.hash(), no.hash(), c.hash());
	const i8: int8 = -3;
	const i16: int16 = -300;
	const i32: int32 = -7;
	const i64: int64 = -9000000000;
	const u8: uint8 = 200;
	const u16: uint16 = 60000;
	const u32: uint32 = 4000000000;
	const u64: uint64 = 18446744073709551615;
	console.log(i8.hash(), i16.hash(), i32.hash(), i64.hash());
	console.log(u8.hash(), u16.hash(), u32.hash(), u64.hash());
	const p: Point = { x: 1, label: "p" };
	console.log(p.hash());
	const a = new Box();
	const b = new Box();
	console.log(a.hash() == a.hash(), a.hash() != b.hash());
}

function composite(c: Color, s: string | null, t: [int32, string]): void {
	console.log(c.hash(), s.hash(), t.hash());
}

keys();
composite(Color.Green, "a", [1, "b"]);
composite(Color.Red, null, [2, "c"]);
