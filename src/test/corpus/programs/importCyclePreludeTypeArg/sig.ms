export type Accessor<T> = distinct (() => T);
export function accessor<T>(f: () => T): Accessor<T> { return f as Accessor<T>; }
