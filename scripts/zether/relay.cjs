// Harness for the archived Anonymous Zether implementation. Test accounts only.
// Run inside the temporary npm workspace created by benchmark_zether.py.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const readline = require('node:readline');
const { Interface, concat, dataLength } = require('ethers');
const solc = require('solc');
const BN = require('bn.js');
const bn = require('./az/packages/anonymous.js/src/utils/bn128.js');
const utils = require('./az/packages/anonymous.js/src/utils/utils.js');
const { ElGamal } = require('./az/packages/anonymous.js/src/utils/algebra.js');
const Service = require('./az/packages/anonymous.js/src/utils/service.js');

const url = process.argv[2];
const n = Number(process.argv[3]);
assert.match(url, /^http:\/\/127\.0\.0\.1:\d+$/);
const scenario = process.argv[4] ? JSON.parse(process.argv[4]) : null;
assert([4, 8, 16, 32, 64, 128].includes(n));
const limit = scenario ? 119000000 : 15000000;
let initGas = 0;
const interval = 3600;
const hex = (x) => '0x' + x.toString(16);
const source = (path) => fs.readFileSync(path, 'utf8');
const ser = bn.serialize;
const keys = Array.from({ length: scenario ? 2 * n : n }, () => utils.createAccount());
const funds = scenario ? scenario.funds : keys.map((_, i) => (i < 2 ? 100 : 5));
assert.equal(keys.length, funds.length);
let owner, relay, zsc, epoch;

function compile() {
  const path = 'az/packages/protocol/contracts/';
  const input = {
    language: 'Solidity',
    sources: { 'ZSC.sol': { content: source(path + 'ZSC.sol') } },
    settings: {
      optimizer: { enabled: true, runs: 200 },
      evmVersion: 'istanbul',
      outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object'] } },
    },
  };
  const result = JSON.parse(
    solc.compile(JSON.stringify(input), {
      import: (file) => ({
        contents: source((file.startsWith('@openzeppelin/') ? 'node_modules/' : path) + file),
      }),
    }),
  );
  for (const e of result.errors || []) if (e.severity === 'error') throw Error(e.formattedMessage);
  return result.contracts;
}

async function rpc(method, ...params) {
  const response = await fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method, params }),
  });
  const { result, error } = await response.json();
  if (error) throw Error(method + ' ' + error.message);
  return result;
}

async function send(to, data, from = owner) {
  const hash = await rpc('eth_sendTransaction', { from, to, data, gas: hex(limit) });
  let receipt;
  for (let i = 0; i < 200; i++) {
    receipt = await rpc('eth_getTransactionReceipt', hash);
    if (receipt) break;
    await new Promise((done) => setTimeout(done, 10));
  }
  assert(receipt, 'missing transaction receipt');
  assert.equal(Number(receipt.status), 1, 'failed local transaction ' + hash + ' gas=' + Number(receipt.gasUsed));
  return receipt;
}

async function setup() {
  assert.equal(Number(await rpc('eth_chainId')), 31337);
  [owner, relay] = await rpc('eth_accounts');
  const artifacts = compile();
  async function deploy(name, ...args) {
    const artifact = artifacts[name + '.sol'][name];
    const abi = new Interface(artifact.abi);
    const code = concat(['0x' + artifact.evm.bytecode.object, abi.encodeDeploy(args)]);
    const address = (await send(undefined, code)).contractAddress;
    const encode = (fn, ...args) => abi.encodeFunctionData(fn, args);
    return { address, abi, encode, transact: (fn, ...args) => send(address, encode(fn, ...args)) };
  }
  const cash = await deploy('CashToken');
  const ip = await deploy('InnerProductVerifier');
  const z = await deploy('ZetherVerifier', ip.address);
  const burn = await deploy('BurnVerifier', ip.address);
  zsc = await deploy('ZSC', cash.address, z.address, burn.address, interval);
  const supply = scenario ? funds.reduce((a, b) => a + b) : 1000;
  await cash.transact('mint', owner, supply);
  await cash.transact('approve', zsc.address, supply);
  const current = Number((await rpc('eth_getBlockByNumber', 'latest', false)).timestamp);
  epoch = Math.floor(current / interval) + 2;
  await rpc('evm_setNextBlockTimestamp', (epoch - 1) * interval + 1);
  for (const [i, k] of keys.entries()) {
    const register = await zsc.transact('register', ser(k.y), ...utils.sign(zsc.address, k));
    const fund = await zsc.transact('fund', ser(k.y), funds[i]);
    initGas += Number(register.gasUsed) + Number(fund.gasUsed);
  }
  await advance(epoch);
}

async function advance(e) {
  await rpc('evm_setNextBlockTimestamp', e * interval + 1);
  await rpc('evm_mine');
}

async function state(e, expected) {
  const call = zsc.encode(
    'simulateAccounts',
    keys.map((k) => ser(k.y)),
    e,
  );
  const data = await rpc('eth_call', { to: zsc.address, data: call }, 'latest');
  const [entries] = zsc.abi.decodeFunctionResult('simulateAccounts', data);
  const balances = entries.map((x) => ElGamal.deserialize(x));
  balances.forEach((ct, i) => {
    const actual = ct.left().add(ct.right().mul(keys[i].x.redNeg()));
    assert(actual.eq(ElGamal.base.g.mul(new BN(expected[i]))), 'balance mismatch at ' + i);
  });
  return balances;
}

