export type AtomicInteger = int8 | int16 | int32 | int64 | uint8 | uint16 | uint32 | uint64;
export type AtomicValue = AtomicInteger | boolean;
export enum MemoryOrder {
	Relaxed,
	Consume,
	Acquire,
	Release,
	AcquireRelease,
	SequentiallyConsistent,
}

export type AtomicPlain<T> = T extends int32 ? (int32 extends T ? T : "Atomic<T> takes an integer, a boolean or a raw address, not an enum") : T extends AtomicValue ? T : T extends Ptr<void> ? T : T extends null ? T : "Atomic<T> takes an integer, a boolean or a raw address (a Ptr<U>, with or without null)";

when (js || raiser) {
	export type Cell<T> = T;

	@builtin("AtomicCell")
	export struct Atomic<T extends AtomicPlain<T>> {
		private value: Cell<T>;
	}

	function atomic_load_explicit<T>(ref location: Cell<T>, order: MemoryOrder): T {
		return location;
	}

	function atomic_store_explicit<T>(ref location: Cell<T>, value: T, order: MemoryOrder): void {
		location = value;
	}

	function atomic_exchange_explicit<T>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old = location;
		location = value;
		return old;
	}

	function atomic_compare_exchange_strong_explicit<T>(ref location: Cell<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
		if (location == expected) {
			location = desired;
			return true;
		}
		expected = location;
		return false;
	}

	function atomic_compare_exchange_weak_explicit<T>(ref location: Cell<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
		return atomic_compare_exchange_strong_explicit<T>(location, expected, desired, success, failure);
	}

	@inline
	function compareExchangeCell<T>(ref location: Cell<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
		return atomic_compare_exchange_strong_explicit<T>(location, expected, desired, success, failure);
	}

	@inline
	function compareExchangeWeakCell<T>(ref location: Cell<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
		return atomic_compare_exchange_weak_explicit<T>(location, expected, desired, success, failure);
	}

	function wrapToWidth<T extends AtomicInteger>(sum: uint64): T {
		const unusedBits = (64 - 8 * sizeof(T)) as uint64;
		return (int64Bits(sum << unusedBits) >> (unusedBits as int64)) as T;
	}

	function atomic_fetch_add_explicit<T extends AtomicInteger>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old: T = location;
		location = wrapToWidth<T>((old as uint64) + (value as uint64));
		return old;
	}

	function atomic_fetch_sub_explicit<T extends AtomicInteger>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old: T = location;
		location = wrapToWidth<T>((old as uint64) - (value as uint64));
		return old;
	}

	function atomic_fetch_and_explicit<T extends AtomicInteger>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old = location;
		location = (old & value) as T;
		return old;
	}

	function atomic_fetch_or_explicit<T extends AtomicInteger>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old = location;
		location = (old | value) as T;
		return old;
	}

	function atomic_fetch_xor_explicit<T extends AtomicInteger>(ref location: Cell<T>, value: T, order: MemoryOrder): T {
		const old = location;
		location = (old ^ value) as T;
		return old;
	}

	@inline
	function lower(order: MemoryOrder): MemoryOrder {
		return order;
	}
} else {
	@include("stdatomic.h");

	extern enum memory_order {
		memory_order_relaxed,
		memory_order_consume,
		memory_order_acquire,
		memory_order_release,
		memory_order_acq_rel,
		memory_order_seq_cst,
	}

	extern type AtomicInt8: int8 from "_Atomic int8_t";
	extern type AtomicInt16: int16 from "_Atomic int16_t";
	extern type AtomicInt32: int32 from "_Atomic int32_t";
	extern type AtomicInt64: int64 from "_Atomic int64_t";
	extern type AtomicUint8: uint8 from "_Atomic uint8_t";
	extern type AtomicUint16: uint16 from "_Atomic uint16_t";
	extern type AtomicUint32: uint32 from "_Atomic uint32_t";
	extern type AtomicUint64: uint64 from "_Atomic uint64_t";
	extern type AtomicBool: boolean from "_Atomic bool";
	extern type AtomicPtr: Ptr<void> | null from "void* _Atomic";

	export type Cell<T> = T extends int8 ? AtomicInt8
		: T extends int16 ? AtomicInt16
		: T extends int32 ? AtomicInt32
		: T extends int64 ? AtomicInt64
		: T extends uint8 ? AtomicUint8
		: T extends uint16 ? AtomicUint16
		: T extends uint32 ? AtomicUint32
		: T extends uint64 ? AtomicUint64
		: T extends boolean ? AtomicBool
		: T extends Ptr<void> ? AtomicPtr
		: T extends null ? AtomicPtr
		: never;

	@builtin("AtomicCell")
	export struct Atomic<T extends AtomicPlain<T>> {
		private value: Cell<T>;
	}

	extern function atomic_load_explicit<T>(ref location: Cell<T>, order: memory_order): T;
	extern function atomic_store_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): void;
	extern function atomic_exchange_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;
	extern function atomic_compare_exchange_strong_explicit<T>(ref location: Cell<T>, ref expected: T, desired: T, success: memory_order, failure: memory_order): boolean;
	extern function atomic_compare_exchange_weak_explicit<T>(ref location: Cell<T>, ref expected: T, desired: T, success: memory_order, failure: memory_order): boolean;
	extern function atomic_fetch_add_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;
	extern function atomic_fetch_sub_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;
	extern function atomic_fetch_and_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;
	extern function atomic_fetch_or_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;
	extern function atomic_fetch_xor_explicit<T>(ref location: Cell<T>, value: T, order: memory_order): T;

	type CasSlot<T> = T extends Ptr<void> ? Ptr<void> : T extends null ? Ptr<void> | null : T;

	@inline
	function compareExchangeCell<T>(ref location: Cell<T>, ref expected: T, desired: T, success: memory_order, failure: memory_order): boolean {
		let slot: CasSlot<T> = expected;
		const done = atomic_compare_exchange_strong_explicit<CasSlot<T>>(location, slot, desired, success, failure);
		expected = slot as NonNullable<T>;
		return done;
	}

	@inline
	function compareExchangeWeakCell<T>(ref location: Cell<T>, ref expected: T, desired: T, success: memory_order, failure: memory_order): boolean {
		let slot: CasSlot<T> = expected;
		const done = atomic_compare_exchange_weak_explicit<CasSlot<T>>(location, slot, desired, success, failure);
		expected = slot as NonNullable<T>;
		return done;
	}

	@inline
	function lower(order: MemoryOrder): memory_order {
		if (order == MemoryOrder.Relaxed) return memory_order.memory_order_relaxed;
		if (order == MemoryOrder.Consume) return memory_order.memory_order_consume;
		if (order == MemoryOrder.Acquire) return memory_order.memory_order_acquire;
		if (order == MemoryOrder.Release) return memory_order.memory_order_release;
		if (order == MemoryOrder.AcquireRelease) return memory_order.memory_order_acq_rel;
		return memory_order.memory_order_seq_cst;
	}
}

