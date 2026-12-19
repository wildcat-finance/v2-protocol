const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { execFileSync } = require("node:child_process");
const { AbiCoder, getCreateAddress, toBeHex } = require("ethers");
const { assertActivationPlan, runApplyRun } = require("../factory-inventory");
const { buildHandoff, validateHandoff } = require("../generate-handoff");
const { buildRehearsalPlan, assertRehearsalPlan } = require("../sepolia-v2-5-fix-rotation");
const { historicalArtifacts, mockHistoricalInputs } = require("./helpers/historical-rotation");
const { loadReusedDeployments } = require("../reused-deployments");
const { kycV2Deployments, validateKycRoleProvider } = require("../role-provider-factories");
const rotation = require("../../deployments/sepolia/v2.5.9.json");
// v2.5.9 signed the membership pilot. rebuilding by name now selects the v2 policy provider.
const frozenPlan = require("../../deployments/sepolia/plan-v2.5.9.json");
const kycRecord = require("../../deployments/sepolia/inventory-pending-v2.5.9/17-kyc-role-provider.json");

const options = {
  rotation,
  reuseIdentityRegistry: true,
  reuseAccessListRoleProviderFactory: true,
  reusedDeployments: loadReusedDeployments(rotation),
};

test("v2.5.9 deploys one shared KYC provider and approves both wrapper paths", () => {
  const plan = frozenPlan;
  assertActivationPlan(plan, rotation.network, options);
  assert.equal(plan.transactions.length, 27);
  assert.ok(plan.transactions.slice(0, 15).every((tx) => tx.kind === "deploy"));
  assert.ok(plan.transactions.slice(15).every((tx) => tx.kind === "call"));
  assert.deepEqual(rotation.retirementTargets, []);
  assert.deepEqual(Array.from(options.reusedDeployments.keys()), ["access-list-role-provider-factory"]);
  assert.equal(kycRecord.role, "kycRoleProvider");
  assert.deepEqual(kycRecord.address, { $ref: "kyc-role-provider" });
});

test("v2.5.9 binds the KYC administrator and exact runtime", () => {
  for (const administrator of [null, "0x0000000000000000000000000000000000000000"]) {
    assert.throws(() => validateKycRoleProvider({ ...rotation.kycRoleProvider, administrator }), /administrator/);
  }
  const plan = structuredClone(frozenPlan);
  const provider = plan.transactions.find((tx) => tx.output === "kyc-role-provider");
  provider.constructorArgs.decoded = ["0x0000000000000000000000000000000000000001"];
  assert.throws(() => assertActivationPlan(plan, rotation.network, options), /deploy-kyc-role-provider/);
  const changed = { ...rotation, kycRoleProvider: { ...rotation.kycRoleProvider, runtimeCodeHash: "0x" + "11".repeat(32) } };
  assert.throws(() => assertActivationPlan(frozenPlan, rotation.network, { ...options, rotation: changed }),
    /deploy-kyc-role-provider/);
});

test("v2.5.9 rejects missing, misdirected or revoked wrapper approvals", () => {
  for (const marketType of ["standard", "revolving"]) {
    const plan = structuredClone(frozenPlan);
    const approval = plan.transactions.find((tx) => tx.id === `approve-${marketType}-wrapper-factory`);
    assert.equal(approval.to, rotation.authority.helper);
    approval.forwardedCall.args[0] = rotation.superseded.wrapperFactory;
    assert.throws(() => assertActivationPlan(plan, rotation.network, options), /wrapper-factory/);
    approval.forwardedCall.args = [{ $ref: "wildcat-4626-wrapper-factory" }, false];
    assert.throws(() => assertActivationPlan(plan, rotation.network, options), /wrapper-factory/);
    plan.transactions = plan.transactions.filter((tx) => tx !== approval);
    assert.throws(() => assertActivationPlan(plan, rotation.network, options), /exactly 27/);
  }
});

const release = require("../../deployments/sepolia/v2.5.10.json");
const combined = require("../../deployments/sepolia/plan-v2.5.10.json");
const { canonicalAddresses: previous } = require("../../deployments/sepolia/handoff-v2.5.9.json");
const combinedOptions = { ...options, rotation: release, reusedDeployments: loadReusedDeployments(release) };

