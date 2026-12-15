#!/usr/bin/env python3
"""Run the KYC deployment, check mined receipts and verify both contracts."""

import argparse
import json
import os
import subprocess
from pathlib import Path
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = "script/DeployKYC.s.sol:DeployKYC"
CONTRACTS = ("KYCRegistry", "KYCRoleProviderFactory")
NETWORKS = {1: "mainnet", 9745: "plasma-mainnet", 11155111: "sepolia", 9746: "plasma-testnet"}


def required(name):
    value = os.environ.get(name)
    if not value:
        raise SystemExit(f"Set {name}")
    return value


def output(*command):
    return subprocess.check_output(command, text=True).strip()


def read_deployment(run, chain, deployer):
    if not run.is_file():
        raise SystemExit(f"Missing Forge broadcast record at {run}")
    data = json.loads(run.read_text())
    if data["chain"] != chain or len(data["transactions"]) != 2 or len(data["receipts"]) != 2:
        raise SystemExit(f"Expected two mined deployments for chain {chain} in {run}")

    # deployment order identifies the contracts. match each receipt by transaction hash.
    receipts = {item["transactionHash"]: item for item in data["receipts"]}
    contracts = {}
    for name, tx in zip(CONTRACTS, data["transactions"]):
        receipt = receipts.get(tx["hash"])
        if (
            tx["contractName"] != name
            or tx["transactionType"] != "CREATE"
            or tx["transaction"]["from"].lower() != deployer.lower()
            or not receipt
            or receipt["status"] != "0x1"
            or receipt["contractAddress"].lower() != tx["contractAddress"].lower()
        ):
            raise SystemExit(f"Unexpected or unsuccessful {name} deployment in {run}")
        contracts[name] = {
            "address": receipt["contractAddress"],
            "transactionHash": tx["hash"],
            "blockNumber": int(receipt["blockNumber"], 16),
        }
    return data, contracts


