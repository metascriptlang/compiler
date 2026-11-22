// A lend that a race or a timer widens past its call stays refused
//
// INVARIANT (ULTRALOCK V6, T2): an awaited `Promise.race` over a lending actor CALL joins the call
//   at the scope exit, and a timer armed before the call may only touch what it was handed
//   that is not lent. Every other shape keeps the lend open where the caller can write it:
//   a raced promise bound to a name, a race kept in a local and awaited later, a promise stored in a
//   field, a write to the lent field after the race, and a timer closure that writes the lent field
//   through an alias or through `this`. Each is a compile error naming the lent root.
//
// WHAT IT CATCHES: a refusal loosened past what the race and the timer admit.
//
// RED MEANS: the sender writes a box the actor reads on another thread, or the actor reads it after
//   the frame that owns it left.
//
// The legal neighbours (the race, the timer that touches only a gate) are pinned by the corpus
// programs actorCallLendRaces and actorCallLendTimerSends.
//
// GUARD-JS
// GUARD-CHECK-FAIL 'this' is lent to the actor call of 'read'

import { stop, ExitReason } from "std/actor";

interface Box { n: int32; }

actor Reader {
	read(b: Box): int32 { await sleepAsync(2); return b.n; }
}

async function after(ms: int32): Promise<int32> { await sleepAsync(ms); return -1; }

actor Lender {
	reader: Reader = new Reader();
	box: Box = { n: 7 };
	held: Promise<int32> | null = null;

	named(): int32 {
		const p = this.reader.read(this.box); // GUARD-REFUSED
		return await Promise.race([p, after(5)]);
	}

	kept(): int32 {
		const r = Promise.race([this.reader.read(this.box), after(5)]); // GUARD-REFUSED
		return await r;
	}

	inField(): int32 {
		this.held = this.reader.read(this.box); // GUARD-REFUSED
		return 1;
	}

	writeAfter(): int32 {
		const v = await Promise.race([this.reader.read(this.box), after(5)]); // GUARD-REFUSED
		this.box.n = 9;
		return v;
	}

	aliasTimer(): int32 {
		const b = this.box;
		setTimeout(() => { b.n = 9; }, 5);
		return await this.reader.read(this.box); // GUARD-REFUSED
	}

	thisTimer(): int32 {
		setTimeout(() => { this.box.n = 9; }, 5);
		return await this.reader.read(this.box); // GUARD-REFUSED
	}
}

const l = new Lender();
console.log(`${await l.named()}${await l.kept()}${await l.inField()}${await l.writeAfter()}${await l.aliasTimer()}${await l.thisTimer()}`);
stop(l.pid, ExitReason.Normal);
