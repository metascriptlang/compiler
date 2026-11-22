const fs = require('node:fs');
const { WASI } = require('node:wasi');

const [file] = process.argv.slice(2);
const wasi = new WASI({ version: 'preview1', args: [file], env: {}, returnOnExit: true });
WebAssembly.instantiate(fs.readFileSync(file), { wasi_snapshot_preview1: wasi.wasiImport }).then(({ instance }) => {
    process.exitCode = wasi.start(instance);
}, error => {
    console.error(error);
    process.exitCode = 1;
});