def verify(chain, tx, rehearsal):
    name = tx["contractName"]
    artifact = ROOT / "ir-out" / f"{name}.sol" / f"{name}.json"
    bytecode = json.loads(artifact.read_text())["bytecode"]["object"]
    creation = tx["transaction"]["input"]
    if not creation.lower().startswith(bytecode.lower()):
        raise SystemExit(f"{name} creation code differs from the local ir build")

    # constructor arguments follow the creation code in the mined CREATE input.
    command = [
        "forge", "verify-contract", tx["contractAddress"], f"src/providers/{name}.sol:{name}",
        "--chain", str(chain), "--constructor-args", "0x" + creation[len(bytecode):],
        "--verifier", "etherscan", "--verifier-url", f"https://api.etherscan.io/v2/api?chainid={chain}",
    ]
    if rehearsal:
        # build the verification input locally. don't submit fork addresses to the explorer.
        compiler_input = json.loads(output(*command, "--show-standard-json-input"))
        settings = compiler_input["settings"]
        if not settings.get("viaIR") or settings["optimizer"]["runs"] != 50_000:
            raise SystemExit("Expected the audited ir compiler settings")
        print(f"{name} creation code and verification input checked")
    else:
        subprocess.run([*command, "--watch"], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["simulate", "rehearse", "broadcast", "verify"])
    parser.add_argument("chain", type=int, choices=NETWORKS)
    args = parser.parse_args()
    os.chdir(ROOT)
    os.environ["FOUNDRY_PROFILE"] = "ir"
    os.environ["FOUNDRY_OUT"] = "ir-out"
    os.environ["KYC_CHAIN_ID"] = str(args.chain)

    # ETH_PASSWORD makes Forge require a keystore even for reads. pass it only to the signer.
    password_file = os.environ.pop("ETH_PASSWORD", None)
    os.environ.pop("ETH_KEYSTORE", None)
    os.environ.pop("ETH_KEYSTORE_ACCOUNT", None)

    rpc = required("KYC_RPC_URL")
    rehearsal = args.mode == "rehearse"
    if rehearsal and urlparse(rpc).hostname != "127.0.0.1":
        raise SystemExit("Rehearsal requires a local Anvil fork on 127.0.0.1")
    if int(output("cast", "chain-id", "--rpc-url", rpc)) != args.chain:
        raise SystemExit("KYC_RPC_URL returned a different chain ID")
    if rehearsal:
        info = json.loads(output("cast", "rpc", "--rpc-url", rpc, "anvil_nodeInfo"))
        if not (info.get("forkConfig") or {}).get("forkBlockNumber"):
            raise SystemExit("Start Anvil with --fork-url")
        accounts = json.loads(output("cast", "rpc", "--rpc-url", rpc, "eth_accounts"))
        if len(accounts) < 3:
            raise SystemExit("Rehearsal requires three unlocked Anvil accounts")
        os.environ["KYC_DEPLOYER"], os.environ["KYC_ADMIN"], os.environ["KYC_KEEPER"] = accounts[:3]

        # Forge caches the RPC URL for --resume. keep fork data separate from live runs.
        os.environ["FOUNDRY_CACHE_PATH"] = "ir-cache/kyc-rehearsal"

    deployer = required("KYC_DEPLOYER")
    admin = required("KYC_ADMIN")
    keeper = required("KYC_KEEPER")
    broadcast = Path("broadcast/kyc-rehearsal" if rehearsal else "broadcast")
    os.environ["FOUNDRY_BROADCAST"] = str(broadcast)
    run = broadcast / "DeployKYC.s.sol" / str(args.chain) / "run-latest.json"
    manifest = Path("deployments") / NETWORKS[args.chain] / "kyc-v2.json"

    script = ["forge", "script", SCRIPT, "--rpc-url", rpc, "--sender", deployer]
    if args.mode == "simulate":
        subprocess.run(script, check=True)
        return
    if rehearsal:
        subprocess.run([*script, "--broadcast", "--slow", "--unlocked"], check=True)
    else:
        inputs = ["src", "lib", "script", "foundry.toml", "remappings.txt", ".foundry-version"]
        if subprocess.run(["git", "diff", "--quiet", "HEAD", "--", *inputs]).returncode:
            raise SystemExit("Use a clean release checkout for broadcast and verification")
        required("ETHERSCAN_API_KEY")
        if args.mode == "broadcast":
            if run.exists() or manifest.exists():
                raise SystemExit("Existing deployment found. Inspect the receipts or run verify.")
            wallet = ["--keystore", required("KYC_KEYSTORE")]
            if password_file:
                wallet.extend(["--password-file", password_file])
            subprocess.run([*script, "--broadcast", "--slow", *wallet], check=True)

    data, contracts = read_deployment(run, args.chain, deployer)
    if not rehearsal:
        if not data.get("commit"):
            raise SystemExit(f"Missing source commit in {run}")
        source_commit = output("git", "rev-parse", "--verify", data["commit"] + "^{commit}")
        if source_commit != output("git", "rev-parse", "HEAD"):
            raise SystemExit(f"Verify from the original deployment commit {source_commit}")
    addresses = [contracts[name]["address"] for name in CONTRACTS]
    subprocess.run([*script, "--sig", "check(address,address)", *addresses], check=True)
    for tx in data["transactions"]:
        verify(args.chain, tx, rehearsal)

    if not rehearsal:
        record = {
            "chainId": args.chain,
            "sourceCommit": source_commit,
            "profile": "ir",
            "deployer": deployer,
            "administrator": admin,
            "keeper": keeper,
            "hooksFactory": data["transactions"][1]["arguments"][2].strip("[]"),
            "contracts": contracts,
        }
        manifest.parent.mkdir(parents=True, exist_ok=True)
        temporary = manifest.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(record, indent=2) + "\n")
        temporary.replace(manifest)
        print(f"Wrote {manifest}")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        # the failed command can include RPC credentials. report only its exit code.
        raise SystemExit(error.returncode) from None
