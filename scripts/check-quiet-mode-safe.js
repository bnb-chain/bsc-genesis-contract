// Read-only preflight for a dedicated Safe v1.4.1 at a single finalized block.
const assert = require('node:assert/strict')
const { Contract, JsonRpcProvider, ZeroAddress, getAddress, id, keccak256, toBeHex } = require('ethers')

// keccak256(deployedBytecode) from @safe-global/safe-contracts@1.4.1.
// The integration suite checks these against the checksum-pinned release.
const hashes = {
  SafeProxy: '0xd7d408ebcd99b2b70be43e20253d6d92a8ea8fab29bd3be7f55b10032331fb4c',
  Safe: '0x1fe2df852ba3299d6534ef416eefa406e56ced995bca886ab7a553e6d0c5e1c4',
  SafeL2: '0xb1f926978a0f44a2c0ec8fe822418ae969bd8c3f18d61e5103100339894f81ff',
  CompatibilityFallbackHandler: '0x7c6007a5d711cea8dfd5d91f5940ec29c7f200fe511eb1fc1397b367af3c42f9',
}

const abi = [
  'function getOwners() view returns (address[])',
  'function getThreshold() view returns (uint256)',
  'function getModulesPaginated(address,uint256) view returns (address[],address)',
  'function getProtector() view returns (address)',
  'function council() view returns (address)',
  'function appointmentID() view returns (uint256)',
]

async function checkSafe(provider, chainId, wallet, signers, appointment) {
  const safe = getAddress(wallet)
  const owners = signers.map(getAddress).sort()
  assert.equal(owners.length, 5, 'Expect five owners')
  assert.equal(new Set(owners).size, 5, 'Expect five distinct owners')
  assert(!owners.includes(ZeroAddress) && !owners.includes(safe), 'Invalid owner')
  assert.equal((await provider.getNetwork()).chainId, BigInt(chainId), 'Unexpected chain')
  const block = await provider.getBlock('finalized')
  assert(block?.hash, 'A finalized block is required')
  const blockTag = block.number
  const read = (to, method, ...args) => new Contract(to, abi, provider)[method](...args, { blockTag })
  const codeHash = async address => keccak256(await provider.getCode(address, blockTag))
  const slot = async key => BigInt(await provider.getStorage(safe, key, blockTag))

  // StakeHub, BSCGovernor and TokenRecoverPortal can have different Protectors.
  for (const address of [0x2002, 0x2004, 0x3000]) {
    assert.notEqual(await read(toBeHex(address, 20), 'getProtector'), safe, 'Safe is a Protector')
  }
  assert.equal(await codeHash(safe), hashes.SafeProxy, 'Unexpected Safe proxy')
  const singleton = getAddress(toBeHex(await slot(0), 20))
  const implementation = await codeHash(singleton)
  assert([hashes.Safe, hashes.SafeL2].includes(implementation), 'Unexpected Safe implementation')
  const handler = getAddress(toBeHex(await slot(id('fallback_manager.handler.address')), 20))
  assert.equal(await codeHash(handler), hashes.CompatibilityFallbackHandler, 'Unexpected fallback handler')
  assert.equal(await slot(id('guard_manager.guard.address')), 0n, 'Guard requires separate review')
  const sentinel = toBeHex(1, 20)
  const [modules, next] = await read(safe, 'getModulesPaginated', sentinel, 1)
  assert(modules.length === 0 && next === sentinel, 'Modules require separate review')
  assert.equal(await read(safe, 'getThreshold'), 3n, 'Unexpected Safe threshold')
  assert.deepEqual(Array.from(await read(safe, 'getOwners')).sort(), owners, 'Unexpected Safe owners')
  const ownerCode = await Promise.all(owners.map(owner => provider.getCode(owner, blockTag)))
  assert(ownerCode.filter(code => code === '0x').length >= 3, 'Confirm three offline-capable owners separately')

  if (appointment !== undefined) {
    const controller = toBeHex(0x2009, 20)
    assert.equal(await read(controller, 'council'), safe, 'Unexpected council')
    assert.equal(await read(controller, 'appointmentID'), BigInt(appointment), 'Unexpected appointment ID')
  }
  assert.equal((await provider.getBlock(blockTag))?.hash, block.hash, 'Block changed during verification')
  return { chainId, block: blockTag, blockHash: block.hash, safe, singleton, handler, owners, appointment }
}

module.exports = { checkSafe, hashes, abi }

if (require.main === module) {
  const [chainId, wallet, ...signers] = process.argv.slice(2)
  if (!process.env.RPC_BSC || signers.length !== 5) {
    console.error('Set RPC_BSC and provide the chain ID, Safe address and five expected owner addresses')
    process.exitCode = 1
  } else {
    const provider = new JsonRpcProvider(process.env.RPC_BSC)
    checkSafe(provider, chainId, wallet, signers, process.env.QUIET_MODE_APPOINTMENT)
      .then(result => console.log(JSON.stringify(result, null, 2)))
      .catch(error => {
        console.error(error instanceof assert.AssertionError ? error.message : 'RPC or address verification failed')
        process.exitCode = 1
      })
      .finally(() => provider.destroy())
  }
}
