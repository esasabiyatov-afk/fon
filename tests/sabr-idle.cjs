const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

async function check() {
    let now = 0, read, aborts = 0;
    const timers = new Map(), results = [];
    const context = vm.createContext({
        __fonNative: {
            timer(id, ms) { timers.set(id, now + ms); },
            cancel(id) { timers.delete(id); },
            chunk() {},
            done(id, error) { results.push([id, error]); }
        },
        FonSabr: {
            buildSabrFormat: f => f,
            EnabledTrackTypes: {AUDIO_ONLY: 1},
            SabrStream: class {
                on() {}
                async abort() { aborts++; }
                start() {
                    return {audioStream: {getReader: () => ({
                        read: () => new Promise(resolve => { read = resolve; })
                    })}};
                }
            }
        }
    });
    vm.runInContext(fs.readFileSync('Fon/Solver/sabr.runtime.txt', 'utf8'), context);
    function start(id) {
        context.__fonSabrDownload({id, formats: [{hasAudio: true, itag: 140, mimeType: 'audio/mp4'}]});
    }
    function advance(ms) {
        now += ms;
        for (const [id, due] of timers) if (due <= now) {
            timers.delete(id);
            context.__fonFire(id);
        }
    }
    const flush = () => new Promise(resolve => setImmediate(resolve));
    start(1);
    advance(9000);
    read({value: new Uint8Array([1])});
    await flush();
    advance(9000);
    read({value: new Uint8Array(0)});
    await flush();
    advance(999);
    assert.equal(results.length, 0);
    advance(1);
    assert.deepEqual(results, [[1, 'нет новых данных 10 с']]);
    read({done: true});
    await flush();
    start(2);
    read({done: true});
    await flush();
    start(3);
    context.__fonSabrCancel(3);
    start(4);
    context.__fonSabrCancel(4, 'слишком долго');
    assert.equal(timers.size, 0);
    start(5);
    advance(10000);
    assert.deepEqual(results.slice(1), [[2, ''], [3, 'отменено'], [4, 'слишком долго'], [5, 'нет новых данных 10 с']]);
    assert.equal(aborts, 4);
    console.log('OK');
}
check().catch(error => { console.error(error); process.exitCode = 1; });
