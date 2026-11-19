export class P { name: string = "p"; }
export class Cell<T> { v: T; constructor(v: T) { this.v = v; } }
export class Bag { c: Cell<P> | null = null; }
