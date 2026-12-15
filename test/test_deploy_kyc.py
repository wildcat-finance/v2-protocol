"""Exercise the KYC runner with Forge, a disposable keystore and an isolated Anvil chain."""

import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit
from urllib.request import Request, urlopen


ROOT = Path(__file__).resolve().parents[1]
# Keep the gateway selection check. Only the transport and explorer submission differ in this test.
LOCAL_RUNNER = """
import os, runpy
runner = runpy.run_path("script/deploy-kyc.py")
def local(chain):
    assert runner["gateway"](chain) == "https://rpc.wildcat.finance/9746"
    return os.environ["TEST_GATEWAY"]
def offline(chain, tx, rehearsal):
    runner["verify"](chain, tx, True)
config = runner["main"].__globals__
config.update(gateway=local)
if "TEST_EXPLORER" in os.environ:
    config.update(ETHERSCAN=os.environ["TEST_EXPLORER"], VERIFY_RETRIES=1, VERIFY_DELAY=1)
else:
    config.update(verify=offline)
runner["main"]()
"""


class DeployKYC(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        folder = Path(tmp.name)
        cls.root = folder / "protocol"
        cls.root.mkdir()
        cls.env = {k: os.environ[k] for k in ("HOME", "PATH", "TMPDIR") if k in os.environ}
        cls.env["FOUNDRY_OFFLINE"] = "true"

        def run(*args, **extra):
            return subprocess.check_output(args, cwd=cls.root, env={**cls.env, **extra}, text=True).strip()

        # Avoid the operator's .env files, keystores, manifests, cache and broadcast records.
        shutil.copytree(ROOT / "src", cls.root / "src")
        (cls.root / "lib").symlink_to(ROOT / "lib", target_is_directory=True)
        (cls.root / "script").mkdir()
        for name in ("script/deploy-kyc.py", "script/DeployKYC.s.sol", "foundry.toml", "remappings.txt",
                     ".foundry-version", ".gitignore"):
            shutil.copyfile(ROOT / name, cls.root / name)
        run("git", "init", "-q")
        run("git", "add", ".")
        run("git", "-c", "user.name=KYC test", "-c", "user.email=kyc@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "-qm", "Test deployment")
        cls.commit = run("git", "rev-parse", "HEAD")

        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        cls.url = f"http://127.0.0.1:{port}"
        anvil = subprocess.Popen(["anvil", "--silent", "--host", "127.0.0.1", "--port", str(port),
                                  "--chain-id", "9746", "--gas-limit", "200000000"], env=cls.env, cwd=cls.root)
        cls.addClassCleanup(anvil.wait, timeout=5)
        cls.addClassCleanup(anvil.terminate)
        for _ in range(100):
            try:
                accounts = cls.rpc("eth_accounts")
                break
            except OSError:
                time.sleep(0.05)
        else:
            raise RuntimeError("Anvil failed to start")

        # Reject anonymous calls immediately instead of waiting for rate-limit retries.
        cls.anonymous = []
        cls.submitted = []
        cls.estimates = {}

        class Gateway(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                data = json.loads(body)
                calls = data if isinstance(data, list) else [data]
                if self.headers.get_all("Authorization") != ["Bearer local-test"]:
                    cls.anonymous.extend(call["method"] for call in calls)
                    self.send_error(401)
                    return
                cls.submitted.extend(call["id"] for call in calls if call["method"] == "eth_sendRawTransaction")
                with urlopen(Request(cls.url, body, {"Content-Type": "application/json"}), timeout=10) as upstream:
                    result = upstream.read()
                if cls.estimates and isinstance(data, dict) and data["method"] == "eth_estimateGas":
                    request = data["params"][0]
                    size = len(request.get("data", request.get("input", "")))
                    if size in cls.estimates:
                        result = json.dumps(dict(jsonrpc="2.0", id=data["id"], result=hex(cls.estimates[size]))).encode()
                try:
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(result)))
                    self.end_headers()
                    self.wfile.write(result)
                except (BrokenPipeError, ConnectionResetError):
                    # Forge cancels outstanding polls once it sees a receipt.
                    pass

        gateway = ThreadingHTTPServer(("127.0.0.1", 0), Gateway)
        cls.env["TEST_GATEWAY"] = f"http://127.0.0.1:{gateway.server_port}"
        threading.Thread(target=gateway.serve_forever, daemon=True).start()
        cls.addClassCleanup(gateway.server_close)
        cls.addClassCleanup(gateway.shutdown)

        # Stub the existing hooks factory and controller getters. The KYC deployments are real.
        controller = "1EeBC079aE1e7dCDe31C74A7EF48fA8737673A6a"
        cls.rpc("anvil_setCode", "0x5Ad00b665eA71E27628D75102B1497CC75E531FB",
                f"0x73{controller}60005260206000f3")
        cls.rpc("anvil_setCode", "0x" + controller, "0x600160005260206000f3")

        cls.wallet, cls.password = folder / "wallet", folder / "password"
        cls.password.write_text(secrets.token_hex(16))
        run("cast", "wallet", "new", folder, "wallet", CAST_PASSWORD=cls.password.read_text())
        cls.sender = run("cast", "wallet", "address", "--keystore", cls.wallet, "--password-file", cls.password)
        (cls.root / ".env_kyc").write_text(
            "FOUNDRY_ETH_RPC_HEADERS='[\"Authorization: Bearer local-test\"]'\n"
            f"KYC_RPC_URL=https://rpc.wildcat.finance/1\nKYC_DEPLOYER={cls.sender}\n"
            f"KYC_ADMIN={cls.sender}\nKYC_KEEPER={accounts[1]}\n"
            f"KYC_KEYSTORE='{cls.wallet}'\nETH_PASSWORD='{cls.password}'\nETHERSCAN_API_KEY=local-test\n"
        )
        record = "DeployKYC.s.sol/9746/run-latest.json"
        cls.runfile = cls.root / "broadcast" / record
        cls.cache = cls.root / "ir-cache" / record
        cls.manifest = cls.root / "deployments/plasma-testnet/kyc-v2.json"

    @classmethod
    def rpc(cls, method, *params):
        body = json.dumps(dict(jsonrpc="2.0", id=1, method=method, params=params)).encode()
        with urlopen(Request(cls.url, body, {"Content-Type": "application/json"}), timeout=5) as reply:
            return json.load(reply)["result"]

    def setUp(self):
        self.anonymous.clear()
        self.submitted.clear()
        self.estimates.clear()
        self.addCleanup(lambda: self.assertEqual(self.anonymous, []))
        snapshot = self.rpc("evm_snapshot")
        self.addCleanup(self.rpc, "evm_revert", snapshot)
        # Each test gets its own history, including Forge's timestamped copies.
        for folder in (self.runfile.parent, self.cache.parent):
            for path in folder.glob("run-*.json"):
                path.unlink()
        self.manifest.unlink(missing_ok=True)

    def cli(self, mode, error=None, **extra):
        result = subprocess.run([sys.executable, "-c", LOCAL_RUNNER, mode, "9746"], cwd=self.root,
                                env={**self.env, **extra}, text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=180)
        if error:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn(error, result.stdout)
        else:
            self.assertEqual(result.returncode, 0, result.stdout)
        return result.stdout

    def unsent_run(self):
        self.rpc("anvil_setBalance", self.sender, hex(10**18))
        self.cli("simulate")
        # Forge saves this plan before the first transaction. No hash or receipt exists yet.
        for p in (self.runfile, self.cache):
            shutil.copyfile(p.parent / "dry-run" / p.name, p)
        return json.loads(self.runfile.read_text())

    def test_underfunded_then_fresh_broadcast(self):
        self.cli("broadcast", "Insufficient XPL")
        self.assertFalse(self.runfile.exists())
        self.rpc("anvil_setBalance", self.sender, hex(10**18))
        self.cli("broadcast")
        self.assertEqual(len(self.submitted), 2)
        self.assertEqual(json.loads(self.manifest.read_text())["sourceCommit"], self.commit)
        self.cli("broadcast", "Already recorded")
        self.assertEqual(self.rpc("eth_getTransactionCount", self.sender, "latest"), "0x2")

    def test_fresh_broadcast_after_local_rehearsal_and_runner_edit(self):
        self.rpc("anvil_setBalance", self.sender, hex(10**18))
        self.cache.parent.mkdir(parents=True, exist_ok=True)
        local = json.dumps({"transactions": [{"rpc": self.url}] * 2})
        backup = self.cache.with_name("run-123.json")
        backup.write_text(local)
        self.cache.write_text(local)
        wrapper = self.root / "script/deploy-kyc.py"
        self.addCleanup(wrapper.write_bytes, wrapper.read_bytes())
        wrapper.write_text(wrapper.read_text() + "\n# Local runner fix\n")
        self.assertIn("only local fork RPCs", self.cli("status"))
        self.cli("resume", "Missing Forge record")
        self.assertEqual(self.cache.read_text(), local)
        self.assertEqual(self.submitted, [])
        self.cli("broadcast")
        self.assertEqual(len(self.submitted), 2)
        self.assertEqual(backup.read_text(), local)
        self.assertEqual(json.loads(self.manifest.read_text())["sourceCommit"], self.commit)
        self.assertTrue(all(t["rpc"] == self.env["TEST_GATEWAY"]
                            for t in json.loads(self.cache.read_text())["transactions"]))

    def test_missing_live_record_never_starts_fresh(self):
        self.cache.parent.mkdir(parents=True, exist_ok=True)
        local = {"rpc": self.url}
        live = {"rpc": "https://rpc.wildcat.finance/9746"}
        for entries in ([live, live], [local, live], [local], [local, {**local, "hash": "0x01"}]):
            self.cache.write_text(json.dumps({"transactions": entries}))
            self.cli("broadcast", "without the broadcast record")
        self.cache.write_text(json.dumps({"transactions": [local, local]}))
        self.cache.with_name("run-123.json").write_text(json.dumps({"transactions": [live, live]}))
        self.cli("status", "without the broadcast record")
        self.cli("broadcast", "without the broadcast record")
        self.runfile.parent.mkdir(parents=True, exist_ok=True)
        self.runfile.with_name("run-123.json").write_text("{}")
        self.cli("broadcast", "historical broadcast")
        self.assertEqual(self.submitted, [])

    def test_fresh_broadcast_requires_release_solidity(self):
        solidity = self.root / "script/DeployKYC.s.sol"
        self.addCleanup(solidity.write_bytes, solidity.read_bytes())
        solidity.write_text(solidity.read_text() + "\n// Changed build input\n")
        self.cli("broadcast", "Restore the deployment inputs")
        self.assertEqual(self.submitted, [])

    def test_resume_unsent_then_retry_verification_without_signing(self):
        self.unsent_run()
        wrapper = self.root / "script/deploy-kyc.py"
        self.addCleanup(wrapper.write_bytes, wrapper.read_bytes())
        wrapper.write_text(wrapper.read_text() + "\n# Local runner fix\n")
        self.assertIn("resume 9746", self.cli("status"))
        self.cli("broadcast", "resume 9746")
        self.cli("resume")
        manifest = self.manifest.read_bytes()
        self.manifest.unlink()
        self.cli("resume", KYC_KEYSTORE="")
        self.cli("verify", KYC_KEYSTORE="")
        self.assertEqual(len(self.submitted), 2)
        self.assertNotIn(b"Bearer local-test", self.cache.read_bytes())
        self.assertTrue(all(t["rpc"] == self.env["TEST_GATEWAY"]
                            for t in json.loads(self.cache.read_text())["transactions"]))
        self.assertEqual(self.manifest.read_bytes(), manifest)
        self.assertEqual(self.rpc("eth_getTransactionCount", self.sender, "latest"), "0x2")

    def explorer(self, *statuses):
        # Exercise real forge verify-contract and verify-check with the registry already verified.
        self.rpc("anvil_setBalance", self.sender, hex(10**18))
        registry = subprocess.check_output(["cast", "compute-address", self.sender, "--nonce", "0"],
                                           cwd=self.root, env=self.env, text=True).strip().lower()
        submissions, checks = [], []
        responses = iter(statuses)

        class Explorer(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                self.respond(parse_qs(urlsplit(self.path).query))

            def do_POST(self):
                self.respond(parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode()))

            def respond(self, fields):
                action = fields["action"][0]
                if action == "getabi":
                    ok = fields["address"][0].lower() == registry
                    result = "[]" if ok else "Contract source code not verified"
                elif action == "verifysourcecode":
                    submissions.append(fields["contractaddress"][0].lower())
                    ok, result = True, f"submission{len(submissions)}"
                elif action == "checkverifystatus":
                    checks.append(fields["guid"][0])
                    result = next(responses)
                    ok = result == "Pass - Verified"
                else:
                    self.send_error(400)
                    return
                body = json.dumps(dict(status="1" if ok else "0", message="OK" if ok else "NOTOK",
                                       result=result)).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        explorer = ThreadingHTTPServer(("127.0.0.1", 0), Explorer)
        threading.Thread(target=explorer.serve_forever, daemon=True).start()
        self.addCleanup(explorer.server_close)
        self.addCleanup(explorer.shutdown)
        return f"http://127.0.0.1:{explorer.server_port}/api", submissions, checks

    def test_explorer_queue_resumes_by_guid_without_resubmitting(self):
        url, submissions, checks = self.explorer("Pending in queue", "Pending in queue",
                                                 "Max rate limit reached", "Pass - Verified")
        self.cli("broadcast", "script/deploy-kyc.py verify 9746", TEST_EXPLORER=url)
        self.assertFalse(self.manifest.exists())
        self.assertEqual(checks, ["submission1"] * 2)
        self.cli("verify", "Verification unconfirmed", KYC_KEYSTORE="", TEST_EXPLORER=url)
        self.assertFalse(self.manifest.exists())
        self.cli("verify", KYC_KEYSTORE="", TEST_EXPLORER=url)
        factory = json.loads(self.manifest.read_text())["contracts"]["KYCRoleProviderFactory"]
        self.assertEqual(submissions, [factory["address"].lower()])
        self.assertEqual(checks, ["submission1"] * 4)
        self.assertEqual(len(self.submitted), 2)
        self.assertFalse(list(self.cache.parent.glob("verify-*.guid")))

    def test_explorer_rejection_requires_explicit_retry(self):
        url, submissions, checks = self.explorer("Fail - Unable to verify", "Pass - Verified")
        self.cli("broadcast", "verification rejected", TEST_EXPLORER=url)
        self.assertFalse(self.manifest.exists())
        self.assertEqual(len(submissions), 1)
        self.cli("verify", KYC_KEYSTORE="", TEST_EXPLORER=url)
        self.assertTrue(self.manifest.exists())
        self.assertEqual(checks, ["submission1", "submission2"])
        self.assertEqual(len(self.submitted), 2)

    def test_resume_after_registry_only(self):
        self.resume_partial(receipt_saved=True)

    def test_registry_out_of_gas_requires_new_plan_and_network_gas(self):
        data = self.unsent_run()
        registry, factory = data["transactions"]
        # Burn the first CREATE nonce on Anvil. Forge retained the hash but no
        # receipt or pending entry when this happened on Sepolia.
        tx = registry["transaction"]
        tx["gas"] = hex(500_000)
        registry["hash"] = subprocess.check_output([
            "cast", "send", "--async", "--rpc-url", self.url, "--keystore", self.wallet,
            "--password-file", self.password, "--gas-limit", "500000", "--create", tx["input"]
        ], cwd=self.root, env=self.env, text=True).strip()
        for _ in range(100):
            receipt = self.rpc("eth_getTransactionReceipt", registry["hash"])
            if receipt:
                break
            time.sleep(0.05)
        self.assertIsNotNone(receipt)
        self.assertEqual(receipt["status"], "0x0")
        self.assertEqual(receipt["gasUsed"], tx["gas"])
        self.runfile.write_text(json.dumps(data))
        self.assertIn("broadcast 9746", self.cli("status"))
        self.cli("resume", "broadcast 9746")
        self.assertEqual(self.submitted, [])

        # Reproduce Sepolia's network estimates while local Forge still uses Cancun.
        self.estimates.update({len(tx["input"]): 13_851_963, len(factory["transaction"]["input"]): 37_058_103})
        self.cli("broadcast")
        backup = self.runfile.with_name(f"run-{data['timestamp']}.json")
        self.assertEqual(json.loads(backup.read_text()), data)
        self.assertEqual(len(self.submitted), 2)
        fresh = json.loads(self.runfile.read_text())["transactions"]
        self.assertEqual(fresh[0]["contractAddress"], factory["contractAddress"])
        for nonce, item in enumerate(fresh, 1):
            signed = self.rpc("eth_getTransactionByHash", item["hash"])
            self.assertEqual(int(signed["nonce"], 16), nonce)
            self.assertGreaterEqual(int(signed["gas"], 16), self.estimates[len(signed["input"])] * 13 // 10)
        self.assertTrue(self.manifest.exists())

    def test_resume_refuses_underpriced_saved_gas_limit(self):
        data = self.unsent_run()
        self.estimates[len(data["transactions"][1]["transaction"]["input"])] = 37_058_103
        self.cli("resume", "Unsafe gas limit for KYCRoleProviderFactory")
        self.assertEqual(self.submitted, [])

    def test_resume_after_mining_before_forge_saved_receipt(self):
        self.resume_partial(receipt_saved=False)

    def resume_partial(self, receipt_saved):
        data = self.unsent_run()
        registry = data["transactions"][0]
        receipt = json.loads(subprocess.check_output([
            "cast", "send", "--rpc-url", self.url, "--keystore", self.wallet, "--password-file", self.password,
            "--json", "--create", registry["transaction"]["input"]
        ], cwd=self.root, env=self.env, text=True))
        registry["hash"] = receipt["transactionHash"]
        if receipt_saved:
            data["receipts"] = [receipt]
        else:
            data["pending"] = [registry["hash"]]
        self.runfile.write_text(json.dumps(data))
        self.cli("verify", "resume 9746")
        self.cli("resume")
        self.assertEqual(len(self.submitted), 1)
        contracts = json.loads(self.manifest.read_text())["contracts"]
        self.assertEqual(contracts["KYCRegistry"]["transactionHash"], registry["hash"])
        self.assertEqual(self.rpc("eth_getTransactionCount", self.sender, "latest"), "0x2")

    def test_uncertain_state_does_not_sign(self):
        data = self.unsent_run()
        self.cli("resume", "does not match", KYC_KEEPER=self.sender)
        cache = self.cache.read_bytes()
        self.cache.write_text(self.cache.read_text().replace(self.env["TEST_GATEWAY"], "https://rpc.wildcat.finance/1"))
        self.cli("resume", "Saved RPC endpoints")
        self.cache.write_bytes(cache)
        solidity = self.root / "script/DeployKYC.s.sol"
        source = solidity.read_bytes()
        solidity.write_bytes(source + b"\n// Changed build input\n")
        try:
            self.cli("resume", "Restore the deployment inputs")
        finally:
            solidity.write_bytes(source)
        self.rpc("anvil_setBalance", self.sender, "0x0")
        self.cli("resume", "Insufficient XPL")
        self.rpc("anvil_setBalance", self.sender, hex(10**18))
        self.rpc("anvil_setNonce", self.sender, "0x1")
        self.cli("resume", "Expected deployer nonce 0")
        unknown = "0x" + "ab" * 32
        data["transactions"][0]["hash"] = unknown
        data["pending"] = [unknown]
        self.runfile.write_text(json.dumps(data))
        self.cli("resume", "pending or unconfirmed")
        self.assertFalse(self.manifest.exists())
        self.assertEqual(self.rpc("eth_getTransactionCount", self.sender, "latest"), "0x1")


if __name__ == "__main__":
    unittest.main()
