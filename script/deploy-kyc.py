#!/usr/bin/env python3
"""Simulate, deploy, resume and verify the two Wildcat KYC contracts."""

import argparse
import fcntl
import json
import os
import re
import shlex
import subprocess
import sys
import threading
from contextlib import contextmanager
from decimal import Decimal
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = "script/DeployKYC.s.sol:DeployKYC"
CONTRACTS = ("KYCRegistry", "KYCRoleProviderFactory")
NETWORKS = {1: "mainnet", 9745: "plasma-mainnet", 11155111: "sepolia", 9746: "plasma-testnet"}
GATEWAY = "https://rpc.wildcat.finance"
ETHERSCAN = "https://api.etherscan.io/v2/api"
VERIFY_RETRIES, VERIFY_DELAY = 40, 15
GAS_PERCENT = 130
# --resume skips DeployKYC.run(). Check the saved constructor inputs independently before signing.
HOOKS_FACTORIES = {
    1: "0xdd7dd3b5076Cf89440d05585FF56d246386207BE",
    9745: "0xB46bae25AC6D23148531ed1853a8881FD842E517",
    11155111: "0x10A64ABa0159720F8a23E1A552800CA4eb21576C",
    9746: "0x5Ad00b665eA71E27628D75102B1497CC75E531FB",
}
# sourceCommit identifies the Solidity build, including the script Forge executes.
INPUTS = ["src", "lib", "script/DeployKYC.s.sol", "foundry.toml", "remappings.txt", ".foundry-version"]
SETTINGS = {
    "KYC_DEPLOYER", "KYC_ADMIN", "KYC_KEEPER", "KYC_KEYSTORE", "KYC_RPC_URL",
    "FOUNDRY_ETH_RPC_HEADERS", "ETHERSCAN_API_KEY", "ETH_PASSWORD",
}


def load_settings():
    # Accept the existing zsh assignment file without running it or echoing its contents.
    path = ROOT / ".env_kyc"
    if not path.is_file():
        return
    for number, line in enumerate(path.read_text().splitlines(), 1):
        match = re.fullmatch(r"\s*(?:export\s+)?(\w+)\s*=(.*)", line)
        if not match or match[1] not in SETTINGS or match[1] in os.environ:
            continue
        try:
            words = shlex.split(match[2], comments=True)
        except ValueError:
            raise SystemExit(f"Invalid quoting in .env_kyc line {number}") from None
        if len(words) > 1:
            raise SystemExit(f"Quote the value in .env_kyc line {number}")
        if words:
            os.environ[match[1]] = words[0]


def required(name):
    value = os.environ.get(name)
    if not value:
        raise SystemExit(f"Set {name} in .env_kyc or the environment")
    return value


def output(*command):
    # Cast also reads foundry.toml. Avoid repeating unrelated profile warnings for every RPC.
    result = subprocess.run(command, stdout=subprocess.PIPE, text=True,
                            stderr=subprocess.PIPE if command[0] == "cast" else None)
    if result.returncode and result.stderr:
        print(result.stderr.rstrip(), file=sys.stderr)
    result.check_returncode()
    return result.stdout.strip()


def rpc(url, method, *params):
    return json.loads(output("cast", "rpc", "--rpc-url", url, method, *params))


def gateway(chain):
    # A previously sourced per-chain Wildcat URL must not pin the next invocation to that chain.
    configured = os.environ.get("KYC_RPC_URL", GATEWAY)
    if not re.fullmatch(re.escape(GATEWAY) + r"(?:/[0-9]+)?/?", configured):
        raise SystemExit("Expected the Wildcat gateway. Only rehearse accepts a local Anvil URL.")
    return f"{GATEWAY}/{chain}"


