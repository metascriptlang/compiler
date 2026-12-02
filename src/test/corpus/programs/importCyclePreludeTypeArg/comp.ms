import { errorRows } from "./main";
import { mount } from "./host";
export function later(): string { return "!" + mount(0); }
export function again(): string { return errorRows((e) => () => e().message); }
