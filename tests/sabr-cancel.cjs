const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

async function check() {
    const sent = [], cancelled = [], results = [];
    const context = vm.createContext({
        setTimeout, clearTimeout,
        __fonNative: {
            fetch(id) { sent.push(id); },
            cancelFetch(id) { cancelled.push(id); },
            done(id, error, info) { results.push({id, error, ...JSON.parse(info)}); }
        },
        FonSabr: {
            buildSabrFormat: format => format,
            EnabledTrackTypes: {AUDIO_ONLY: 1},
            SabrStream: class {
                constructor({fetchFunction}) { this.fetch = fetchFunction; }
                on() {}
                async abort() {}
                start() {
                    return {audioStream: {getReader: () => ({
                        read: async () => {
                            await this.fetch('first');
                            await this.fetch('second');
                            return {done: true};
                        }
                    })}};
                }
            }
        }
    });
    vm.runInContext(fs.readFileSync('Fon/Solver/sabr.runtime.txt', 'utf8'), context);
    async function until(predicate) {
        for (let i = 0; i < 100; i++) {
            if (predicate()) return;
            await new Promise(resolve => setTimeout(resolve, 5));
        }
        throw Error('Timed out');
    }
    const formats = [{hasAudio: true, itag: 140, mimeType: 'audio/mp4'}];
    for (const id of [8, 9]) context.__fonSabrDownload({id, formats});
    await until(() => sent.length === 2);
    context.__fonSabrCancel(8);
    context.__fonSabrCancel(8);
    assert.deepEqual(cancelled, [1]);
    context.__fonFetchDone(1, 200, '', '', ''); // late reply for cancelled job
    context.__fonFetchDone(2, 200, '', '', '');
    await until(() => sent.length === 3);
    context.__fonFetchDone(3, 403, '', '', '');
    await until(() => results.length === 2);
    assert.deepEqual(results.map(r => [r.id, r.error, r.responses, r.firstHTTPStatus, r.lastHTTPStatus]),
                     [[8, 'отменено', 0, null, null], [9, 'HTTP 403', 2, 200, 403]]);
    assert.deepEqual(cancelled, [1]);
    const controller = new context.AbortController();
    const pending = context.__fonFetch('test', {signal: controller.signal});
    controller.abort();
    await assert.rejects(pending, /AbortError/);
    await assert.rejects(context.__fonFetch('test', {signal: controller.signal}), /AbortError/);
    assert.deepEqual(sent, [1, 2, 3, 4]);
    assert.deepEqual(cancelled, [1, 4]);
    console.log('OK');
}
check().catch(e => { console.error(e); process.exitCode = 1; });
