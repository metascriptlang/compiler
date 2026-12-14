import { render } from "./ssr";
export function mount(depth: number): string { return depth > 0 ? render() : ""; }
