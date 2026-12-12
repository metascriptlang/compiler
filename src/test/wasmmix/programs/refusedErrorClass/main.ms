// @mixed-error: field 'tag' of error class 'TaggedError' has type 'Tag', and an error class carries a field of class type only as a std Error
// @mixed-error: field 'secret' of error class 'HiddenError' is not public, and an error crosses as a copy of its public fields
// @mixed-error: error class 'HookedError' declares a lifecycle hook, and an error crosses as a copy made field by field that would skip it
// @stdout: 3
import { size, TaggedError, HiddenError, HookedError, Tag } from "./refusedErrorClassWasm";

console.log(`${size("abc")}`);
