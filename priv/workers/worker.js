// The other end of a box written in JavaScript, or holding WebAssembly.
// One line of JSON in, one line of JSON out, for as long as the box lives.
const readline = require('readline');
const vm = require('vm');

const say = (answer) => process.stdout.write(JSON.stringify(answer) + '\n');
// what the box's code prints must not be taken for an answer
console.log = console.error;

let box = null;
let wasm = null;

const ops = {
  load(m) {
    const context = vm.createContext({ console });
    vm.runInContext(m.source, context, { filename: 'box.js' });
    if (typeof context.handle !== 'function') throw new Error('the source defines no function named handle');
    box = context;
    return { ok: true };
  },
  init(m) {
    const state = typeof box.init === 'function' ? box.init(m.config) : null;
    return { state: state === undefined ? null : state };
  },
  handle(m) {
    return box.handle(m.port, m.payload, m.state);
  },
  wasm_load(m) {
    const module = new WebAssembly.Module(Buffer.from(m.module, 'base64'));
    const instance = new WebAssembly.Instance(module, {});
    if (typeof instance.exports[m.export] !== 'function') {
      const have = Object.keys(instance.exports).filter((k) => typeof instance.exports[k] === 'function');
      throw new Error(`the module exports no function named ${m.export}; it exports ${have.join(', ') || 'none'}`);
    }
    wasm = instance.exports[m.export];
    return { ok: true, takes: wasm.length };
  },
  wasm_call(m) {
    const value = wasm(...m.args);
    return { value: typeof value === 'bigint' ? Number(value) : value };
  },
};

readline.createInterface({ input: process.stdin, terminal: false }).on('line', (line) => {
  try {
    const m = JSON.parse(line);
    const answer = ops[m.op](m);
    if (answer === undefined) throw new Error('handle returned nothing');
    say(answer);
  } catch (e) {
    let where = '';
    const at = /box\.js:(\d+)/.exec(String(e.stack));
    if (at) where = `line ${at[1]}: `;
    say({ error: `${where}${e.name}: ${e.message}` });
  }
});