def configure(chain, rehearsal):
    if rehearsal:
        url = required("KYC_RPC_URL")
        if urlparse(url).hostname != "127.0.0.1":
            raise SystemExit("Rehearsal requires a local Anvil fork on 127.0.0.1")
        for key in ("FOUNDRY_ETH_RPC_HEADERS", "ETH_RPC_HEADERS", "ETHERSCAN_API_KEY"):
            os.environ.pop(key, None)
    else:
        url = gateway(chain)

    os.environ.update(
        FOUNDRY_PROFILE="ir", FOUNDRY_OUT="ir-out",
        FOUNDRY_BROADCAST="broadcast/kyc-rehearsal" if rehearsal else "broadcast",
        FOUNDRY_CACHE_PATH="ir-cache/kyc-rehearsal" if rehearsal else "ir-cache",
        KYC_CHAIN_ID=str(chain), KYC_RPC_URL=url, ETH_RPC_URL=url,
    )
    print(f"{NETWORKS[chain]} ({chain}) · {'local fork' if rehearsal else url}", flush=True)
    chain_id = rpc(url, "eth_chainId")
    if int(chain_id, 16) != chain:
        raise SystemExit("RPC returned a different chain ID")
    if rehearsal:
        info = rpc(url, "anvil_nodeInfo")
        if not (info.get("forkConfig") or {}).get("forkBlockNumber"):
            raise SystemExit("Start Anvil with --fork-url")
        accounts = rpc(url, "eth_accounts")
        if len(accounts) < 3:
            raise SystemExit("Rehearsal requires three unlocked Anvil accounts")
        os.environ["KYC_DEPLOYER"], os.environ["KYC_ADMIN"], os.environ["KYC_KEEPER"] = accounts[:3]
    for key in ("KYC_DEPLOYER", "KYC_ADMIN", "KYC_KEEPER"):
        value = required(key)
        if not re.fullmatch(r"0x[0-9a-fA-F]{40}", value) or not int(value, 16):
            raise SystemExit(f"Expected a nonzero address for {key}")
        print(f"{key}  {value}")
    return url, chain_id


def check_source(commit):
    if not isinstance(commit, str) or not re.fullmatch("[0-9a-fA-F]{7,40}", commit):
        raise SystemExit("Missing or invalid Forge source commit")
    source = output("git", "rev-parse", "--verify", commit + "^{commit}")
    if subprocess.run(["git", "diff", "--quiet", source, "--", *INPUTS]).returncode:
        raise SystemExit(f"Restore the deployment inputs from {source} before continuing")
    return source


def creation_code(name):
    artifact = ROOT / "ir-out" / f"{name}.sol" / f"{name}.json"
    if not artifact.is_file():
        raise SystemExit("Missing ir artifacts. Run FOUNDRY_PROFILE=ir forge build script/DeployKYC.s.sol")
    code = json.loads(artifact.read_text())["bytecode"]["object"]
    # A resume bypasses the Solidity script's creation-code checks. Reuse its release pins.
    pin = output("cast", "keccak", code)
    source = (ROOT / "script/DeployKYC.s.sol").read_text()
    if not re.search(rf"keccak256\(type\({name}\)\.creationCode\)\s*==\s*{pin}\b", source):
        raise SystemExit(f"Unexpected {name} ir creation code. Check the release and rebuild.")
    return code


def check_plan(data, chain):
    txs = data["transactions"]
    if data["chain"] != chain or len(txs) != 2:
        raise SystemExit("Expected two deployment transactions for the requested chain")
    deployer, admin, keeper = (required(k) for k in ("KYC_DEPLOYER", "KYC_ADMIN", "KYC_KEEPER"))
    nonce = int(txs[0]["transaction"]["nonce"], 16)
    for i, (name, tx) in enumerate(zip(CONTRACTS, txs)):
        body = tx["transaction"]
        expected = output("cast", "compute-address", deployer, "--nonce", str(nonce + i))
        if i == 0:
            args = output("cast", "abi-encode", "f(address,address[])", admin, f"[{keeper}]")
        else:
            args = output("cast", "abi-encode", "f(address,address,address[])", admin,
                          txs[0]["contractAddress"], f"[{HOOKS_FACTORIES[chain]}]")
        if (
            tx["contractName"] != name or tx["transactionType"] != "CREATE"
            or body["from"].lower() != deployer.lower() or body.get("to") is not None
            or int(body["value"], 16) != 0 or int(body["chainId"], 16) != chain
            or int(body["nonce"], 16) != nonce + i or int(body["gas"], 16) <= 0
            or expected.lower() != tx["contractAddress"].lower()
            or body["input"].lower() != (creation_code(name) + args[2:]).lower()
        ):
            raise SystemExit(f"{name} does not match the chain, sender, addresses or local ir build")
    return txs


