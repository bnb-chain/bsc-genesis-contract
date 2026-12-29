# bsc-genesis-contracts

This repo hold all the genesis contracts on BNB Smart chain. More details in [doc-site](https://docs.bnbchain.org/docs/learn/system-contract).

## Prepare

Install node.js dependency:
```shell script
npm install
```

Install foundry:
```shell script
curl -L https://foundry.paradigm.xyz | bash
foundryup
forge install --no-git foundry-rs/forge-std@v1.7.3
```

Install poetry:
```shell script
curl -sSL https://install.python-poetry.org | python3 -
poetry install
```

Tips: You can manage multi version of Node:
```Shell
## Install nvm and node
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.2/install.sh | bash
nvm install 18.17.0 && nvm use 18.17.0
```

## Unit test

You can get a free archive node endpoint from https://nodereal.io/.

Run the fork tests. To include the Safe integration tests, follow [Build and test](#build-and-test) below.

```shell script
forge test --fork-url ${archive_node_rpc}
```

## BEP-745 Emergency Quiet Mode

[QuietModeController](contracts/QuietModeController.sol) records standing validator authorizations
and holds the burn reserve. Parlia checks for a strict majority of active validators at activation
and enforces the pause on ordinary transactions. This draft leaves genesis allocations unchanged.

### Validator authorization and reserve

Call `setAuthorization(true)` from the Parlia **consensus address**. A separate StakeHub
operator cannot grant on its behalf. Parlia reads the slot 1 mapping by consensus address
in the parent state and counts only members of the effective set at activation.

`StakeHub.editConsensusAddress` leaves both addresses' grants unchanged. To keep authorization
through a rotation, confirm a grant from the new key before it becomes effective. Revoke from
the old address with `setAuthorization(false)` once it leaves the set and before retiring the
key. Otherwise its grant will count again if the address re-enters the set.

Fund the controller only with BNB allocated to future burns. There is no withdrawal function.
Each activation transfers exactly 100,000 BNB to `0x000000000000000000000000000000000000dEaD`.
Any remainder stays in the reserve and can be topped up for a later activation.

### Appoint and monitor the Guardian Council

Governance selects the Council address and is responsible for the intended 3-of-5 Safe policy.
The controller accepts an EOA or an ERC-1271 wallet. An appointed EOA can approve with a single key.
For BSC, use a dedicated Safe separate from the Protector. Verify its five owners and threshold
of three, monitor configuration changes and rehearse off-chain activation and renewal.

Through the timelock, call `GovHub.updateParam("quietModeCouncil", abi.encode(signer), controller)`.
Use the 32-byte ABI encoding. The controller rejects the packed 20-byte format used for Protector addresses.
GovHub catches failed updates. Verify the controller's `CouncilAppointed` event, `council()` and
`approvalEpoch()`. Recheck the configuration after each change and monitor owner, threshold, handler,
module and guard events on the Safe.

### Approve and invalidate requests

Read `approvalDigest` from the controller for the exact action and current `approvalEpoch`.
Use the `QuietModeController` EIP-712 domain, version `1`, chain ID and controller address.
Set a short `deadline` in Unix seconds. The controller checks `block.timestamp < deadline`
and imposes no maximum approval lifetime.
Each renewal must execute in the final 30 minutes before expiry and have a fresh approval
bound to that expiry. Each adds two hours, up to three renewals and eight hours in total.

An EOA signs the EIP-712 digest directly without a `personal_sign` prefix. Use a 65-byte
low-s signature in `r || s || v` order with `v` equal to 27 or 28. Verify that the recovered
address matches `council()`. For Safe v1.4.1 with the compatibility handler,
sign the Safe message hash returned by `getMessageHash(abi.encode(digest))`. Collect signatures
off-chain in Safe format and verify that `isValidSignature(digest, signatures)` returns `0x1626ba7e`.

A producer includes the request in a Parlia system transaction. Test the entire request within
its 1,000,000 gas budget and 1 to 4,096 signature bytes. Ordinary transactions are paused during
a session, so renewals must work without new on-chain approvals or configuration changes.

The current Council can call `invalidateApprovals()` by ordinary transaction while ordinary
transactions are allowed. Confirm the `ApprovalsInvalidated` event and new `approvalEpoch()`.
Each appointment, even of the same signer, also advances the epoch. Both actions invalidate
outstanding approvals without changing validator grants or an active session. Clearing a
producer's queue or increasing the Safe nonce does not revoke an approval.

### Build and test

The standard `forge build` compiles the controller with Solidity 0.8.17 and the repository
settings. Parlia embeds `deployedBytecode.object` from
`out/QuietModeController.sol/QuietModeController.json`.

The regular fork suite includes the controller tests. The Safe integration tests run separately.
The script downloads and verifies the Safe v1.4.1 release, extracts the required artifacts and
enables only the Safe suite for that invocation.

```sh
forge build
bash scripts/test-quiet-mode-safe.sh
```

## Flatten all system contracts

```shell script
bash scripts/flatten.sh
```

All system contracts will be flattened and output into `${workspace}/contracts/flattened/`.

## How to generate genesis file

1. Edit `init_holders.js` file to alloc the initial BNB holder.
2. Edit `validators.js` file to alloc the initial validator set.
3. Edit system contracts setting as needed.
4. Run `node scripts/generate-genesis.js` will generate genesis.json

## How to generate mainnet/testnet/dev genesis file

```shell 
# build mainnet genesis file & clean
npm run generate:mainnet && poetry run python -m scripts.generate recover

# build testnet genesis file & clean
npm run generate:testnet && poetry run python -m scripts.generate recover

# build local dev-net genesis file & clean
npm run generate:dev && poetry run python -m scripts.generate recover
```
Check the `genesis.json` file, and you can get the exact compiled bytecode for different network.
(`poetry run python -m scripts.generate --help ` for more details)
```
# you can verify the bytecode in genesis.json with solc, take ./contracts/StakeHub.sol for example:
solc-select use 0.8.17
solc --optimize --optimize-runs 200 --abi --metadata-hash none --bin-runtime ./contracts/StakeHub.sol --base-path . --include-path ./node_modules/ -o output
```

You can refer to `generate:dev` in `package.json` for more details about how to custom params for local dev-net.

## update ABI files

```bash
forge inspect {{contract}} abi > abi/{{contract}}.abi
```

## How to update contract interface for test

```shell script
// get metadata
forge build

// generate interface
cast interface ${workspace}/out/{contract_name}.sol/${contract_name}.json -p ^0.8.0 -n ${contract_name} > ${workspace}/test/utils/interface/I${contract_name}.sol
```

## BEP-171 unlock bot
```shell script
npm install ts-node -g

cp .env.example .env
# set UNLOCK_RECEIVER, OPERATOR_PRIVATE_KEY to .env

ts-node scripts/bep171-unlock-bot.ts 
```

## License

The library is licensed under the [Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0),
also included in our repository in the [LICENSE](LICENSE) file.