@inline
export function compareExchangeFailureOrder(order: MemoryOrder): MemoryOrder {
	if (order == MemoryOrder.Release) return MemoryOrder.Relaxed;
	if (order == MemoryOrder.AcquireRelease) return MemoryOrder.Acquire;
	return order;
}

@error("an Atomic<T> is one cell that threads share through its operations, so a copy would be a second cell the others never see; pass it through a 'ref' parameter or keep it where it is")
function onCopy<T extends AtomicPlain<T>>(this ref dest: Atomic<T>, src: Atomic<T>): void {
	throw new Error("internal: the copy of an Atomic is unavailable and the analyzer refuses each site that needs it");
}

export function create<T extends AtomicPlain<T>>(this typeof Atomic, value: T): Atomic<T> {
	return { value: value };
}

@inline
export function load<T extends AtomicPlain<T>>(this ref a: Atomic<T>, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_load_explicit<T>(a.value, lower(order));
}

@inline
export function store<T extends AtomicPlain<T>>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): void {
	atomic_store_explicit<T>(a.value, value, lower(order));
}

@inline
export function exchange<T extends AtomicPlain<T>>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_exchange_explicit<T>(a.value, value, lower(order));
}

@inline
export function compareExchange<T extends AtomicPlain<T>>(this ref a: Atomic<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
	return compareExchangeCell<T>(a.value, expected, desired, lower(success), lower(failure));
}

@inline
export function compareExchange<T extends AtomicPlain<T>>(this ref a: Atomic<T>, ref expected: T, desired: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): boolean {
	return compareExchangeCell<T>(a.value, expected, desired, lower(order), lower(compareExchangeFailureOrder(order)));
}

@inline
export function compareExchangeWeak<T extends AtomicPlain<T>>(this ref a: Atomic<T>, ref expected: T, desired: T, success: MemoryOrder, failure: MemoryOrder): boolean {
	return compareExchangeWeakCell<T>(a.value, expected, desired, lower(success), lower(failure));
}

@inline
export function compareExchangeWeak<T extends AtomicPlain<T>>(this ref a: Atomic<T>, ref expected: T, desired: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): boolean {
	return compareExchangeWeakCell<T>(a.value, expected, desired, lower(order), lower(compareExchangeFailureOrder(order)));
}

@inline
export function fetchAdd<T extends AtomicInteger>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_fetch_add_explicit<T>(a.value, value, lower(order));
}

@inline
export function fetchSub<T extends AtomicInteger>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_fetch_sub_explicit<T>(a.value, value, lower(order));
}

@inline
export function fetchAnd<T extends AtomicInteger>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_fetch_and_explicit<T>(a.value, value, lower(order));
}

@inline
export function fetchOr<T extends AtomicInteger>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_fetch_or_explicit<T>(a.value, value, lower(order));
}

@inline
export function fetchXor<T extends AtomicInteger>(this ref a: Atomic<T>, value: T, order: MemoryOrder = MemoryOrder.SequentiallyConsistent): T {
	return atomic_fetch_xor_explicit<T>(a.value, value, lower(order));
}
