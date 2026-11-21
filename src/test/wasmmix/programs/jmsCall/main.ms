// @columns: js, mixed
// @stdout: 5
// @stdout: É✓ABBC|bb|none
// @stdout: 43 42
// @stdout: caught [bad é✓]
import { measure, shouted, twin, recover } from "./jmsCallWasm";
import { jmsAnswer } from "./jmsCallTwin";

console.log(`${measure(3, 4)}`);
console.log(shouted("é✓abbc"));
console.log(`${twin()} ${jmsAnswer()}`);
console.log(recover("é✓"));