def check_nonce(url, expected, block="latest"):
    sender = required("KYC_DEPLOYER")
    latest = int(rpc(url, "eth_getTransactionCount", sender, block), 16)
    pending = int(rpc(url, "eth_getTransactionCount", sender, "pending"), 16)
    if latest != expected or pending != expected:
        raise SystemExit(f"Expected deployer nonce {expected}, got latest {latest}, pending {pending}. "
                         "Check transaction history before retrying.")


def inspect_run(data, url):
    """Resolve hashes against the gateway, including receipts Forge missed on interruption."""
    txs = data["transactions"]
    hashes = [tx["hash"] for tx in txs if tx.get("hash")]
    pending = set(data.get("pending", []))
    saved = {r["transactionHash"] for r in data["receipts"]}
    if (len(set(hashes)) != len(hashes) or (pending | saved) - set(hashes)
            or saved & pending or len(saved) != len(data["receipts"])):
        raise SystemExit("Inconsistent Forge hashes or receipts. Preserve the run and inspect it.")
    contracts = {}
    for index, tx in enumerate(txs):
        name, address, tx_hash = tx["contractName"], tx["contractAddress"], tx.get("hash")
        if not tx_hash:
            if rpc(url, "eth_getCode", address, "latest") != "0x":
                raise SystemExit(f"{name} already has code at {address} but no saved hash. Inspect before retrying.")
            print(f"{name}  {address}  unsent")
            continue
        if len(contracts) != index:
            raise SystemExit("Transactions are out of order. Inspect the saved run.")
        receipt = rpc(url, "eth_getTransactionReceipt", tx_hash)
        if not receipt:
            raise SystemExit(f"{name} pending or unconfirmed ({tx_hash}). No resend. Check status again.")
        body = tx["transaction"]
        mined = rpc(url, "eth_getTransactionByHash", tx_hash)
        if (not mined or mined["hash"] != tx_hash or receipt["transactionHash"] != tx_hash
                or mined["blockHash"] != receipt["blockHash"] or mined.get("to") is not None
                or mined["from"].lower() != body["from"].lower() or receipt["from"].lower() != body["from"].lower()
                or int(mined["nonce"], 16) != int(body["nonce"], 16) or int(mined["value"], 16) != 0
                or mined["input"].lower() != body["input"].lower()):
            raise SystemExit(f"{name} transaction {tx_hash} does not match the saved deployment.")
        # Forge can retain a failed CREATE hash in transactions but omit it from both
        # receipts and pending. Its nonce is spent. Never resume the old factory plan.
        if (receipt["status"] == "0x0" and index == 0 and len(hashes) == 1
                and int(receipt["gasUsed"], 16) == int(mined["gas"], 16)):
            nonce = int(mined["nonce"], 16)
            check_nonce(url, nonce + 1)
            for item in txs:
                if rpc(url, "eth_getCode", item["contractAddress"], "latest") != "0x":
                    raise SystemExit("Unexpected code at a failed deployment address. Inspect before retrying.")
            print(f"{name} failed at its gas limit ({tx_hash}). Nonce {nonce} spent. Factory unsent.")
            return None
        if (receipt["status"] != "0x1" or tx_hash not in pending | saved
                or (receipt.get("contractAddress") or "").lower() != address.lower()):
            raise SystemExit(f"Failed or unexpected {name} receipt {tx_hash}. Inspect before retrying.")
        print(f"{name}  {address}  mined {tx_hash}")
        contracts[name] = {
            "address": receipt["contractAddress"],
            "transactionHash": tx_hash,
            "blockNumber": int(receipt["blockNumber"], 16),
        }
    return contracts


