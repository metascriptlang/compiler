import { createClient } from "std/core/fetch";

export function redirects(): int32 { return createClient().maxRedirects; }
