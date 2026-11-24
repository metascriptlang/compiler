// The response body read as text, the same on every tier.

import { HttpResponse } from "./types";
import { utf8Text } from "../string/bytes";
import { rawString } from "../buffer/bytes";

// The body as text: each ill-formed UTF-8 sequence reads as U+FFFD. `bytes` holds the body untouched.
export function text(this response: HttpResponse): string {
	return utf8Text(rawString(response.bytes), false);
}