def gas_estimates(url, txs):
    # Neither constructor needs the other contract to have code. Estimate both
    # CREATE inputs independently, without Forge's local gas cap or future nonce.
    estimates = []
    for tx in txs:
        body = tx["transaction"]
        request = {"from": body["from"], "data": body["input"], "value": body["value"]}
        gas = int(rpc(url, "eth_estimateGas", json.dumps(request)), 16)
        if gas <= 0:
            raise SystemExit(f"Invalid RPC gas estimate for {tx['contractName']}")
        estimates.append(gas)
    return estimates


def preflight(url, chain, remaining, estimates=None):
    sender = required("KYC_DEPLOYER")
    block = rpc(url, "eth_getBlockByNumber", "latest", "false")
    expected = int(remaining[0]["transaction"]["nonce"], 16)
    check_nonce(url, expected, block["number"])
    for tx, required_gas in zip(remaining, estimates or gas_estimates(url, remaining)):
        limit = int(tx["transaction"]["gas"], 16)
        print(f"{tx['contractName']}  RPC estimate {required_gas:,} gas · limit {limit:,}")
        if limit < required_gas or limit > int(block["gasLimit"], 16):
            raise SystemExit(f"Unsafe gas limit for {tx['contractName']}. No broadcast.")
    balance = int(rpc(url, "eth_getBalance", sender, block["number"]), 16)
    gas = sum(int(tx["transaction"]["gas"], 16) for tx in remaining)
    base = int(block["baseFeePerGas"], 16)
    tip = int(rpc(url, "eth_maxPriorityFeePerGas"), 16)
    estimate = gas * max(2 * base + tip, int(rpc(url, "eth_gasPrice"), 16))
    unit = "XPL" if chain in (9745, 9746) else "ETH"
    print(f"Nonce {expected} · {gas:,} remaining gas · estimated {Decimal(estimate).scaleb(-18):f} {unit} "
          f"· balance {Decimal(balance).scaleb(-18):f} {unit}", flush=True)
    if balance < estimate:
        raise SystemExit(f"Insufficient {unit} for the remaining deployments. Fund the deployer and retry.")
    return block, expected


