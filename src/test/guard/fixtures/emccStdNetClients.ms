import { connect } from "std/core/websocket";

// fetch on emcc runs on the browser's XMLHttpRequest, which node lacks; guard emccBrowserFetch runs it in a browser.
const ws = await connect("ws://127.0.0.1:9/");
console.log(ws.ok ? "connected" : `websocket ${ws.error.message.split(" (")[0]}`);
