export struct Box { n: int32; }
export struct Wrap<T> { v: T; }
export function from<T>(this typeof Box, arr: T[]): int32 { return arr.length as int32; }
export function from<T>(this typeof Box, w: Wrap<T>): int32 { return 100; }