test("v2.5.10 rotates the remediated core and deploys KYC infrastructure without a policy", (t) => {
  assertActivationPlan(combined, "sepolia", combinedOptions);
  const { transactions } = combined;
  assert.equal(combined.chainId, 11155111);
  assert.equal(combined.expectedExecutor, rotation.expectedExecutor);
  assert.equal(transactions.length, 28);
  assert.ok(transactions.slice(0, 16).every((tx) => tx.kind === "deploy"));
  assert.ok(transactions.slice(16).every((tx) => tx.kind === "call"));
  const [registry, factory] = transactions.slice(14, 16);
  assert.equal(registry.artifactName, "src/providers/KYCRegistry.sol:KYCRegistry");
  assert.equal(factory.artifactName, "src/providers/KYCRoleProviderFactory.sol:KYCRoleProviderFactory");
  assert.deepEqual(registry.constructorArgs.decoded, [combined.expectedExecutor, []]);
  assert.deepEqual(factory.constructorArgs.decoded, [combined.expectedExecutor, { $ref: "kyc-registry" }, [
    { $ref: "hooks-factory-standard" }, { $ref: "hooks-factory-revolving" },
  ]]);
  assert.deepEqual(factory.predicate.expect, { $ref: "kyc-registry" });
  for (const predecessor of frozenPlan.transactions.filter((tx) => tx.predicate.initCodeHash)) {
    const replacement = transactions.find((tx) => tx.id === predecessor.id);
    assert.notEqual(replacement.predicate.initCodeHash, predecessor.predicate.initCodeHash, predecessor.id);
  }
  for (const output of ["hooks-factory-standard", "hooks-factory-revolving"]) {
    assert.notEqual(transactions.find((tx) => tx.output === output).initCode,
      frozenPlan.transactions.find((tx) => tx.output === output).initCode);
  }
  assert.deepEqual(release.retirementTargets, []);
  const ceremony = require("../../deployments/sepolia/ceremony-v2.5.10-eoa.json");
  const recordedPlan = JSON.parse(ceremony.payload.artifacts.plan.json);
  mockHistoricalInputs(t, release, historicalArtifacts(release, recordedPlan));
  const rehearsal = buildRehearsalPlan(combined);
  assertRehearsalPlan(rehearsal, recordedPlan);
});

test("v2.5.10 rejects KYC cards bound to superseded factories, the pilot, or another administrator", () => {
  for (const settings of [null, {}, { administrator: toBeHex(0, 20) }]) {
    assert.throws(() => kycV2Deployments(settings), /kycV2.administrator/);
  }
  for (const mutate of [
    (args) => { args[2][0] = previous.standardHooksFactory; },
    (args) => { args[2].reverse(); },
    (args) => { args[1] = previous.kycRoleProvider; },
    (args) => { args[0] = previous.archController; },
  ]) {
    const copy = structuredClone(combined);
    mutate(copy.transactions.find((tx) => tx.output === "kyc-role-provider-factory").constructorArgs.decoded);
    assert.throws(() => assertActivationPlan(copy, "sepolia", combinedOptions), /kyc-role-provider-factory/);
  }
});

