import { holdClock, advanceClock, releaseClock, settleClock } from "std/clock";
import { clockMs } from "std/actor";
import { accept, bind, close, connect, createSocket, listen, recvAsync, send } from "std/net";

function connectedPair(): int32[] {
	let port = (20000 + Date.now() % 20000) as int32;
	while (true) {
		const listener = createSocket();
		if (bind(listener, "127.0.0.1", port) >= 0 && listen(listener, 1) >= 0) {
			const client = createSocket();
			connect(client, "127.0.0.1", port);
			const peer = accept(listener);
			close(listener);
			return [peer, client];
		}
		close(listener);
		port = port + 1;
	}
}

function waiting(): string {
	return settleClock(0).reasons.join("; ");
}

const fds = connectedPair();
holdClock(0);
let landed = "";
const read = recvAsync(fds[1], 16).then((bytes: Buffer): void => { landed = bytes.toString(); });
let seenByTimer = "unfired";
setTimeout((): void => { seenByTimer = landed; }, 100);
console.log(`in flight before: ${waiting()}`);
const start = clockMs();
advanceClock(50);
console.log(`read waits: advanced in under a second ${clockMs() - start < 1000}, timer unfired ${seenByTimer == "unfired"}, landed '${landed}'`);
console.log(`in flight after: ${waiting()}`);
send(fds[0], "pong");
advanceClock(50);
console.log(`reply before timer: ${seenByTimer}`);
releaseClock();
close(fds[0]);
close(fds[1]);
