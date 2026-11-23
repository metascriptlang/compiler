// Fixture for src/test/guard/testRunnerReportsSignal.ms — NOT part of any suite. The program overflows its own stack.

function deeper(n: int32): int32 {
	return deeper(n + 1) + 1;
}

console.log(String(deeper(0)));