def simulate(script, run, url, chain, retry_nonce):
    def plan(percent):
        command = [*script, "--gas-estimate-multiplier", str(percent)]
        subprocess.run(command, check=True)
        dry = json.loads((run.parent / "dry-run" / run.name).read_text())
        return command, check_plan(dry, chain)

    command, txs = plan(GAS_PERCENT)
    nonce = int(txs[0]["transaction"]["nonce"], 16)
    if retry_nonce is not None and nonce != retry_nonce:
        raise SystemExit("Deployer nonce changed after the failed registry transaction. No broadcast.")
    estimates = gas_estimates(url, txs)
    # Forge has one multiplier for the whole script. Scale its padded limits to
    # cover both network estimates with the same headroom, then check the real plan.
    percent = GAS_PERCENT
    for tx, gas in zip(txs, estimates):
        limit = int(tx["transaction"]["gas"], 16)
        target = (gas * GAS_PERCENT + 99) // 100
        percent = max(percent, (target * GAS_PERCENT + limit - 1) // limit)
    if percent > GAS_PERCENT:
        print(f"RPC gas exceeds Forge's estimate. Re-simulating with {percent}% of local gas.", flush=True)
        command, txs = plan(percent)
        if int(txs[0]["transaction"]["nonce"], 16) != nonce:
            raise SystemExit("Deployer nonce changed during simulation. No broadcast.")
    preflight(url, chain, txs, estimates)
    return command


def verify(chain, tx, rehearsal):
    name = tx["contractName"]
    bytecode = creation_code(name)
    creation = tx["transaction"]["input"]

    # constructor arguments follow the creation code in the mined CREATE input.
    explorer = ["--chain", str(chain), "--verifier", "etherscan", "--verifier-url", f"{ETHERSCAN}?chainid={chain}"]
    command = [
        "forge", "verify-contract", tx["contractAddress"], f"src/providers/{name}.sol:{name}",
        "--constructor-args", "0x" + creation[len(bytecode):], *explorer,
    ]
    if rehearsal:
        # build the verification input locally. don't submit fork addresses to the explorer.
        compiler_input = json.loads(output(*command, "--show-standard-json-input"))
        settings = compiler_input["settings"]
        if not settings.get("viaIR") or settings["optimizer"]["runs"] != 50_000:
            raise SystemExit("Expected the audited ir compiler settings")
        print(f"{name} creation code and verification input checked")
        return

    # --watch shares the same retry budget for submitting source and polling the queue.
    # Standalone Forge prints GUID<TAB>URL to stdout, or nothing if already verified.
    folder = Path(os.environ["FOUNDRY_CACHE_PATH"]) / "DeployKYC.s.sol" / str(chain)
    pending = folder / f"verify-{tx['hash']}.guid"
    saved = pending.is_file()
    if saved:
        guid = pending.read_text().strip()
    else:
        folder.mkdir(parents=True, exist_ok=True)
        result = output(*command, "--retries", "2", "--delay", str(VERIFY_DELAY))
        if not result:
            return
        guid = result.partition("\t")[0]
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}", guid):
        raise SystemExit(f"Invalid {name} verification ID. Check the explorer for {tx['contractAddress']}.")
    if not saved:
        temporary = pending.with_suffix(".guid.tmp")
        temporary.write_text(guid + "\n")
        temporary.replace(pending)

    print(f"Checking {name} verification {guid}. Both deployments are mined.", flush=True)
    check = ["forge", "verify-check", guid, *explorer, "--color", "never",
             "--retries", str(VERIFY_RETRIES), "--delay", str(VERIFY_DELAY)]
    with subprocess.Popen(check, stderr=subprocess.STDOUT, stdout=subprocess.PIPE, text=True) as poll:
        rejected = False
        for line in poll.stdout:
            print(line, end="", flush=True)
            # Forge also reports rate limits and API errors as verification failures.
            if line.startswith("Details: `"):
                rejected = line.startswith(("Details: `Fail -", "Details: `Unable to verify`"))
        if poll.wait():
            if rejected:
                pending.unlink()
                raise SystemExit(f"{name} verification rejected. Check the explorer error before retrying.")
            raise SystemExit("Verification unconfirmed. To check the same submission without signing, "
                             f"run python3 script/deploy-kyc.py verify {chain}")
    pending.unlink()


def check_orphaned_records(run, cache, url):
    """Older fork rehearsals left their RPC URLs in the live cache directory."""
    if any(run.parent.glob("run-*.json")):
        raise SystemExit(f"Found a historical broadcast without {run}. Restore the record first.")
    records = list(cache.parent.glob("run-*.json"))
    for path in records:
        data = json.loads(path.read_text())
        endpoint = data["transactions"][0]["rpc"]
        # Accept only the original two identical, bare Anvil URLs. Never use them for RPC.
        match = re.fullmatch(r"http://127\.0\.0\.1:([1-9][0-9]{0,4})/?", endpoint)
        if (not match or int(match[1]) > 65535 or endpoint == url
                or data != {"transactions": [{"rpc": endpoint}] * len(CONTRACTS)}):
            raise SystemExit(f"Found a Forge cache without the broadcast record at {run}. Restore the record first.")
    if records:
        print("Found only local fork RPCs in the old Forge cache. No saved broadcast to resume.")


def check_cache(path, url):
    if not path.is_file():
        raise SystemExit("Missing Forge resume cache. Restore the original ir-cache before resuming.")
    entries = json.loads(path.read_text())["transactions"]
    if len(entries) != 2 or any(entry.get("rpc") != url for entry in entries):
        raise SystemExit("Saved RPC endpoints do not match the selected Wildcat gateway. No resend.")


def saved_run(run, chain, url):
    data = json.loads(run.read_text())
    commit = check_source(data.get("commit"))
    txs = check_plan(data, chain)
    return commit, txs, inspect_run(data, url)


