// The selector behind the event loop reports a listening socket readable once a client
// connected, reports a connected socket writable, and reports nothing for an fd unregistered:
// register, poll and unregister through the epoll backend on Linux and the kqueue backend on macOS.
//
// @skip-js: binds the selector's C bridge; the JS backend has none
// @skip-raiser: the selector bridge is C only
// @stdout: listener readable 1
// @stdout: client writable 1
// @stdout: after unregister 0
// @exit: 0
import { createSelector, destroySelector, selectorRegister, selectorUnregister, selectorPoll, eventFd, eventFlags, EVENT_READ, EVENT_WRITE } from "std/runtime/selector";
import { createSocket, bind, listen, connect, close, setNonBlocking } from "std/net";

let server = createSocket();
let port = 39417;
while (bind(server, "127.0.0.1", port) < 0 || listen(server, 4) < 0) {
	close(server);
	server = createSocket();
	port += 1;
}
setNonBlocking(server);
const client = createSocket();
connect(client, "127.0.0.1", port);

const sel = createSelector();
selectorRegister(sel, server, EVENT_READ);
const readable = selectorPoll(sel, 1000);
let listenerReadable = 0;
for (let i = 0; i < readable; i++) {
	if (eventFd(i) == server && (eventFlags(i) & EVENT_READ) != 0) listenerReadable++;
}
console.log(`listener readable ${listenerReadable}`);

selectorRegister(sel, client, EVENT_WRITE);
const writable = selectorPoll(sel, 1000);
let clientWritable = 0;
for (let i = 0; i < writable; i++) {
	if (eventFd(i) == client && (eventFlags(i) & EVENT_WRITE) != 0) clientWritable++;
}
console.log(`client writable ${clientWritable}`);

selectorUnregister(sel, client);
const left = selectorPoll(sel, 0);
let stillClient = 0;
for (let i = 0; i < left; i++) {
	if (eventFd(i) == client) stillClient++;
}
console.log(`after unregister ${stillClient}`);
destroySelector(sel);
close(client);
close(server);
