const { test } = require("node:test");
const assert = require("node:assert/strict");
const { assertActivationPlan } = require("../factory-inventory");
const { loadReusedDeployments } = require("../reused-deployments");
const { validateKycRoleProvider } = require("../role-provider-factories");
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

test("KYC v2 deploys a registry and policy factory against both recorded Sepolia hooks factories", () => {
  const plan = require("../../deployments/sepolia/plan-v2.5.10-kyc.json");
  const { canonicalAddresses } = require("../../deployments/sepolia/handoff-v2.5.9.json");
  const [registry, factory] = plan.transactions;
  assert.equal(plan.chainId, 11155111);
  assert.equal(plan.expectedExecutor, rotation.expectedExecutor);
  assert.deepEqual(plan.transactions.map((tx) => tx.artifactName), [
    "src/providers/KYCRegistry.sol:KYCRegistry", "src/providers/KYCRoleProviderFactory.sol:KYCRoleProviderFactory",
  ]);
  assert.deepEqual(registry.constructorArgs.decoded, [plan.expectedExecutor, []]);
  assert.deepEqual(factory.constructorArgs.decoded, [plan.expectedExecutor, { $ref: registry.output }, [
    canonicalAddresses.standardHooksFactory, canonicalAddresses.revolvingHooksFactory,
  ]]);
  assert.deepEqual(factory.predicate.expect, { $ref: registry.output });
});
