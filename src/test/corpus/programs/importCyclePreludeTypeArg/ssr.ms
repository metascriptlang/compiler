import { Accessor, accessor } from "./sig";
import { mount } from "./host";

export function serverCaught(e: Error): Accessor<Error> { return accessor<Error>((): Error => e); }
export function render(): string { return mount(0); }