@contextmanager
def resume_lookup(chain_id, block, nonce):
    """Answer Forge's startup reads from the authenticated Wildcat preflight."""
    # Forge 1.8.3 build.rs::resume drops RPC headers when discovering the saved chain.
    # Subsequent reads and sends use the checked URLs in ir-cache with the configured headers.
    sender = required("KYC_DEPLOYER").lower()

    class ChainLookup(BaseHTTPRequestHandler):
        timeout = 5

        def log_message(self, *args):
            pass

        def response(self, method, params):
            if method == "eth_chainId" and not params:
                return {"result": chain_id}
            if method == "eth_getBlockByNumber" and params == ["latest", False]:
                return {"result": block}
            if method == "eth_getTransactionCount" and len(params) == 2 and str(params[0]).lower() == sender:
                tag = params[1]
                by_hash = isinstance(tag, dict) and tag.get("blockHash") == block["hash"]
                if by_hash or tag in ("latest", block["number"]):
                    return {"result": hex(nonce)}
            return {"error": {"code": -32601, "message": f"Unsupported Forge resume lookup: {method}"}}

        def do_POST(self):
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 1024:
                    raise ValueError
                request = json.loads(self.rfile.read(size))
                if not isinstance(request, dict) or not isinstance(request.get("params", []), list):
                    raise ValueError
                result = self.response(request["method"], request.get("params", []))
                reply = json.dumps({"jsonrpc": "2.0", "id": request["id"], **result}).encode()
            except (ValueError, KeyError):
                self.send_error(400)
                return
            try:
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(reply)))
                self.end_headers()
                self.wfile.write(reply)
            except (BrokenPipeError, ConnectionResetError):
                pass  # Forge cancelled the lookup.

    print(f"Resuming from Wildcat block {int(block['number'], 16)}. Transactions use the saved gateway.", flush=True)
    with ThreadingHTTPServer(("127.0.0.1", 0), ChainLookup) as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}"
        finally:
            server.shutdown()
            thread.join()


