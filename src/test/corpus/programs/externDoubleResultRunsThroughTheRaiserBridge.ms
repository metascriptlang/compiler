// @stdout: 5|2
// @skip-js: `extern` binds a C symbol; the JS backend has no C linkage
@include("math.h")
extern function hypot(a: float64, b: float64): float64;
extern function fabs(a: float64): float64;
console.log(`${hypot(3, 4)}|${fabs(-2)}`);
