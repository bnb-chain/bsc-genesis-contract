const assert = require('node:assert/strict')
const test = require('node:test')
const { Interface, ZeroAddress, getAddress, id, keccak256, toBeHex } = require('ethers')
const { checkSafe, hashes, abi } = require('./check-quiet-mode-safe')

const iface = new Interface(abi)
const address = n => getAddress(toBeHex(n, 20))
const wallet = address(100)
const owners = [11, 12, 13, 14, 15].map(address)
const fixture = name => require(`../out/quiet-mode-safe/${name}.json`).deployedBytecode

test('runtime hashes match the verified Safe release', () => {
  for (const [name, hash] of Object.entries(hashes)) assert.equal(keccak256(fixture(name)), hash)
})

function provider(overrides = {}) {
  const slots = {
    0: 200,
    [id('fallback_manager.handler.address')]: 300,
    [id('guard_manager.guard.address')]: 0,
    ...overrides.slots,
  }
  const code = {
    [wallet]: fixture('SafeProxy'),
    [address(200)]: fixture('Safe'),
    [address(300)]: fixture('CompatibilityFallbackHandler'),
    ...overrides.code,
  }
  const calls = {
    getProtector: [ZeroAddress],
    getOwners: [owners],
    getThreshold: [3],
    getModulesPaginated: [[], address(1)],
    council: [wallet],
    appointmentID: [5],
    ...overrides.calls,
  }
  return {
    getNetwork: () => ({ chainId: 56n }),
    getBlock: tag => ({ hash: tag === 'finalized' ? 'hash' : overrides.hash || 'hash', number: 42 }),
    getStorage: (target, key, tag) => {
      assert.equal(tag, 42)
      assert.equal(target, wallet)
      return toBeHex(slots[key], 32)
    },
    getCode: (target, tag) => {
      assert.equal(tag, 42)
      return code[target] ?? '0x'
    },
    call: ({ data, blockTag }) => {
      assert.equal(blockTag, 42)
      const { name } = iface.parseTransaction({ data })
      return iface.encodeFunctionResult(name, calls[name])
    },
  }
}

test('accepts the reviewed configuration before and after appointment', async () => {
  const result = await checkSafe(provider(), '56', wallet, owners)
  assert.equal(result.block, 42)
  await checkSafe(provider(), '56', wallet, owners, '5')
  await checkSafe(provider({ code: { [address(200)]: fixture('SafeL2') } }), '56', wallet, owners, '5')
})

test('counts only empty-code owners even when an EOA has delegated under EIP-7702', async () => {
  const delegation = '0xef0100' + address(400).slice(2)
  const code = { [owners[0]]: delegation, [owners[1]]: delegation }
  await checkSafe(provider({ code }), '56', wallet, owners)
  code[owners[2]] = delegation
  await assert.rejects(checkSafe(provider({ code }), '56', wallet, owners), /offline-capable/)
})

test('fails closed on configuration drift or an inconsistent block', async () => {
  await assert.rejects(checkSafe(provider(), '97', wallet, owners), /chain/)
  const contracts = Object.fromEntries(owners.slice(0, 3).map(owner => [owner, '0xff']))
  for (const [options, expected] of [
    [{ code: contracts }, /offline-capable/],
    [{ calls: { getProtector: [wallet] } }, /Protector/],
    [{ code: { [wallet]: '0x' } }, /proxy/],
    [{ slots: { 0: 0 } }, /implementation/],
    [{ slots: { [id('fallback_manager.handler.address')]: 0 } }, /handler/],
    [{ slots: { [id('guard_manager.guard.address')]: 5 } }, /Guard/],
    [{ calls: { getModulesPaginated: [[wallet], address(1)] } }, /Modules/],
    [{ calls: { getThreshold: [2] } }, /threshold/],
    [{ calls: { getOwners: [owners.slice(1)] } }, /owners/],
    [{ calls: { council: [ZeroAddress] } }, /council/],
    [{ calls: { appointmentID: [6] } }, /appointment/],
    [{ hash: 'other' }, /Block changed/],
  ]) {
    await assert.rejects(checkSafe(provider(options), '56', wallet, owners, '5'), expected)
  }
})
