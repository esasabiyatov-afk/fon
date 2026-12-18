const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const read = path => fs.readFileSync(path, 'utf8');
const template = read('Fon/DirectStream.swift').split('context.evaluateScript("""')[1].split('"""')[0];

function check(lib, core) {
    const script = template.replace(/\\\((lib|core)\)/g, (_, key) => ({lib, core})[key]);
    const context = vm.createContext({});
    vm.runInContext(script, context, {timeout: 2000});
    const result = context.jsc({
        type: 'preprocessed', preprocessed_player: '_result.n = s => s + "!"',
        requests: [{type: 'n', challenges: ['test']}]
    });
    assert.equal(result.responses[0].data.test, 'test!');
}

const lib = read('Fon/Solver/yt.solver.lib.min.txt');
const core = read('Fon/Solver/yt.solver.core.min.txt');
check(lib, core);
check(lib + '\nlib = {lib: lib};', `
    var jsc = {default: (function(meriyah, astring) {
        ${core}
        return jsc;
    })(require('meriyah'), require('astring'))};
`);
assert.throws(() => check(lib, 'var jsc = require("other");'), /Unknown solver module/);
assert.throws(() => check(lib, 'var jsc = {};'), /Invalid solver export/);
const cloneDependent = lib + `
    const originalParse = lib.meriyah.parse;
    lib.meriyah.parse = function(source, options) {
        const tree = originalParse(source, options);
        const copy = structuredClone(tree);
        if (copy === tree || copy.body[0] === tree.body[0])
            throw Error("Parser clone shares nodes");
        return copy;
    };
`;
const brokenParser = lib + '\nlib.meriyah.parse = () => { throw Error("Parser failure"); };';
assert.throws(() => check(brokenParser, core), /Parser failure/);
check(cloneDependent, core);
if (process.argv.length === 4) check(read(process.argv[2]), read(process.argv[3]));
console.log('OK');
