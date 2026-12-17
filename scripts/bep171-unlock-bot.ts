import { ethers } from "ethers";
import 'dotenv/config';

const log = console.log;

const TOKEN_HUB = '0x0000000000000000000000000000000000001004'
const unlockReceiver = process.env.UNLOCK_RECEIVER as string;

const BSC_RPC_URL = "https://bsc-dataseed2.ninicoin.io";
const provider = new ethers.JsonRpcProvider(BSC_RPC_URL);

// TokenHub
const abiTokenHub = [
    "function withdrawUnlockedToken(address tokenAddress, address recipient) external",
];

const work = async (wallet: ethers.Wallet) => {
    log('start work', wallet.address)
    const tokenHub = new ethers.Contract(TOKEN_HUB, abiTokenHub, wallet)

    while (true) {
        try {
            log(new Date().toString(), "try to withdrawUnlockedToken for", unlockReceiver)
            const tx = await tokenHub.withdrawUnlockedToken(ethers.ZeroAddress, unlockReceiver);
            await tx.wait(1);
        } catch (e) {
            log('error', e);
        }
        await sleep(10)
    }
};

const sleep = async (seconds: number) => {
    console.log('sleep', seconds, 's');
    await new Promise((resolve) => setTimeout(resolve, seconds * 1000));
};

const main = async () => {
    const operatorPrivateKey = process.env.OPERATOR_PRIVATE_KEY;
    if (!operatorPrivateKey) {
        throw new Error("OPERATOR_PRIVATE_KEY is required");
    }

    let wallet: ethers.Wallet;
    try {
        wallet = new ethers.Wallet(operatorPrivateKey, provider);
    } catch {
        // Wallet construction errors can contain the original input.
        throw new Error("OPERATOR_PRIVATE_KEY is invalid");
    }

    await work(wallet);
};

main()
    .then(() => process.exit(0))
    .catch((error) => {
        console.error(error);
        process.exit(1);
    });