// Fix the parties in opposite-parity positions as required by the upstream
// prover. Querying balances and encoding calldata are outside the timed path.
function payment(entries, e, payer, receiver, value, available, ids = keys.map((_, i) => i)) {
  const readyStart = performance.now();
  assert.equal(ids.length, n);
  assert.equal(new Set(ids).size, n);
  assert(ids.includes(payer) && ids.includes(receiver) && payer !== receiver);
  const order = [payer, receiver, ...ids.filter((i) => i !== payer && i !== receiver)];
  const y = order.map((i) => keys[i].y);
  const sk = keys[payer].x;
  const start = performance.now();
  const r = bn.randomScalar();
  const d = bn.curve.g.mul(r);
  const deltas = y.map((pk, i) => {
    const change = i === 0 ? -value : i === 1 ? value : 0;
    return new ElGamal(ElGamal.base.g.mul(new BN(change)).add(pk.mul(r)), d);
  });
  const next = order.map((i, j) => entries[i].add(deltas[j]));
  const u = utils.u(e, sk);
  const mid = performance.now();
  const proof = Service.proveTransfer(
    next,
    deltas,
    y,
    e,
    sk,
    r,
    value,
    available - value,
    [0, 1],
    0,
  ).serialize();
  const end = performance.now();
  const data = zsc.encode(
    'transfer',
    deltas.map((x) => ser(x.left())),
    ser(d),
    y.map(ser),
    ser(u),
    proof,
    ser(bn.zero),
  );
  return { data, proof_bytes: dataLength(proof), prepare_ms: mid - start, prove_ms: end - mid,
    ready_ms: performance.now() - readyStart };
}

// The log experiment starts the measured pair after the same 16 payments.
// Advance local time between history payments so credits can be spent.
async function history() {
  assert(!scenario && n === 16);
  const balances = funds.slice();
  const receipts = [];
  for (let h = 0; h < 16; h++) {
    const [a, b] = h % 2 === 0 ? [3, 4] : [4, 3];
    const p = payment(await state(epoch, balances), epoch, a, b, 1, balances[a]);
    const tx = await send(zsc.address, p.data, relay);
    const block = await rpc('eth_getBlockByHash', tx.blockHash, false);
    assert.equal(Math.floor(Number(block.timestamp) / interval), epoch);
    balances[a]--;
    balances[b]++;
    receipts.push({ height: h + 1, payer: a, recipient: b, gas: Number(tx.gasUsed) });
    await advance(++epoch);
  }
  assert.deepEqual(balances, funds);
  await state(epoch, funds);
  return { receipts };
}

async function trial() {
  const initial = await state(epoch, funds);
  const transfers = scenario ? scenario.transfers : [
    { payer: 0, payee: 2, amount: 40 }, { payer: 1, payee: 2, amount: 40 },
  ];
  const [first, second] = transfers.map(({ ids, payer, payee, amount }) =>
    payment(initial, epoch, payer, payee, amount, funds[payer], ids));
  const post = funds.slice();
  for (const { payer, payee, amount } of transfers) {
    post[payer] -= amount;
    post[payee] += amount;
  }
  const sendPayment = async (pkt) => {
    const rec = await send(zsc.address, pkt.data, relay);
    const block = await rpc('eth_getBlockByHash', rec.blockHash, false);
    assert.equal(Math.floor(Number(block.timestamp) / interval), epoch);
    return {
      gas: Number(rec.gasUsed),
      calldata_bytes: dataLength(pkt.data),
      proof_bytes: pkt.proof_bytes,
      ready_ms: pkt.ready_ms,
    };
  };
  const one = await sendPayment(first);
  const two = await sendPayment(second);
  await state(epoch, funds);
  await state(epoch + 1, post);
  return { prepare_ms: first.prepare_ms, prove_ms: first.prove_ms, first: one, second: two };
}

async function policy() {
  const initial = await state(epoch, funds);
  const first = payment(initial, epoch, 0, 2, 40, 100);
  const again = payment(initial, epoch, 0, 1, 55, 100);
  // Both submissions are valid separately in the initial state.
  await rpc('eth_call', { from: relay, to: zsc.address, data: again.data }, 'latest');
  await send(zsc.address, first.data, relay);
  await state(epoch, funds);
  await assert.rejects(
    rpc('eth_call', { from: relay, to: zsc.address, data: again.data }, 'latest'),
    /Nonce already seen/,
  );
  const post = [60, 100, 45, ...funds.slice(3)];
  await state(epoch + 1, post);
  await advance(epoch + 1);
  const forward = payment(await state(epoch + 1, post), epoch + 1, 2, 3, 25, 45);
  await send(zsc.address, forward.data, relay);
  await state(epoch + 2, [60, 100, 20, 30, ...funds.slice(4)]);
  return { before: 5, after: 45, second_same_payer: 'nonce rejected', forward_after_rollover: true };
}

(async () => {
  await setup();
  console.log(JSON.stringify({ ready: true, initGas }));
  for await (const cmd of readline.createInterface({ input: process.stdin })) {
    if (cmd === 'history') {
      console.log(JSON.stringify(await history()));
      continue;
    }
    assert(cmd === 'trial' || (!scenario && cmd === 'policy'));
    const snap = await rpc('evm_snapshot');
    const out = await (cmd === 'policy' ? policy() : trial());
    assert(await rpc('evm_revert', snap));
    console.log(JSON.stringify(out));
  }
})().catch((e) => {
  console.error(e);
  process.stdin.destroy();
  process.exitCode = 1;
});
