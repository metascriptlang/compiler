/** True when a `T` owns no managed memory (string, array, `Vec`, class, interface, closure) and declares no lifecycle hook, so its bytes can be copied or mapped as they are. Answered while compiling, per instance: `when (isPlainData<T>()) { … }`. */
@builtin("IsPlainData")
export extern function isPlainData<T>(): boolean;

/** True when every slot that stores a `T` holds its own value that can later change in place (a value struct, tuple, `Vec`, fixed array); false when slots may share one `T` (numbers, booleans, enums, strings, references). Answered while compiling, per instance. */
@builtin("NeedsCopy")
export extern function needsCopy<T>(): boolean;

/** True when `T` is an array `E[]`. Answered while compiling, per instance. */
@builtin("IsArray")
export extern function isArray<T>(): boolean;

@builtin("HoldsArray")
export extern function holdsArray<T>(x: T): boolean;

/** True when `T` is an object in the TypeScript sense, the question `T extends object` asks: a class, an interface, a struct, an array, a tuple or a function; false for numbers, booleans, strings, enums, literals and `null`. Answered while compiling, per instance. */
@builtin("IsObject")
export extern function isObject<T>(): boolean;

/** True when `T` is a plain object: an interface, a struct, an object-literal type, an array or a tuple, holding data and no behaviour of its own; false for a class instance, a function or closure, a `Proxy`, and everything `isObject<T>()` is false for. A distinct answers as its base. Answered while compiling, per instance. */
@builtin("IsPlainObject")
export extern function isPlainObject<T>(): boolean;

/** True when `T` is a builtin scalar (an integer, float, `number`, `boolean` or `char`), so a `Map` or `Set` keyed by `T` hashes and compares it with the std's own `hash` and `==`; false for a distinct, enum, string, struct, tuple, nullable and every object, which may carry a user's. Answered while compiling, per instance. */
@builtin("BuiltinKeyOps")
export extern function builtinKeyOps<T>(): boolean;
