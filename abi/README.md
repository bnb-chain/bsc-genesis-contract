# ABI Files for Build-In System Contracts

| Contract Name         | Address                                    | ABI file name                                      |
| --------------------- | ------------------------------------------ | -------------------------------------------------- |
| BSCValidatorSet       | 0x0000000000000000000000000000000000001000 | [bscvalidatorset](bscvalidatorset.abi)             |
| SlashIndicator        | 0x0000000000000000000000000000000000001001 | [slashindicator](slashindicator.abi)               |
| SystemReward          | 0x0000000000000000000000000000000000001002 | [systemreward](systemreward.abi)                   |
| TendermintLightClient | 0x0000000000000000000000000000000000001003 | [tendermintlightclient](tendermintlightclient.abi) |
| TokenHub              | 0x0000000000000000000000000000000000001004 | [tokenhub](tokenhub.abi)                           |
| RelayerIncentivize    | 0x0000000000000000000000000000000000001005 | [relayerincentivize](relayerincentivize.abi)       |
| RelayerHub            | 0x0000000000000000000000000000000000001006 | [relayerhub](relayerhub.abi)                       |
| GovHub                | 0x0000000000000000000000000000000000001007 | [govhub](govhub.abi)                               |
| TokenManager          | 0x0000000000000000000000000000000000001008 | [tokenmanager](tokenmanager.abi)                   |
| CrossChain            | 0x0000000000000000000000000000000000002000 | [crosschain](crosschain.abi)                       |
| Staking               | 0x0000000000000000000000000000000000002001 | [staking](staking.abi)                             |
| StakeHub              | 0x0000000000000000000000000000000000002002 | [stakehub](staking.abi)                            |
| StakeCredit           | 0x0000000000000000000000000000000000002003 | [stakecredit](stakecredit.abi)                     |
| BSCGovernor           | 0x0000000000000000000000000000000000002004 | [bscgovernor](bscgovernor.abi)                     |
| GovToken              | 0x0000000000000000000000000000000000002005 | [govtoken](govtoken.abi)                           |
| BSCTimelock           | 0x0000000000000000000000000000000000002006 | [bsctimelock](bsctimelock.abi)                     |
| PaymentLane           | 0x0000000000000000000000000000000000002007 | [paymentlane](paymentlane.abi)                     |
| QuietModeController   | 0x0000000000000000000000000000000000002009 | [quietmodecontroller](quietmodecontroller.abi)     |
| TokenRecoverPortal    | 0x0000000000000000000000000000000000003000 | [tokenrecoverportal](tokenrecoverportal.abi)                     |

BEP-745 proposes the QuietModeController address shown above. Governance appoints a separately deployed [QuietModeMultisig](quietmodemultisig.abi) wallet.
