const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

async function checkParallelReports() {
    const pending = new Map();
    const completed = [];
    let finish;
    const bothDone = new Promise(resolve => { finish = resolve; });
    const context = vm.createContext({
        setTimeout,
        clearTimeout,
        __fonNative: {
            done(id, error, json) {
                completed.push({id, error, ...JSON.parse(json)});
                if (id === 2) pending.get("first")({status: 403});
                if (completed.length === 2) finish();
            }
        },
        FonSabr: {
            buildSabrFormat: format => format,
            EnabledTrackTypes: {AUDIO_ONLY: 1},
            SabrStream: class {
                constructor({videoId, fetchFunction}) {
                    this.response = fetchFunction(videoId);
                }
                on() {}
                async abort() {}
                start() {
                    return {audioStream: {getReader: () => ({
                        read: () => this.response.then(({status}) => {
                            if (status !== 200) throw Error('HTTP ' + status);
                            return {done: true};
                        })
                    })}};
                }
            }
        }
    });
    vm.runInContext(fs.readFileSync('Fon/Solver/sabr.runtime.txt', 'utf8'), context);
    context.__fonFetch = id => new Promise(resolve => {
        pending.set(id, resolve);
        if (pending.size === 2) {
            pending.get('second')({status: 200});
        }
    });
    const formats = [{hasAudio: true, mimeType: 'audio/mp4', itag: 140}];
    context.__fonSabrDownload({id: 1, videoId: 'first', formats, poToken: ''});
    context.__fonSabrDownload({id: 2, videoId: 'second', formats, poToken: 'synthetic'});
    await bothDone;
    assert.deepEqual(completed.map(row => [row.id, row.firstHTTPStatus]), [[2, 200], [1, 403]]);
    assert.match(completed[0].log[0], /PO-токен в запросе: да/);
    assert.match(completed[1].log[0], /PO-токен в запросе: нет/);
    assert.equal(completed[0].error, '');
    assert.match(completed[1].error, /403/);
}

const deadline = setTimeout(() => { throw Error('Reports did not finish'); }, 2000);
checkParallelReports().then(() => {
    clearTimeout(deadline);
    console.log('OK');
}).catch(error => {
    clearTimeout(deadline);
    console.error(error);
    process.exitCode = 1;
});
