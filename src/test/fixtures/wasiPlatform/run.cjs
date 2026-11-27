const assert = require('node:assert/strict');
const fs = require('node:fs');
const { WASI } = require('node:wasi');

async function main() {
    const [file, mode = 'plain'] = process.argv.slice(2);
    const wasi = new WASI({ version: 'preview1', args: [file], env: {}, returnOnExit: true });
    const calls = [];
    let instance;
    const module = await WebAssembly.compile(fs.readFileSync(file));
    instance = await WebAssembly.instantiate(module, {
        wasi_snapshot_preview1: wasi.wasiImport,
        host: {
            value(key) {
                calls.push(['value', key]);
                assert.ok(key === 1 || key === 2);
                return key === 1 ? 9 : 2;
            },
            finish(value) { calls.push(['finish', value]); },
        },
    });
    assert.equal(wasi.start(instance), 0);
    if (mode === 'host') {
        assert.deepEqual(calls, [['value', 1], ['value', 2], ['finish', 7]]);
        console.log('host=7');
    } else {
        assert.deepEqual(calls, []);
    }
}

main().catch(error => {
    console.error(error);
    process.exitCode = 1;
});