test("v2.5.10 receipt finalization publishes canonical core and KYC addresses and preserves the pilot history", async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "wildcat-v2510-finalize-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const sepolia = path.resolve(__dirname, "../../deployments/sepolia");
  const archive = path.join(sepolia, "ceremony-evidence/wildcat-v2.5.9-sepolia-live-ceremony-evidence-2026-11-19.zip");
  const inventoryPath = path.join(dir, "factory-inventory.json");
  const deploymentsPath = path.join(dir, "deployments.json");
  for (const file of [inventoryPath, deploymentsPath]) {
    fs.writeFileSync(file, execFileSync("unzip", ["-p", archive, "deployments/sepolia/" + path.basename(file)]));
  }
  const read = (file) => JSON.parse(fs.readFileSync(file, "utf8"));
  const baseline = read(inventoryPath);
  const deploymentsBefore = read(deploymentsPath);
  const planPath = path.join(sepolia, "plan-v2.5.10.json");
  const runStatePath = path.join(dir, "run.json");
  const run = Object.fromEntries(combined.transactions.map((tx, i) => [tx.id, {
    status: "verified", blockNumber: 13000000 + i, txHash: toBeHex(i + 1, 32),
    ...(tx.kind === "deploy" ? { resolvedAddress: getCreateAddress({ from: combined.expectedExecutor, nonce: i + 1 }) } : {}),
  }]));
  fs.writeFileSync(runStatePath, JSON.stringify(run));
  const pending = path.join(dir, "pending");
  fs.cpSync(path.join(sepolia, "inventory-pending-v2.5.10"), pending, { recursive: true });
  const args = { network: "sepolia", input: inventoryPath, deployments: deploymentsPath, plan: planPath,
    "run-state": runStatePath, "pending-directory": pending, "rpc-url": "http://localhost",
    output: path.join(dir, "reconcile.json"), handoff: path.join(dir, "handoff.json") };

  const registryFile = fs.readdirSync(pending).find((file) => file.endsWith("-kyc-registry.json"));
  const registryPath = path.join(pending, registryFile);
  const registryRecord = read(registryPath);
  fs.writeFileSync(registryPath, JSON.stringify({ ...registryRecord, address: { $ref: "kyc-role-provider-factory" } }));
  await assert.rejects(runApplyRun(args), /KYCRegistry/);
  assert.deepEqual(read(inventoryPath), baseline);
  assert.deepEqual(read(deploymentsPath), deploymentsBefore);
  fs.writeFileSync(registryPath, JSON.stringify(registryRecord));

  // serve the historical and synthetic receipts that inventory reconciliation reads.
  const factories = [...baseline.hooksFactories.filter((entry) => entry.registered).map((entry) => entry.address),
    run["deploy-hooks-factory-standard"].resolvedAddress, run["deploy-hooks-factory-revolving"].resolvedAddress];
  const receiptBlocks = new Map([...baseline.hooksFactories, ...baseline.wrapperFactories]
    .map((entry) => [entry.deployTxHash, entry.startBlock]));
  for (const entry of Object.values(run)) receiptBlocks.set(entry.txHash, entry.blockNumber);
  const wrapperFallbacks = new Map(baseline.wrapperFactories.map((entry) => [entry.address.toLowerCase(), entry.v1Factory]));
  wrapperFallbacks.set(run["deploy-wildcat-4626-wrapper-factory"].resolvedAddress.toLowerCase(), release.reused.v1WrapperFactory);
  const encoder = AbiCoder.defaultAbiCoder();
  t.mock.method(globalThis, "fetch", async (url, request) => {
    const { method, params } = JSON.parse(request.body);
    let result;
    if (method === "eth_chainId") result = toBeHex(combined.chainId);
    else if (method === "eth_getCode") result = "0x01";
    else if (method === "eth_getTransactionReceipt") result = { blockNumber: toBeHex(receiptBlocks.get(params[0])) };
    else if (method === "eth_call" && params[0].to === release.authority.archController) {
      result = encoder.encode(["address[]"], [factories]);
    } else if (method === "eth_call" && wrapperFallbacks.has(params[0].to.toLowerCase())) {
      result = encoder.encode(["address"], [wrapperFallbacks.get(params[0].to.toLowerCase())]);
    } else throw new Error("Unexpected inventory read: " + method);
    return { ok: true, json: async () => ({ result }) };
  });
  await runApplyRun(args);
  assert.equal(read(args.output).status, "green");
  const inventory = read(inventoryPath);
  const deployments = read(deploymentsPath);
  assert.equal(inventory.recordCount, baseline.recordCount + 3);
  assert.equal(deployments.KYCRoleProvider, undefined);
  assert.equal(deployments["KYCRoleProvider_v2.5.9"], previous.kycRoleProvider);
  for (const recordFile of fs.readdirSync(pending)) {
    const record = read(path.join(pending, recordFile));
    if (!record.address.$ref || record.address.$ref.endsWith("-secondary")) continue;
    const canonical = record.deploymentKey.replace(/_v2\.5\.10$/, "");
    assert.equal(deployments[canonical], run["deploy-" + record.address.$ref].resolvedAddress, canonical);
  }
  const handoff = buildHandoff({ network: "sepolia", release: release.release,
    inventoryPath, deploymentsPath, planPath, runStatePath });
  const validate = (value) => validateHandoff(value, inventory, deployments, "sepolia", release.release);
  assert.deepEqual(validate(handoff), []);
  assert.equal(handoff.canonicalAddresses.kycRoleProvider, undefined);
  for (const [alias, output] of [["kycRegistry", "kyc-registry"], ["kycRoleProviderFactory", "kyc-role-provider-factory"]]) {
    const receipt = run["deploy-" + output];
    assert.equal(handoff.canonicalAddresses[alias], receipt.resolvedAddress);
    const record = handoff.releaseContracts.find((entry) => entry.address === receipt.resolvedAddress);
    assert.equal(record.startBlock, receipt.blockNumber);
    assert.equal(record.deployTxHash, receipt.txHash);
    assert.equal(record.initialAdministrator, combined.expectedExecutor);
  }
  const record = handoff.releaseContracts.find((entry) => entry.address === deployments.KYCRoleProviderFactory);
  assert.equal(record.registry, deployments.KYCRegistry);
  assert.deepEqual(record.initialHooksFactories, [deployments.HooksFactory, deployments.HooksFactoryRevolving]);
  record.initialHooksFactories[0] = previous.standardHooksFactory;
  assert.ok(validate(handoff).some((message) => message.includes("KYC factory bindings")));
});