def send(script, recovery, password_file):
    keystore = Path(required("KYC_KEYSTORE")).expanduser()
    if not keystore.is_file():
        raise SystemExit("KYC_KEYSTORE must point to the deployer's keystore file")
    flags = ["--broadcast", "--slow", "--keystore", str(keystore)]
    if password_file:
        flags.extend(["--password-file", password_file])
    if recovery is None:
        subprocess.run([*script, *flags], check=True)
        return
    with resume_lookup(*recovery) as lookup:
        command = script.copy()
        command[command.index("--rpc-url") + 1] = lookup
        subprocess.run([*command, *flags, "--resume"], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["simulate", "rehearse", "status", "broadcast", "resume", "verify"])
    parser.add_argument("chain", type=int, choices=NETWORKS)
    args = parser.parse_args()
    mode, chain = args.mode, args.chain
    os.chdir(ROOT)
    rehearsal = mode == "rehearse"
    if not rehearsal:
        load_settings()

    # ETH_PASSWORD makes Forge require a keystore even for reads. Pass it only to the signer.
    password_file = os.environ.pop("ETH_PASSWORD", None)
    os.environ.pop("ETH_KEYSTORE", None)
    os.environ.pop("ETH_KEYSTORE_ACCOUNT", None)
    url, chain_id = configure(chain, rehearsal)
    deployer = required("KYC_DEPLOYER")
    folder = Path("DeployKYC.s.sol") / str(chain)
    run = Path(os.environ["FOUNDRY_BROADCAST"]) / folder / "run-latest.json"
    cache = Path(os.environ["FOUNDRY_CACHE_PATH"]) / folder / "run-latest.json"
    manifest = Path("deployments") / NETWORKS[chain] / "kyc-v2.json"
    script = ["forge", "script", SCRIPT, "--rpc-url", url, "--sender", deployer]
    recovery = None
    retry_nonce = None

    if mode in ("broadcast", "resume") and manifest.exists():
        raise SystemExit(f"Already recorded in {manifest}. No broadcast.")

    if mode in ("broadcast", "status") and not run.exists() and not manifest.exists():
        check_orphaned_records(run, cache, url)
        if mode == "status":
            print("No local Forge broadcast record.")
            return

    if mode in ("resume", "verify", "status") or (mode == "broadcast" and run.exists()):
        if not run.is_file():
            if manifest.exists():
                print(f"Deployment recorded in {manifest}")
                if mode == "status":
                    return
            raise SystemExit(f"Missing Forge record at {run}. Check the original checkout.")
        source_commit, txs, contracts = saved_run(run, chain, url)
        if contracts is None:
            retry_nonce = int(txs[0]["transaction"]["nonce"], 16) + 1
            action = "broadcast"
        else:
            remaining = txs[len(contracts):]
            if remaining:
                check_cache(cache, url)
                block, nonce = preflight(url, chain, remaining)
                recovery = (chain_id, block, nonce)
            action = "resume" if remaining else "verify"
        if mode == "status":
            if manifest.exists():
                print(f"Deployment recorded in {manifest}")
            else:
                print(f"Next command is python3 script/deploy-kyc.py {action} {chain}")
            return
        if mode != action and not (mode == "resume" and action == "verify"):
            raise SystemExit(f"Saved run found. Use python3 script/deploy-kyc.py {action} {chain}")
        mode = action

    if mode in ("simulate", "broadcast"):
        if mode == "broadcast":
            check_source(output("git", "rev-parse", "HEAD"))
        script = simulate(script, run, url, chain, retry_nonce)
        if mode == "simulate":
            return
        if retry_nonce is not None:
            # A fresh broadcast replaces run-latest. Keep the original Forge pair intact.
            stamp = int(json.loads(run.read_text())["timestamp"])
            for path in (run, cache):
                if path.exists():
                    backup = path.with_name(f"run-{stamp}.json")
                    if not backup.exists():
                        backup.write_bytes(path.read_bytes())
                    if backup.read_bytes() != path.read_bytes():
                        raise SystemExit(f"Conflicting Forge records at {backup}. No broadcast.")
            print(f"Rebuilding both deployments from nonce {retry_nonce}. Prior run saved as run-{stamp}.json.")

    if rehearsal:
        subprocess.run([*script, "--broadcast", "--slow", "--unlocked"], check=True)
        data = json.loads(run.read_text())
        txs = check_plan(data, chain)
        contracts = inspect_run(data, url)
    else:
        required("ETHERSCAN_API_KEY")
        if mode in ("broadcast", "resume"):
            send(script, recovery, password_file)
            source_commit, txs, contracts = saved_run(run, chain, url)

    if not contracts or len(contracts) != 2:
        raise SystemExit(f"Incomplete deployment. Run status {chain} before continuing.")
    addresses = [contracts[name]["address"] for name in CONTRACTS]
    subprocess.run([*script, "--sig", "check(address,address)", *addresses], check=True)
    for tx in txs:
        verify(chain, tx, rehearsal)

    if not rehearsal:
        record = {
            "chainId": chain,
            "sourceCommit": source_commit,
            "profile": "ir",
            "deployer": deployer,
            "administrator": required("KYC_ADMIN"),
            "keeper": required("KYC_KEEPER"),
            "hooksFactory": HOOKS_FACTORIES[chain],
            "contracts": contracts,
        }
        manifest.parent.mkdir(parents=True, exist_ok=True)
        temporary = manifest.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(record, indent=2) + "\n")
        temporary.replace(manifest)
        print(f"Wrote {manifest}")


if __name__ == "__main__":
    try:
        # The dry-run record, resume cache and nonce checks belong to a single invocation.
        lock = os.open(ROOT, os.O_RDONLY)
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        main()
    except BlockingIOError:
        raise SystemExit("Another KYC deployment command is running in this checkout.")
    except KeyboardInterrupt:
        raise SystemExit("Interrupted. Run status for this chain before retrying.")
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.returncode) from None
    except (OSError, ValueError, TypeError, KeyError, IndexError) as error:
        raise SystemExit(f"Could not read deployment state ({type(error).__name__}). "
                         "Preserve the Forge records and check the inputs.") from None
