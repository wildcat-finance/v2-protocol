#!/usr/bin/env node

const fs = require("fs");
const path = require("path");
const { createHash } = require("crypto");
const { execFileSync } = require("child_process");
const { Contract, JsonRpcProvider, getAddress, keccak256 } = require("ethers");

process.env.FOUNDRY_PROFILE = "deploy";

const { validatePlan } = require("./plan");
const { loadReusedDeployments } = require("./reused-deployments");
const { ROLE_PROVIDER_FACTORIES, KYC_ROLE_PROVIDER, KYC_REGISTRY, KYC_FACTORY,
  kycV2Deployments, validateKycRoleProvider } = require("./role-provider-factories");
const ACCESS_LIST_FACTORY = ROLE_PROVIDER_FACTORIES.find(
  ({ providerKind }) => providerKind === "ACCESS_LIST"
);

const REPO_ROOT = path.resolve(__dirname, "..");
const PACKAGE_PATH = path.join(REPO_ROOT, "package.json");
const DEFAULT_CONFIG = "deployments/sepolia/v2-5-sepolia-fix-1.json";
const PREVIOUS_PLAN_PATH = path.join(
  REPO_ROOT,
  "deployments/sepolia/plan-v2-5.json"
);
const DEFAULT_RPC_URL = "https://rpc.hinterlight.net/11155111";
const ANVIL_CHAIN_ID = 31337;
const REHEARSAL_SUFFIX = "-rehearsal";
const ZERO_ADDRESS = "0x0000000000000000000000000000000000000000";
const AUTHORITY_HELPER_FORWARD_SIGNATURE =
  "executeProtocolAction(address,bytes)";
const PREPARED_STORAGE =
  "script/common/PreparedInitCodeStorage.sol:PreparedInitCodeStorage";
const LINKED_STORAGE =
  "script/common/PreparedInitCodeStorage.sol:LinkedInitCodeStorage";
const OPTIMIZER_STEPS =
  "dhfoDgvulfnTUtnIf[xa[r]EscLMcCTUtTOntnfDIulLculVcul [j]Tpeulxa[rul]xa[r]cLgvifCTUca[r]LSsTOtfDnca[r]Iulc]jmul[jul] VcTOcul jmul";

const ARTIFACTS = {
  wrapperFactory: {
    artifactName:
      "src/vault/Wildcat4626WrapperFactory.sol:Wildcat4626WrapperFactory",
    source: "src/vault/Wildcat4626WrapperFactory.sol",
    contract: "Wildcat4626WrapperFactory",
    previousId: "deploy-wildcat-4626-wrapper-factory",
    previousAddressKey: "wrapperFactory",
    decision: "replace",
    reason: "embeds the corrected Wildcat4626Wrapper creation code",
  },
  identityRegistry: {
    artifactName:
      "src/WildcatBorrowerIdentityRegistry.sol:WildcatBorrowerIdentityRegistry",
    source: "src/WildcatBorrowerIdentityRegistry.sol",
    contract: "WildcatBorrowerIdentityRegistry",
    previousId: "deploy-borrower-identity-registry",
    decision: "reuse",
    reason: "bytecode and bindings are unchanged",
  },
  accessListFactory: {
    artifactName:
      "src/providers/AccessListRoleProviderFactory.sol:AccessListRoleProviderFactory",
    source: "src/providers/AccessListRoleProviderFactory.sol",
    contract: "AccessListRoleProviderFactory",
    previousId: "deploy-access-list-role-provider-factory",
    decision: "reuse",
    reason: "bytecode and bindings are unchanged",
  },
  standardMarket: {
    source: "src/market/WildcatMarket.sol",
    contract: "WildcatMarket",
    previousId: "deploy-wildcat-market-init-code-storage",
    previousAddressKey: "standardMarketInitCodeStorage",
    storedInitCode: true,
    decision: "replace",
    reason: "contains the delinquency and protocol-fee corrections",
  },
  standardFactory: {
    artifactName: "src/HooksFactory.sol:HooksFactory",
    source: "src/HooksFactory.sol",
    contract: "HooksFactory",
    previousId: "deploy-hooks-factory-standard",
    previousAddressKey: "standardHooksFactory",
    decision: "replace",
    reason: "must bind the replacement wrapper and standard market store",
  },
  revolvingMarket: {
    source: "src/market/WildcatMarketRevolving.sol",
    contract: "WildcatMarketRevolving",
    previousId: "deploy-wildcat-market-revolving-init-code-storage",
    previousAddressKey: "revolvingMarketInitCodeStorage",
    storedInitCode: true,
    decision: "replace",
    reason: "contains the revolving delinquency and protocol-fee corrections",
  },
  revolvingFactory: {
    artifactName: "src/HooksFactoryRevolving.sol:HooksFactoryRevolving",
    source: "src/HooksFactoryRevolving.sol",
    contract: "HooksFactoryRevolving",
    previousId: "deploy-hooks-factory-revolving",
    previousAddressKey: "revolvingHooksFactory",
    decision: "replace",
    reason: "must bind the replacement wrapper and revolving market store",
  },
  marketLensCore: {
    artifactName: "src/lens/MarketLensCore.sol:MarketLensCore",
    source: "src/lens/MarketLensCore.sol",
    contract: "MarketLensCore",
    previousId: "deploy-market-lens-core",
    previousAddressKey: "marketLensCore",
    decision: "replace",
    reason: "immutably binds the standard hooks factory",
  },
  marketLensAggregator: {
    artifactName: "src/lens/MarketLensAggregator.sol:MarketLensAggregator",
    source: "src/lens/MarketLensAggregator.sol",
    contract: "MarketLensAggregator",
    previousId: "deploy-market-lens-aggregator",
    previousAddressKey: "marketLensAggregator",
    decision: "replace",
    reason: "immutably binds the standard hooks factory",
  },
  marketLensLive: {
    artifactName: "src/lens/MarketLensLive.sol:MarketLensLive",
    source: "src/lens/MarketLensLive.sol",
    contract: "MarketLensLive",
    previousId: "deploy-market-lens-live",
    previousAddressKey: "marketLensLive",
    decision: "replace",
    reason: "immutably binds the standard hooks factory",
  },
  marketLens: {
    artifactName: "src/lens/MarketLens.sol:MarketLens",
    source: "src/lens/MarketLens.sol",
    contract: "MarketLens",
    previousId: "deploy-market-lens",
    previousAddressKey: "marketLens",
    decision: "replace",
    reason:
      "immutably binds the standard hooks factory and replacement helpers",
  },
  openTermHooks: {
    source: "src/access/OpenTermHooks.sol",
    contract: "OpenTermHooks",
    previousId: "deploy-open-term-hooks-init-code-storage",
    previousAddressKey: "openTermHooksInitCodeStorage",
    storedInitCode: true,
    decision: "replace",
    reason: "inherits the corrected transfer-recipient policy",
  },
  fixedTermHooks: {
    source: "src/access/FixedTermHooks.sol",
    contract: "FixedTermHooks",
    previousId: "deploy-fixed-term-hooks-init-code-storage",
    previousAddressKey: "fixedTermHooksInitCodeStorage",
    storedInitCode: true,
    decision: "replace",
    reason: "inherits the corrected transfer-recipient policy",
  },
  periodicTermHooks: {
    source: "src/access/PeriodicTermHooks.sol",
    contract: "PeriodicTermHooks",
    previousId: "deploy-periodic-term-hooks-init-code-storage",
    previousAddressKey: "periodicTermHooksInitCodeStorage",
    storedInitCode: true,
    decision: "replace",
    reason: "inherits the corrected transfer-recipient policy",
  },
};

const EXPECTED_IDS = [
  "deploy-wildcat-4626-wrapper-factory",
  "deploy-wildcat-market-init-code-storage",
  "deploy-hooks-factory-standard",
  "deploy-wildcat-market-revolving-init-code-storage",
  "deploy-hooks-factory-revolving",
  "deploy-market-lens-core",
  "deploy-market-lens-aggregator",
  "deploy-market-lens-live",
  "deploy-market-lens",
  "deploy-open-term-hooks-init-code-storage",
  "deploy-fixed-term-hooks-init-code-storage",
  "deploy-periodic-term-hooks-init-code-storage",
  "register-controller-factory-standard",
  "register-controller-factory-revolving",
  "add-standard-open-term-template",
  "add-standard-fixed-term-template",
  "add-standard-periodic-term-template",
  "add-revolving-open-term-template",
  "add-revolving-fixed-term-template",
  "add-revolving-periodic-term-template",
  "register-hooks-factory-standard",
  "register-hooks-factory-revolving",
];

function usage() {
  console.log(`Usage:
  node scripts/sepolia-v2-5-fix-rotation.js generate
  node scripts/sepolia-v2-5-fix-rotation.js generate-inventory-pending
  node scripts/sepolia-v2-5-fix-rotation.js generate-rehearsal
    [--plan <path>] [--package <path>]
  node scripts/sepolia-v2-5-fix-rotation.js validate
  node scripts/sepolia-v2-5-fix-rotation.js preflight
    [--rehearsal] [--rpc-url <url>] [--out <path>]
  node scripts/sepolia-v2-5-fix-rotation.js verify-activation
    --run-state <path> [--rehearsal] [--plan <path>]
    [--preflight <path>] [--rpc-url <url>] [--out <path>]
  node scripts/sepolia-v2-5-fix-rotation.js finalize-template-update
    --run-state <path> --preflight <path> [--rpc-url <url>] [--output-dir <path>]

All commands accept --config <path> or SEPOLIA_REPLACEMENT_CONFIG.
All commands are read-only with respect to Sepolia. generate writes local plan
artifacts and never signs or broadcasts a transaction.`);
}

function parseArgs(argv) {
  const args = {};
  for (let index = 0; index < argv.length; index += 1) {
    const token = argv[index];
    if (!token.startsWith("--"))
      throw new Error(`Unexpected argument: ${token}`);
    const key = token.slice(2);
    const value = argv[index + 1];
    if (!value || value.startsWith("--")) {
      args[key] = true;
    } else {
      args[key] = value;
      index += 1;
    }
  }
  return args;
}

function readJson(filePath) {
  return JSON.parse(fs.readFileSync(filePath, "utf8"));
}

function writeJson(filePath, value) {
  fs.mkdirSync(path.dirname(filePath), { recursive: true });
  fs.writeFileSync(filePath, `${JSON.stringify(value, null, 2)}\n`, "utf8");
}

function config() {
  const configPath = path.resolve(
    REPO_ROOT,
    process.env.SEPOLIA_REPLACEMENT_CONFIG || DEFAULT_CONFIG
  );
  const value = readJson(configPath);
  const protocolVersion =
    value.protocolVersion || readJson(PACKAGE_PATH).version;
  if (value.contractSourceCommit === null) {
    throw new Error("Set contractSourceCommit to the reviewed contract commit before preparing the ceremony");
  }
  if (value.kycRoleProvider !== undefined) validateKycRoleProvider(value.kycRoleProvider);
  if (value.kycV2 !== undefined) {
    if (value.kycRoleProvider !== undefined) throw new Error("Select a single KYC generation");
    kycV2Deployments(value.kycV2);
  }
  if (value.approveWrapperForNukeProtection !== undefined && typeof value.approveWrapperForNukeProtection !== "boolean") {
    throw new Error("approveWrapperForNukeProtection must be a boolean");
  }
  if ((value.kycRoleProvider || value.kycV2 || value.approveWrapperForNukeProtection) &&
      (!isCurrentCeremony(value) || isTemplateUpdate(value))) {
    throw new Error("KYC deployment and wrapper approval require a factory activation");
  }
  if (
    !["1.0.0", "1.1.0"].includes(value.schemaVersion) ||
    value.network !== "sepolia" ||
    value.chainId !== 11155111 ||
    typeof value.release !== "string" ||
    !/^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*$/.test(value.release) ||
    !/^[0-9a-f]{40}$/.test(value.contractSourceCommit) ||
    typeof protocolVersion !== "string" ||
    !/^\d+\.\d+\.\d+$/.test(protocolVersion) ||
    value.authorityPolicy !== "fixed"
  ) {
    throw new Error(
      `Invalid factory-replacement config: ${path.relative(
        REPO_ROOT,
        configPath
      )}`
    );
  }
  for (const address of [
    value.expectedExecutor,
    ...Object.values(value.authority),
    ...Object.values(value.reused),
    ...Object.values(existingBindings(value)),
    ...Object.values(value.previousTemplates || {}),
    value.templateFees.feeRecipient,
    value.templateFees.originationFeeAsset,
    ...value.retirementTargets,
  ]) {
    if (getAddress(address) !== address) {
      throw new Error(
        `Factory-replacement config address is not checksummed: ${address}`
      );
    }
  }
  assertEqual(
    value.retirementTargets,
    isCurrentCeremony(value)
      ? []
      : [
          value.superseded.standardHooksFactory,
          value.superseded.revolvingHooksFactory,
        ],
    "Retirement targets"
  );
  if (isCurrentCeremony(value)) {
    assertEqual(
      protocolVersion,
      readJson(PACKAGE_PATH).version,
      "Protocol version"
    );
    assertEqual(value.release, `v${protocolVersion}`, "Release label");
  }
  if (value.activationScope !== undefined && !isTemplateUpdate(value)) {
    throw new Error("Unknown activation scope");
  }
  if (isTemplateUpdate(value)) {
    if (!isCurrentCeremony(value) || !/^v\d+\.\d+\.\d+$/.test(value.baseRelease) ||
        !/^[0-9a-f]{40}$/.test(value.inventoryBaselineCommit)) {
      throw new Error("Template update requires a pinned base release");
    }
    assertEqual(Object.keys(value.previousTemplates),
      ["OpenTermHooks", "FixedTermHooks", "PeriodicTermHooks"], "Previous templates");
  }
  if (value.reusedDeployments && (!isCurrentCeremony(value) || isTemplateUpdate(value))) {
    throw new Error("Deployment reuse requires a current factory activation");
  }
  loadReusedDeployments(value);
  return { ...value, protocolVersion };
}

function isTemplateUpdate(rotation) {
  return rotation.activationScope === "templates";
}

function existingBindings(rotation) {
  return rotation.existing || rotation.superseded;
}

function baselineJson(rotation, name) {
  return JSON.parse(git("show", `${rotation.inventoryBaselineCommit}:deployments/sepolia/${name}`));
}

function templateReuseOutputs(rotation) {
  return new Map([
    ["hooks-factory-standard", rotation.existing.standardHooksFactory],
    ["hooks-factory-revolving", rotation.existing.revolvingHooksFactory],
    ["wildcat-4626-wrapper-factory", rotation.existing.wrapperFactory],
    ["wildcat-market-init-code-storage", rotation.reused.standardMarketInitCodeStorage],
    ["wildcat-market-revolving-init-code-storage", rotation.reused.revolvingMarketInitCodeStorage],
    ["market-lens", rotation.reused.marketLens],
    ["market-lens-core", rotation.reused.marketLensCore],
    ["market-lens-aggregator", rotation.reused.marketLensAggregator],
    ["market-lens-live", rotation.reused.marketLensLive],
    ["access-list-role-provider-factory", rotation.reused.accessListRoleProviderFactory],
  ]);
}

function assertTemplateBaseline(rotation, artifacts) {
  const baseline = baselineJson(rotation, `handoff-${rotation.baseRelease}.json`);
  const oldPlan = baselineJson(rotation, `plan-${rotation.baseRelease}.json`);
  const deployed = baselineJson(rotation, "deployments.json");
  const current = readJson(path.join(REPO_ROOT, "deployments/sepolia/deployments.json"));
  assertEqual(readJson(path.join(REPO_ROOT, "deployments/sepolia/factory-inventory.json")),
    baselineJson(rotation, "factory-inventory.json"), "Unchanged factory inventory");
  for (const [output, address] of templateReuseOutputs(rotation)) {
    const entry = oldPlan.transactions.find((entry) => entry.output === output);
    const artifact = Object.values(artifacts).find((artifact) =>
      artifact.previousId === entry?.id || artifact.output === output);
    if (!artifact) throw new Error(`Missing reused artifact for ${output}`);
    const key = artifact.storedInitCode ? `${artifact.contract}_initCodeStorage` : artifact.contract;
    const record = baseline.releaseContracts.find((record) =>
      record.deploymentKey === `${key}_${rotation.baseRelease}`);
    if (!entry || !record || record.address !== address || !record.deployTxHash) {
      throw new Error(`Reused ${output} is absent from the receipt-backed baseline`);
    }
    assertEqual(artifact.storedInitCode ? keccak256(artifact.bytecode) : artifact.bytecode,
      artifact.storedInitCode ? entry.predicate.initCodeHash : entry.initCode,
      `${output} bytecode differs from baseline`);
  }
  assertEqual(rotation.reused.borrowerIdentityRegistry, deployed.WildcatBorrowerIdentityRegistry,
    "Reused borrower identity registry");
  assertEqual(rotation.reused.v1WrapperFactory, baseline.routing.wrapper4626.v1Factory,
    "Reused V1 wrapper factory");
  for (const key of ["HooksFactory", "HooksFactoryRevolving", "Wildcat4626WrapperFactory",
    "WildcatBorrowerIdentityRegistry", "AccessListRoleProviderFactory", "MarketLens"]) {
    assertEqual(current[key], deployed[key], `${key} baseline alias`);
  }
  for (const [name, address] of Object.entries(rotation.previousTemplates)) {
    assertEqual(address, deployed[`${name}_initCodeStorage_${rotation.baseRelease}`], `${name} baseline template`);
  }
}

function assertReusedArtifacts(rotation, artifacts) {
  const reused = loadReusedDeployments(rotation);
  if (reused.size) {
    const baseline = baselineJson(rotation, "deployments.json");
    const current = readJson(path.join(REPO_ROOT, "deployments/sepolia/deployments.json"));
    assertEqual(readJson(path.join(REPO_ROOT, "deployments/sepolia/factory-inventory.json")),
      baselineJson(rotation, "factory-inventory.json"), "Unchanged baseline factory inventory");
    for (const [name, key] of [["standardHooksFactory", "HooksFactory"],
      ["revolvingHooksFactory", "HooksFactoryRevolving"], ["wrapperFactory", "Wildcat4626WrapperFactory"]]) {
      assertEqual(existingBindings(rotation)[name], baseline[key], `${name} predecessor baseline`);
      assertEqual(current[key], baseline[key], `${key} baseline alias`);
    }
    assertEqual(rotation.reused.borrowerIdentityRegistry, baseline.WildcatBorrowerIdentityRegistry,
      "Reused borrower identity registry baseline");
    for (const record of reused.values()) {
      const key = record.provenance.deploymentKey.replace(/_v\d+\.\d+\.\d+$/, "");
      assertEqual(record.address, baseline[key], `${key} reused baseline alias`);
      assertEqual(current[key], baseline[key], `${key} baseline alias`);
    }
  }
  for (const [output, record] of reused) {
    const artifact = Object.values(artifacts).find((value) =>
      value.output === output || value.previousId === `deploy-${output}`);
    if (!artifact) throw new Error(`Missing reused artifact for ${output}`);
    assertEqual(artifact.bytecode, record.bytecode, `${output} bytecode differs from baseline`);
    if (!record.initCodeHash) {
      assertEqual(keccak256(artifact.artifact.deployedBytecode.object), record.runtimeCodeHash,
        `${output} runtime differs from baseline`);
    }
  }
  return reused;
}

function isCurrentCeremony(rotation) {
  return rotation.schemaVersion === "1.1.0";
}

function git(...args) {
  const result = execFileSync("git", args, {
    cwd: REPO_ROOT,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  });
  return args.includes("-z") ? result : result.trim();
}

function changedSourceFiles(directory, commit, paths = []) {
  const list = (...args) => git("-C", directory, ...args).split("\0").filter(Boolean);
  const changed = list("diff", "--name-only", "--no-renames", "--ignore-submodules=none",
    "-z", `${commit}^{commit}`, "--", ...paths);
  const untracked = list("ls-files", "--others", "--exclude-standard", "-z", "--", ...paths);
  const sources = untracked.map((name) => name.replace(/\/$/, ""));
  for (const name of changed) {
    const child = path.join(directory, name);
    if (fs.existsSync(path.join(child, ".git"))) {
      // A dirty gitlink can be just a README edit. Compare the files at its recorded revision.
      const entry = git("-C", directory, "ls-tree", commit, "--", name);
      const gitlink = entry.match(/^160000 commit ([0-9a-f]+)\t/);
      if (gitlink) {
        sources.push(...changedSourceFiles(child, gitlink[1]).map((file) => `${name}/${file}`));
        continue;
      }
    }
    sources.push(name);
  }
  return sources;
}

function changedDeploymentSources(rotation) {
  const paths = ["src", "lib", "script/common", "foundry.toml", "remappings.txt"];
  const sources = changedSourceFiles(REPO_ROOT, rotation.contractSourceCommit, paths);
  for (const setting of ["foundry.toml", "remappings.txt"]) {
    if (sources.includes(setting)) {
      throw new Error(`Deployment compiler settings differ from the pinned source: ${setting}`);
    }
  }
  return sources;
}

function artifactPath(source, contract) {
  return path.join(
    REPO_ROOT,
    "deploy-out",
    path.basename(source),
    `${contract}.json`
  );
}

function loadDeployArtifact(source, contract, rotation, changedSources) {
  const filePath = artifactPath(source, contract);
  if (!fs.existsSync(filePath)) {
    throw new Error(
      `Missing deploy artifact: ${path.relative(REPO_ROOT, filePath)}`
    );
  }
  const artifact = readJson(filePath);
  if (
    !isCurrentCeremony(rotation) &&
    artifact.abi.some(
      (entry) =>
        entry.type === "function" &&
        entry.name === "getHooksTemplateInitCodeHash"
    )
  ) {
    throw new Error(
      "The fix-1 ceremony uses the historical factory interface. Use its pinned source to reproduce it; use script/deploy/v2-5 for new artifact-bound registrations."
    );
  }
  const metadata =
    typeof artifact.metadata === "string"
      ? JSON.parse(artifact.metadata)
      : artifact.metadata;
  const target = metadata.settings?.compilationTarget || {};
  const optimizer = metadata.settings?.optimizer;
  const optimizerMatches = isCurrentCeremony(rotation)
    ? optimizer?.runs === 1 &&
      optimizer?.details?.yul === true &&
      optimizer?.details?.yulDetails?.stackAllocation === true &&
      optimizer?.details?.yulDetails?.optimizerSteps ===
        `${OPTIMIZER_STEPS}:fDnTOcmu` &&
      metadata.settings?.metadata?.bytecodeHash === "none" &&
      metadata.settings?.metadata?.appendCBOR === false
    : optimizer?.enabled === true && optimizer?.runs === 44;
  if (
    metadata.compiler?.version !== "0.8.25+commit.b61c2a91" ||
    !optimizerMatches ||
    metadata.settings?.viaIR !== true ||
    metadata.settings?.evmVersion !== "cancun" ||
    target[source] !== contract
  ) {
    throw new Error(
      `${path.relative(
        REPO_ROOT,
        filePath
      )} is not a canonical deploy-profile artifact`
    );
  }
  for (const [sourceName, sourceMetadata] of Object.entries(
    metadata.sources || {}
  )) {
    if (changedSources.some((name) => sourceName === name || sourceName.startsWith(`${name}/`))) {
      throw new Error(
        `Deployment source differs from the pinned version: ${sourceName} (compiled into ${contract})`
      );
    }
    const sourcePath = path.join(REPO_ROOT, sourceName);
    if (!fs.existsSync(sourcePath)) {
      throw new Error(`Artifact source is missing: ${sourceName}`);
    }
    const actualHash = keccak256(fs.readFileSync(sourcePath));
    if (actualHash.toLowerCase() !== sourceMetadata.keccak256?.toLowerCase()) {
      throw new Error(`Deploy artifact is stale for ${sourceName}`);
    }
  }
  const bytecode = artifact.bytecode?.object;
  if (typeof bytecode !== "string" || !/^0x[0-9a-fA-F]+$/.test(bytecode)) {
    throw new Error(
      `Invalid creation bytecode in ${path.relative(REPO_ROOT, filePath)}`
    );
  }
  return { artifact, bytecode };
}

function loadArtifacts(rotation, changedSources = []) {
  const definitions = { ...ARTIFACTS };
  if (rotation.kycRoleProvider) definitions.kycRoleProvider = KYC_ROLE_PROVIDER;
  if (rotation.kycV2) {
    definitions.kycRegistry = KYC_REGISTRY;
    definitions.kycFactory = KYC_FACTORY;
  }
  if (isCurrentCeremony(rotation)) {
    delete definitions.accessListFactory;
    definitions[ACCESS_LIST_FACTORY.contract] = ACCESS_LIST_FACTORY;
    for (const artifactName of [PREPARED_STORAGE, LINKED_STORAGE]) {
      const [source, contract] = artifactName.split(":");
      definitions[contract] = { source, contract, artifactName };
    }
    definitions.splitReader = {
      source: "src/libraries/LibSplitInitCode.sol",
      contract: "SplitInitCodeReader",
    };
  }
  return Object.fromEntries(
    Object.entries(definitions).map(([key, definition]) => [
      key,
      {
        ...definition,
        ...loadDeployArtifact(definition.source, definition.contract, rotation, changedSources),
      },
    ])
  );
}

function ref(output) {
  return { $ref: output };
}

function envelope(rotation, to, kind) {
  return {
    chainId: rotation.chainId,
    expectedExecutor: rotation.expectedExecutor,
    to: kind === "deploy" ? null : to,
    value: "0",
    data:
      kind === "deploy" ? "initCode+constructorArgs" : "functionSignature+args",
    gasLimitPolicy: "estimate*1.3",
    nonceCheck: "display-and-confirm",
  };
}

function deploy(rotation, values) {
  return {
    id: values.id,
    kind: "deploy",
    artifactName: values.artifactName,
    constructorArgs: { decoded: values.args },
    output: values.output,
    description: values.description,
    envelope: envelope(rotation, null, "deploy"),
    predicate: values.predicate,
    after: values.after ? [values.after] : [],
  };
}

function call(rotation, values) {
  return {
    id: values.id,
    kind: "call",
    to: values.to,
    functionSignature: values.signature,
    args: values.args,
    description: values.description,
    envelope: envelope(rotation, values.to, "call"),
    predicate: values.predicate,
    after: [values.after],
  };
}

function codePresent(output) {
  return { type: "codePresent", target: ref(output) };
}

function callEq(target, sig, args, expect) {
  return { type: "callEq", target, call: { sig, args }, expect };
}

function buildEntries(rotation, artifacts) {
  const initCodeStorage = "script/common/DeployScriptBase.sol:InitCodeStorage";
  const standardMarketHash = keccak256(artifacts.standardMarket.bytecode);
  const revolvingMarketHash = keccak256(artifacts.revolvingMarket.bytecode);
  const fees = rotation.templateFees;
  const versionLabel = `v${rotation.protocolVersion}`;
  const releaseLabel = `Sepolia ${versionLabel}`;
  const codeLabel = isCurrentCeremony(rotation)
    ? releaseLabel
    : `corrected ${releaseLabel}`;
  const factoryLabel = isCurrentCeremony(rotation)
    ? releaseLabel
    : `replacement ${releaseLabel}`;
  const registrationLabel = isCurrentCeremony(rotation)
    ? versionLabel
    : "replacement";
  const entries = [];

  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[0],
      artifactName: ARTIFACTS.wrapperFactory.artifactName,
      args: [
        rotation.authority.archController,
        rotation.reused.v1WrapperFactory,
      ],
      output: "wildcat-4626-wrapper-factory",
      description: `Deploy the ${codeLabel} ERC-4626 wrapper factory.`,
      predicate: callEq(
        ref("wildcat-4626-wrapper-factory"),
        "v1Factory() view returns (address)",
        [],
        rotation.reused.v1WrapperFactory
      ),
    })
  );
  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[1],
      artifactName: initCodeStorage,
      args: [artifacts.standardMarket.bytecode],
      output: "wildcat-market-init-code-storage",
      description: `Deploy the ${codeLabel} WildcatMarket init-code store.`,
      predicate: codePresent("wildcat-market-init-code-storage"),
      after: EXPECTED_IDS[0],
    })
  );
  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[2],
      artifactName: ARTIFACTS.standardFactory.artifactName,
      args: [
        rotation.authority.archController,
        rotation.authority.sanctionsSentinel,
        ref("wildcat-4626-wrapper-factory"),
        ref("wildcat-market-init-code-storage"),
        standardMarketHash,
        rotation.reused.borrowerIdentityRegistry,
      ],
      output: "hooks-factory-standard",
      description: `Deploy the ${factoryLabel} standard hooks factory.`,
      predicate: callEq(
        ref("hooks-factory-standard"),
        "marketInitCodeStorage() view returns (address)",
        [],
        ref("wildcat-market-init-code-storage")
      ),
      after: EXPECTED_IDS[1],
    })
  );
  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[3],
      artifactName: initCodeStorage,
      args: [artifacts.revolvingMarket.bytecode],
      output: "wildcat-market-revolving-init-code-storage",
      description: `Deploy the ${codeLabel} WildcatMarketRevolving init-code store.`,
      predicate: codePresent("wildcat-market-revolving-init-code-storage"),
      after: EXPECTED_IDS[2],
    })
  );
  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[4],
      artifactName: ARTIFACTS.revolvingFactory.artifactName,
      args: [
        rotation.authority.archController,
        rotation.authority.sanctionsSentinel,
        ref("wildcat-4626-wrapper-factory"),
        ref("wildcat-market-revolving-init-code-storage"),
        revolvingMarketHash,
        rotation.reused.borrowerIdentityRegistry,
      ],
      output: "hooks-factory-revolving",
      description: `Deploy the ${factoryLabel} revolving hooks factory.`,
      predicate: callEq(
        ref("hooks-factory-revolving"),
        "marketInitCodeStorage() view returns (address)",
        [],
        ref("wildcat-market-revolving-init-code-storage")
      ),
      after: EXPECTED_IDS[3],
    })
  );

  const lens = [
    [
      EXPECTED_IDS[5],
      ARTIFACTS.marketLensCore.artifactName,
      "market-lens-core",
      "core helper",
    ],
    [
      EXPECTED_IDS[6],
      ARTIFACTS.marketLensAggregator.artifactName,
      "market-lens-aggregator",
      "aggregation helper",
    ],
    [
      EXPECTED_IDS[7],
      ARTIFACTS.marketLensLive.artifactName,
      "market-lens-live",
      "live-data helper",
    ],
  ];
  for (const [id, artifactName, output, label] of lens) {
    entries.push(
      deploy(rotation, {
        id,
        artifactName,
        args: [
          rotation.authority.archController,
          ref("hooks-factory-standard"),
        ],
        output,
        description: `Deploy the ${factoryLabel} market-lens ${label}.`,
        predicate: callEq(
          ref(output),
          "hooksFactory() view returns (address)",
          [],
          ref("hooks-factory-standard")
        ),
        after: entries.at(-1).id,
      })
    );
  }
  entries.push(
    deploy(rotation, {
      id: EXPECTED_IDS[8],
      artifactName: ARTIFACTS.marketLens.artifactName,
      args: [
        rotation.authority.archController,
        ref("hooks-factory-standard"),
        ref("market-lens-core"),
        ref("market-lens-aggregator"),
        ref("market-lens-live"),
      ],
      output: "market-lens",
      description: `Deploy the ${factoryLabel} market-lens facade.`,
      predicate: callEq(
        ref("market-lens"),
        "aggregationHelper() view returns (address)",
        [],
        ref("market-lens-aggregator")
      ),
      after: EXPECTED_IDS[7],
    })
  );

  const templates = [
    [
      EXPECTED_IDS[9],
      "open-term-hooks-init-code-storage",
      artifacts.openTermHooks,
    ],
    [
      EXPECTED_IDS[10],
      "fixed-term-hooks-init-code-storage",
      artifacts.fixedTermHooks,
    ],
    [
      EXPECTED_IDS[11],
      "periodic-term-hooks-init-code-storage",
      artifacts.periodicTermHooks,
    ],
  ];
  for (const [id, output, artifact] of templates) {
    entries.push(
      deploy(rotation, {
        id,
        artifactName: initCodeStorage,
        args: [artifact.bytecode],
        output,
        description: `Deploy the ${codeLabel} ${artifact.contract} init-code store.`,
        predicate: codePresent(output),
        after: entries.at(-1).id,
      })
    );
  }

  entries.push(
    call(rotation, {
      id: EXPECTED_IDS[12],
      to: rotation.authority.archController,
      signature: "registerControllerFactory(address)",
      args: [ref("hooks-factory-standard")],
      description: `Register the ${registrationLabel} standard factory for market deployment.`,
      predicate: callEq(
        rotation.authority.archController,
        "isRegisteredControllerFactory(address) view returns (bool)",
        [ref("hooks-factory-standard")],
        true
      ),
      after: EXPECTED_IDS[11],
    })
  );
  entries.push(
    call(rotation, {
      id: EXPECTED_IDS[13],
      to: rotation.authority.archController,
      signature: "registerControllerFactory(address)",
      args: [ref("hooks-factory-revolving")],
      description: `Register the ${registrationLabel} revolving factory for market deployment.`,
      predicate: callEq(
        rotation.authority.archController,
        "isRegisteredControllerFactory(address) view returns (bool)",
        [ref("hooks-factory-revolving")],
        true
      ),
      after: EXPECTED_IDS[12],
    })
  );

  const templateCalls = [
    [
      "standard",
      "open-term",
      "OpenTermHooks",
      "open-term-hooks-init-code-storage",
    ],
    [
      "standard",
      "fixed-term",
      "FixedTermHooks",
      "fixed-term-hooks-init-code-storage",
    ],
    [
      "standard",
      "periodic-term",
      "PeriodicTermHooks",
      "periodic-term-hooks-init-code-storage",
    ],
    [
      "revolving",
      "open-term",
      "OpenTermHooks",
      "open-term-hooks-init-code-storage",
    ],
    [
      "revolving",
      "fixed-term",
      "FixedTermHooks",
      "fixed-term-hooks-init-code-storage",
    ],
    [
      "revolving",
      "periodic-term",
      "PeriodicTermHooks",
      "periodic-term-hooks-init-code-storage",
    ],
  ];
  for (let index = 0; index < templateCalls.length; index += 1) {
    const [marketType, term, name, storage] = templateCalls[index];
    const factory = `hooks-factory-${marketType}`;
    entries.push(
      call(rotation, {
        id: `add-${marketType}-${term}-template`,
        to: ref(factory),
        signature:
          "addHooksTemplate(address,string,address,address,uint80,uint16)",
        args: [
          ref(storage),
          name,
          fees.feeRecipient,
          fees.originationFeeAsset,
          fees.originationFeeAmount,
          fees.protocolFeeBips,
        ],
        description: isCurrentCeremony(rotation)
          ? `Add ${name} to the ${versionLabel} ${marketType} factory.`
          : `Add corrected ${name} to the replacement ${marketType} factory.`,
        predicate: callEq(
          ref(factory),
          "isHooksTemplate(address) view returns (bool)",
          [ref(storage)],
          true
        ),
        after: entries.at(-1).id,
      })
    );
  }

  entries.push(
    call(rotation, {
      id: EXPECTED_IDS[20],
      to: ref("hooks-factory-standard"),
      signature: "registerWithArchController()",
      args: [],
      description: `Register the ${registrationLabel} standard factory as a controller.`,
      predicate: callEq(
        rotation.authority.archController,
        "isRegisteredController(address) view returns (bool)",
        [ref("hooks-factory-standard")],
        true
      ),
      after: EXPECTED_IDS[19],
    })
  );
  entries.push(
    call(rotation, {
      id: EXPECTED_IDS[21],
      to: ref("hooks-factory-revolving"),
      signature: "registerWithArchController()",
      args: [],
      description: `Register the ${registrationLabel} revolving factory as a controller.`,
      predicate: callEq(
        rotation.authority.archController,
        "isRegisteredController(address) view returns (bool)",
        [ref("hooks-factory-revolving")],
        true
      ),
      after: EXPECTED_IDS[20],
    })
  );

  if (entries.map(({ id }) => id).join("\n") !== EXPECTED_IDS.join("\n")) {
    throw new Error("Internal rotation entry order mismatch");
  }
  if (isCurrentCeremony(rotation)) {
    const current = currentEntries(rotation, artifacts, entries);
    if (isTemplateUpdate(rotation)) return templateUpdateEntries(rotation, current);
    const reused = loadReusedDeployments(rotation);
    const replaceReferences = (value) => {
      if (value?.$ref && reused.has(value.$ref)) return reused.get(value.$ref).address;
      if (Array.isArray(value)) return value.map(replaceReferences);
      if (value && typeof value === "object") return Object.fromEntries(
        Object.entries(value).map(([key, child]) => [key, replaceReferences(child)]));
      return value;
    };
    const selected = current.filter((entry) => !reused.has(entry.output)).map(replaceReferences);
    return selected.map((entry, index) => ({ ...entry, after: index ? [selected[index - 1].id] : [] }));
  }
  return entries;
}

function prepareStorage(bytecode, readerRuntime) {
  const initCode = Buffer.from(bytecode.slice(2), "hex");
  const initCodeHash = keccak256(bytecode);
  if (initCode.length <= 24575) {
    return { primary: `0x00${initCode.toString("hex")}`, initCodeHash };
  }
  const reader = Buffer.from(readerRuntime.slice(2), "hex");
  const firstLength = 24576 - reader.length - 24;
  const secondLength = initCode.length - firstLength;
  if (reader.length === 0 || firstLength <= 0 || secondLength > 24575) {
    throw new Error("Init code exceeds the split-storage capacity");
  }
  const footer = Buffer.alloc(24);
  footer.writeUInt16BE(firstLength, 20);
  footer.writeUInt16BE(secondLength, 22);
  return {
    primary: `0x${Buffer.concat([
      reader,
      initCode.subarray(0, firstLength),
      footer,
    ]).toString("hex")}`,
    secondary: `0x00${initCode.subarray(firstLength).toString("hex")}`,
    initCodeHash,
  };
}

function currentEntries(rotation, artifacts, entries) {
  const readerRuntime = artifacts.splitReader.artifact.deployedBytecode.object;
  const current = entries.flatMap((entry) => {
    if (
      entry.artifactName !==
      "script/common/DeployScriptBase.sol:InitCodeStorage"
    ) {
      return [entry];
    }
    const images = prepareStorage(
      entry.constructorArgs.decoded[0],
      readerRuntime
    );
    const primary = {
      ...entry,
      artifactName: images.secondary ? LINKED_STORAGE : PREPARED_STORAGE,
      constructorArgs: { decoded: [images.primary] },
      predicate: {
        type: images.secondary ? "splitCodeHash" : "codeHash",
        target: ref(entry.output),
        expect: keccak256(images.primary),
        initCodeHash: images.initCodeHash,
      },
    };
    if (!images.secondary) return [primary];
    const secondaryOutput = `${entry.output}-secondary`;
    primary.constructorArgs.decoded.push(ref(secondaryOutput));
    primary.predicate.secondary = ref(secondaryOutput);
    primary.predicate.secondaryCodeHash = keccak256(images.secondary);
    return [
      deploy(rotation, {
        id: `${entry.id}-secondary`,
        artifactName: PREPARED_STORAGE,
        args: [images.secondary],
        output: secondaryOutput,
        description: `Deploy the secondary chunk for ${entry.output}.`,
        predicate: {
          type: "codeHash",
          target: ref(secondaryOutput),
          expect: keccak256(images.secondary),
        },
      }),
      primary,
    ];
  });
  current.splice(
    1,
    0,
    deploy(rotation, {
      id: `deploy-${ACCESS_LIST_FACTORY.output}`,
      artifactName: ACCESS_LIST_FACTORY.artifactName,
      args: [],
      output: ACCESS_LIST_FACTORY.output,
      description: `Deploy the ${rotation.release} ${ACCESS_LIST_FACTORY.contract}.`,
      predicate: {
        type: "codeHash",
        target: ref(ACCESS_LIST_FACTORY.output),
        expect: keccak256(
          artifacts[ACCESS_LIST_FACTORY.contract].artifact.deployedBytecode
            .object
        ),
      },
    })
  );
  for (const entry of current) {
    if (!entry.functionSignature?.startsWith("addHooksTemplate(")) continue;
    const artifact = Object.values(artifacts).find(
      ({ contract }) => contract === entry.args[1]
    );
    const initCodeHash = keccak256(artifact.bytecode);
    entry.functionSignature =
      "addHooksTemplate(address,string,address,address,uint80,uint16,bytes32)";
    entry.args.push(initCodeHash);
    entry.predicate = callEq(
      entry.to,
      "getHooksTemplateInitCodeHash(address) view returns (bytes32)",
      [entry.args[0]],
      initCodeHash
    );
  }
  if (rotation.kycRoleProvider) {
    const { administrator, runtimeCodeHash } = rotation.kycRoleProvider;
    assertEqual(keccak256(artifacts.kycRoleProvider.artifact.deployedBytecode.object), runtimeCodeHash,
      "Pinned KYC runtime");
    current.splice(current.findIndex((entry) => entry.kind === "call"), 0, deploy(rotation, {
      id: `deploy-${KYC_ROLE_PROVIDER.output}`,
      artifactName: KYC_ROLE_PROVIDER.artifactName,
      args: [administrator],
      output: KYC_ROLE_PROVIDER.output,
      description: `Deploy the shared KYC role provider with administrator ${administrator}.`,
      predicate: { type: "codeHash", target: ref(KYC_ROLE_PROVIDER.output), expect: runtimeCodeHash },
    }));
  }
  if (rotation.kycV2) {
    const deployments = kycV2Deployments(rotation.kycV2).map((spec) =>
      deploy(rotation, { ...spec, id: `deploy-${spec.output}` }));
    current.splice(current.findIndex((entry) => entry.kind === "call"), 0, ...deployments);
  }
  if (rotation.approveWrapperForNukeProtection) {
    for (const marketType of ["standard", "revolving"]) {
      const factory = ref(`hooks-factory-${marketType}`);
      const wrapper = ref("wildcat-4626-wrapper-factory");
      current.push(call(rotation, {
        id: `approve-${marketType}-wrapper-factory`,
        to: factory,
        signature: "setNukeProtectionFactoryApproval(address,bool)",
        args: [wrapper, true],
        description: `Approve the wrapper factory to protect wrappers on new ${marketType} markets.`,
        predicate: callEq(factory, "isApprovedNukeProtectionFactory(address) view returns (bool)", [wrapper], true),
        after: current.at(-1).id,
      }));
    }
  }
  return current.map((entry, index) => ({
    ...entry,
    after: index === 0 ? [] : [current[index - 1].id],
  }));
}

function logicalCall(transaction) {
  return (
    transaction.forwardedCall || {
      target: transaction.to,
      functionSignature: transaction.functionSignature,
      args: transaction.args,
    }
  );
}

function templateUpdateEntries(rotation, entries) {
  const current = entries.filter((entry) =>
    /^deploy-(open|fixed|periodic)-term-hooks-init-code-storage$/.test(entry.id) ||
    entry.functionSignature?.startsWith("addHooksTemplate(")
  );
  for (const entry of current.filter(({ kind }) => kind === "call")) {
    const marketType = entry.id.startsWith("add-standard-") ? "standard" : "revolving";
    const factory = existingBindings(rotation)[`${marketType}HooksFactory`];
    entry.to = factory;
    entry.envelope.to = factory;
    entry.predicate.target = factory;
    entry.description = `Add ${rotation.release} ${entry.args[1]} to the existing ${marketType} factory.`;
  }
  for (const marketType of ["standard", "revolving"]) {
    const factory = existingBindings(rotation)[`${marketType}HooksFactory`];
    for (const [index, [name, address]] of Object.entries(rotation.previousTemplates).entries()) {
      const term = ["open-term", "fixed-term", "periodic-term"][index];
      const fees = rotation.templateFees;
      current.push(call(rotation, {
        id: `disable-${marketType}-${term}-template`,
        to: factory,
        signature: "disableHooksTemplate(address)",
        args: [address],
        description: `Disable the ${rotation.baseRelease} ${name} template on the ${marketType} factory after registering all updated templates. Existing hook instances remain usable.`,
        predicate: callEq(factory,
          "getHooksTemplateDetails(address) view returns ((address,uint80,uint16,bool,bool,uint24,address,string))",
          [address], [fees.originationFeeAsset, fees.originationFeeAmount,
            fees.protocolFeeBips, true, false, index, fees.feeRecipient, name]),
      }));
    }
  }
  return current.map((entry, index) => ({
    ...entry, after: index ? [current[index - 1].id] : [],
  }));
}

function assertEqual(actual, expected, context) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${context} mismatch`);
  }
}

function assertRotationPlan(plan, rotation, artifacts) {
  if (isTemplateUpdate(rotation)) assertTemplateBaseline(rotation, artifacts);
  assertReusedArtifacts(rotation, artifacts);
  const generic = validatePlan(plan);
  if (!generic.ok) {
    throw new Error(
      `Invalid plan:\n${generic.errors.map((error) => `- ${error}`).join("\n")}`
    );
  }
  if (
    plan.release !== rotation.release ||
    plan.network !== rotation.network ||
    plan.chainId !== rotation.chainId ||
    plan.foundryProfile !== "deploy" ||
    plan.expectedExecutor !== rotation.expectedExecutor
  ) {
    throw new Error("Plan identity differs from the rotation config");
  }
  const expectedEntries = buildEntries(rotation, artifacts);
  assertEqual(
    plan.transactions.map(({ id }) => id),
    expectedEntries.map(({ id }) => id),
    "Activation transaction order"
  );
  if (
    plan.transactions.some((transaction) =>
      [
        ARTIFACTS.identityRegistry.artifactName,
        ...(!isCurrentCeremony(rotation)
          ? [ARTIFACTS.accessListFactory.artifactName]
          : []),
      ].includes(transaction.artifactName)
    )
  ) {
    throw new Error(
      "Rotation must reuse the identity registry and access-list factory"
    );
  }

  for (let index = 0; index < plan.transactions.length; index += 1) {
    const transaction = plan.transactions[index];
    const expected = expectedEntries[index];
    assertEqual(transaction.kind, expected.kind, `${transaction.id} kind`);
    assertEqual(
      transaction.description,
      expected.description,
      `${transaction.id} description`
    );
    assertEqual(
      transaction.predicate,
      expected.predicate,
      `${transaction.id} predicate`
    );
    if (transaction.kind === "deploy") {
      assertEqual(
        transaction.artifactName,
        expected.artifactName,
        `${transaction.id} artifact`
      );
      assertEqual(
        transaction.output,
        expected.output,
        `${transaction.id} output`
      );
      assertEqual(
        transaction.constructorArgs.decoded,
        expected.constructorArgs.decoded,
        `${transaction.id} constructor arguments`
      );
    } else {
      const call = logicalCall(transaction);
      assertEqual(call.target, expected.to, `${transaction.id} logical target`);
      assertEqual(
        call.functionSignature,
        expected.functionSignature,
        `${transaction.id} logical function`
      );
      assertEqual(
        call.args,
        expected.args,
        `${transaction.id} logical arguments`
      );

      const mustForward = [
        "registerControllerFactory(address)",
        "addHooksTemplate(address,string,address,address,uint80,uint16)",
        "addHooksTemplate(address,string,address,address,uint80,uint16,bytes32)",
        "disableHooksTemplate(address)",
        "setNukeProtectionFactoryApproval(address,bool)",
      ].includes(expected.functionSignature);
      if (mustForward) {
        if (
          transaction.functionSignature !==
            AUTHORITY_HELPER_FORWARD_SIGNATURE ||
          transaction.to !== rotation.authority.helper ||
          !transaction.forwardedCall
        ) {
          throw new Error(
            `${transaction.id} is not forwarded through the fixed helper`
          );
        }
      } else if (
        transaction.forwardedCall ||
        transaction.functionSignature !== expected.functionSignature ||
        JSON.stringify(transaction.args) !== JSON.stringify(expected.args) ||
        JSON.stringify(transaction.to) !== JSON.stringify(expected.to)
      ) {
        throw new Error(
          `${transaction.id} differs from its canonical direct call`
        );
      }
    }
  }

  const currentBytecode = new Map(
    Object.values(artifacts)
      .filter(({ artifactName }) => artifactName)
      .map(({ artifactName, bytecode }) => [
        artifactName,
        bytecode.toLowerCase(),
      ])
  );
  for (const transaction of plan.transactions.filter(
    ({ kind }) => kind === "deploy"
  )) {
    if (
      !isCurrentCeremony(rotation) &&
      transaction.artifactName.includes("InitCodeStorage")
    )
      continue;
    if (
      transaction.initCode.toLowerCase() !==
      currentBytecode.get(transaction.artifactName)
    ) {
      throw new Error(
        `${transaction.id} does not use the frozen deploy artifact`
      );
    }
  }
}

function stripMetadata(bytecode) {
  const raw = bytecode.slice(2);
  if (raw.length < 4) return bytecode;
  const metadataBytes = Number.parseInt(raw.slice(-4), 16) + 2;
  const metadataNibbles = metadataBytes * 2;
  return metadataNibbles <= raw.length
    ? `0x${raw.slice(0, raw.length - metadataNibbles)}`
    : bytecode;
}

function writeImpactReport(rotation, artifacts) {
  if (isCurrentCeremony(rotation)) {
    const entries = buildEntries(rotation, artifacts);
    writeJson(
      path.join(
        REPO_ROOT,
        `deployments/sepolia/impact-${rotation.release}.json`
      ),
      {
        schemaVersion: "1.1.0",
        release: rotation.release,
        protocolVersion: rotation.protocolVersion,
        contractSourceCommit: rotation.contractSourceCommit,
        status: "prepared-not-deployed",
        ...(isTemplateUpdate(rotation) ? {
          activationScope: "templates", baseRelease: rotation.baseRelease,
          existing: rotation.existing, disabledTemplates: rotation.previousTemplates,
        } : {}),
        reused: rotation.reused,
        ...(rotation.reusedDeployments ? { reusedDeployments: Array.from(loadReusedDeployments(rotation).values(),
          ({ bytecode, ...record }) => record) } : {}),
        authority: rotation.authority,
        authorityChanges: [],
        retirementTargets: [],
        deployments: entries
          .filter(({ kind }) => kind === "deploy")
          .map((entry) => ({
            id: entry.id,
            artifactName: entry.artifactName,
            output: entry.output,
            predicate: entry.predicate,
          })),
        activationCalls: entries
          .filter(({ kind }) => kind === "call")
          .map(({ id }) => id),
      }
    );
    return;
  }
  const previousPlan = readJson(PREVIOUS_PLAN_PATH);
  const previousById = new Map(
    previousPlan.transactions.map((transaction) => [
      transaction.id,
      transaction,
    ])
  );
  const components = Object.entries(artifacts).map(([component, artifact]) => {
    const previousTransaction = previousById.get(artifact.previousId);
    if (!previousTransaction) {
      throw new Error(`Previous plan omits ${artifact.previousId}`);
    }
    const previousBytecode = artifact.storedInitCode
      ? previousTransaction.constructorArgs.decoded[0]
      : previousTransaction.initCode;
    const exactChanged =
      artifact.bytecode.toLowerCase() !== previousBytecode.toLowerCase();
    const semanticChanged =
      stripMetadata(artifact.bytecode).toLowerCase() !==
      stripMetadata(previousBytecode).toLowerCase();
    return {
      component,
      decision: artifact.decision,
      reason: artifact.reason,
      previousAddress: artifact.previousAddressKey
        ? rotation.superseded[artifact.previousAddressKey]
        : component === "identityRegistry"
        ? rotation.reused.borrowerIdentityRegistry
        : rotation.reused.accessListRoleProviderFactory,
      previousCreationCodeHash: keccak256(previousBytecode),
      replacementCreationCodeHash: keccak256(artifact.bytecode),
      previousCreationCodeBytes: (previousBytecode.length - 2) / 2,
      replacementCreationCodeBytes: (artifact.bytecode.length - 2) / 2,
      exactChanged,
      semanticChanged,
    };
  });
  writeJson(
    path.join(REPO_ROOT, `deployments/sepolia/impact-${rotation.release}.json`),
    {
      schemaVersion: "1.0.0",
      release: rotation.release,
      protocolVersion: rotation.protocolVersion,
      comparedAgainst: "v2-5",
      contractSourceCommit: rotation.contractSourceCommit,
      components,
    }
  );
}

function writeSourcePin(rotation) {
  const currentHead = git("rev-parse", "HEAD");
  const submodules = git("submodule", "status", "--recursive");
  const value = [
    `protocol_version=${rotation.protocolVersion}`,
    `contract_source_commit=${rotation.contractSourceCommit}`,
    `generated_from_head=${currentHead}`,
    "deployment_profile=deploy",
    "solc=0.8.25",
    "evm_version=cancun",
    `optimizer_runs=${isCurrentCeremony(rotation) ? 1 : 44}`,
    ...(isCurrentCeremony(rotation)
      ? [
          `optimizer_steps=${OPTIMIZER_STEPS}`,
          "bytecode_hash=none",
          "cbor_metadata=false",
        ]
      : []),
    "via_ir=true",
    "submodules:",
    submodules,
    "",
  ].join("\n");
  fs.writeFileSync(
    path.join(REPO_ROOT, `deployments/sepolia/source-${rotation.release}.txt`),
    value,
    "utf8"
  );
}

function cleanGeneratedDirectory(directory) {
  fs.mkdirSync(directory, { recursive: true });
  for (const fileName of fs.readdirSync(directory)) {
    if (!/^\d{2}-[a-z0-9-]+\.json$/.test(fileName)) {
      throw new Error(
        `Refusing to replace unexpected generated file: ${fileName}`
      );
    }
    fs.unlinkSync(path.join(directory, fileName));
  }
}

function buildInventoryPendingRecords(rotation, artifacts) {
  const deploymentKey = (name) => `${name}_${rotation.release}`;
  const ref = (output) => ({ $ref: output });
  const common = {
    network: rotation.network,
    chainId: rotation.chainId,
  };
  const initCodeStorage = (name, output, artifact) => ({
    recordType: "initCodeStorage",
    ...common,
    deploymentKey: deploymentKey(name),
    address: ref(output),
    initCodeHash: keccak256(artifact.bytecode),
  });
  const deployment = (name, output, role) => ({
    recordType: "deployment",
    ...(role ? { role } : {}),
    ...common,
    deploymentKey: deploymentKey(name),
    address: ref(output),
  });

  const records = [
    {
      fileName: "01-wildcat-borrower-identity-registry.json",
      value: {
        recordType: "deployment",
        role: "identityRegistry",
        ...common,
        deploymentKey: deploymentKey("WildcatBorrowerIdentityRegistry"),
        address: rotation.reused.borrowerIdentityRegistry,
        reused: true,
      },
    },
    {
      fileName: "02-access-list-role-provider-factory.json",
      value: {
        recordType: "deployment",
        role: "roleProviderFactory",
        providerKind: "ACCESS_LIST",
        ...common,
        deploymentKey: deploymentKey("AccessListRoleProviderFactory"),
        address: rotation.reused.accessListRoleProviderFactory,
        reused: true,
      },
    },
    {
      fileName: "03-wildcat-market-init-code-storage.json",
      value: initCodeStorage(
        "WildcatMarket_initCodeStorage",
        "wildcat-market-init-code-storage",
        artifacts.standardMarket
      ),
    },
    {
      fileName: "04-hooks-factory-standard.json",
      value: {
        recordType: "hooksFactory",
        ...common,
        marketType: "legacy",
        deploymentKey: deploymentKey("HooksFactory"),
        address: ref("hooks-factory-standard"),
        wrapperFactory: ref("wildcat-4626-wrapper-factory"),
        borrowerIdentityRegistry: rotation.reused.borrowerIdentityRegistry,
        initCodeStorage: ref("wildcat-market-init-code-storage"),
        initCodeHash: keccak256(artifacts.standardMarket.bytecode),
        registerEntryId: "register-hooks-factory-standard",
        canonicalIntent: true,
      },
    },
    {
      fileName: "05-wildcat-market-revolving-init-code-storage.json",
      value: initCodeStorage(
        "WildcatMarketRevolving_initCodeStorage",
        "wildcat-market-revolving-init-code-storage",
        artifacts.revolvingMarket
      ),
    },
    {
      fileName: "06-hooks-factory-revolving.json",
      value: {
        recordType: "hooksFactory",
        ...common,
        marketType: "revolving",
        deploymentKey: deploymentKey("HooksFactoryRevolving"),
        address: ref("hooks-factory-revolving"),
        wrapperFactory: ref("wildcat-4626-wrapper-factory"),
        borrowerIdentityRegistry: rotation.reused.borrowerIdentityRegistry,
        initCodeStorage: ref("wildcat-market-revolving-init-code-storage"),
        initCodeHash: keccak256(artifacts.revolvingMarket.bytecode),
        registerEntryId: "register-hooks-factory-revolving",
        canonicalIntent: true,
      },
    },
    {
      fileName: "07-market-lens-core.json",
      value: deployment("MarketLensCore", "market-lens-core", "core"),
    },
    {
      fileName: "08-market-lens-aggregator.json",
      value: deployment(
        "MarketLensAggregator",
        "market-lens-aggregator",
        "aggregator"
      ),
    },
    {
      fileName: "09-market-lens-live.json",
      value: deployment("MarketLensLive", "market-lens-live", "live"),
    },
    {
      fileName: "10-market-lens.json",
      value: deployment("MarketLens", "market-lens", "facade"),
    },
    {
      fileName: "11-wildcat-4626-wrapper-factory.json",
      value: {
        recordType: "wrapperFactory",
        ...common,
        deploymentKey: deploymentKey("Wildcat4626WrapperFactory"),
        address: ref("wildcat-4626-wrapper-factory"),
        v1Factory: rotation.reused.v1WrapperFactory,
        canonicalIntent: true,
      },
    },
    {
      fileName: "12-open-term-hooks-init-code-storage.json",
      value: initCodeStorage(
        "OpenTermHooks_initCodeStorage",
        "open-term-hooks-init-code-storage",
        artifacts.openTermHooks
      ),
    },
    {
      fileName: "13-fixed-term-hooks-init-code-storage.json",
      value: initCodeStorage(
        "FixedTermHooks_initCodeStorage",
        "fixed-term-hooks-init-code-storage",
        artifacts.fixedTermHooks
      ),
    },
    {
      fileName: "14-periodic-term-hooks-init-code-storage.json",
      value: initCodeStorage(
        "PeriodicTermHooks_initCodeStorage",
        "periodic-term-hooks-init-code-storage",
        artifacts.periodicTermHooks
      ),
    },
  ];
  if (isTemplateUpdate(rotation)) {
    return records.filter(({ value }) =>
      Object.keys(rotation.previousTemplates).some((name) =>
        value.deploymentKey === `${name}_initCodeStorage_${rotation.release}`));
  }
  if (!isCurrentCeremony(rotation)) return records;
  records[1].value = {
    ...deployment(
      ACCESS_LIST_FACTORY.contract,
      ACCESS_LIST_FACTORY.output,
      "roleProviderFactory"
    ),
    providerKind: ACCESS_LIST_FACTORY.providerKind,
  };
  for (const [output, reused] of loadReusedDeployments(rotation)) {
    const record = records.find(({ value }) => value.address?.$ref === output);
    if (!record) throw new Error(`Missing pending record for reused ${output}`);
    Object.assign(record.value, { address: reused.address, reused: true, provenance: reused.provenance });
  }
  const storageEntries = buildEntries(rotation, artifacts).filter(
    ({ predicate }) => predicate.type === "splitCodeHash"
  );
  for (const entry of storageEntries) {
    const primary = records.find(
      ({ value }) => value.address?.$ref === entry.output
    ).value;
    primary.secondary = entry.predicate.secondary;
    primary.secondaryCodeHash = entry.predicate.secondaryCodeHash;
    records.push({
      fileName: `${String(records.length + 1).padStart(2, "0")}-${
        entry.output
      }-secondary.json`,
      value: {
        recordType: "deployment",
        role: "initCodeStorageSecondary",
        ...common,
        deploymentKey: `${primary.deploymentKey}_secondary`,
        address: entry.predicate.secondary,
        primary: primary.address,
        runtimeCodeHash: entry.predicate.secondaryCodeHash,
      },
    });
  }
  if (rotation.kycRoleProvider) {
    records.push({
      fileName: `${String(records.length + 1).padStart(2, "0")}-kyc-role-provider.json`,
      value: deployment(KYC_ROLE_PROVIDER.contract, KYC_ROLE_PROVIDER.output, "kycRoleProvider"),
    });
  }
  if (rotation.kycV2) {
    for (const { contract, output, alias } of [KYC_REGISTRY, KYC_FACTORY]) {
      records.push({
        fileName: `${String(records.length + 1).padStart(2, "0")}-${output}.json`,
        value: deployment(contract, output, alias),
      });
    }
  }
  return records;
}

function writeInventoryPending(rotation, artifacts) {
  const directory = path.join(
    REPO_ROOT,
    "deployments/sepolia",
    `inventory-pending-${rotation.release}`
  );
  cleanGeneratedDirectory(directory);
  const records = buildInventoryPendingRecords(rotation, artifacts);
  for (const { fileName, value } of records) {
    writeJson(path.join(directory, fileName), value);
  }
  return { directory, recordCount: records.length };
}

function generateInventoryPending() {
  const rotation = config();
  const artifacts = loadArtifacts(rotation, changedDeploymentSources(rotation));
  const planPath = path.join(
    REPO_ROOT,
    `deployments/sepolia/plan-${rotation.release}.json`
  );
  assertRotationPlan(readJson(planPath), rotation, artifacts);
  const pending = writeInventoryPending(rotation, artifacts);
  console.log(
    `Generated ${
      pending.recordCount
    } release inventory records: ${path.relative(REPO_ROOT, pending.directory)}`
  );
}

function generate() {
  const rotation = config();
  const changedSources = changedDeploymentSources(rotation);
  const buildArgs = isCurrentCeremony(rotation)
    ? ["build", "src", "script/common/PreparedInitCodeStorage.sol"]
    : ["build"];
  execFileSync("forge", buildArgs, {
    cwd: REPO_ROOT,
    env: { ...process.env, FOUNDRY_PROFILE: "deploy" },
    stdio: "inherit",
  });
  const artifacts = loadArtifacts(rotation, changedSources);
  const entries = buildEntries(rotation, artifacts);
  const entriesName = `plan-entries-${rotation.release}`;
  const entriesDirectory = path.join(
    REPO_ROOT,
    "deployments/sepolia",
    entriesName
  );
  cleanGeneratedDirectory(entriesDirectory);
  entries.forEach((entry, index) => {
    writeJson(
      path.join(
        entriesDirectory,
        `${String(index + 1).padStart(2, "0")}-${entry.id}.json`
      ),
      entry
    );
  });

  execFileSync(
    process.execPath,
    [
      "scripts/plan.js",
      "assemble",
      "--network",
      rotation.network,
      "--release",
      rotation.release,
      "--entries",
      entriesName,
    ],
    {
      cwd: REPO_ROOT,
      env: { ...process.env, FOUNDRY_PROFILE: "deploy" },
      stdio: "inherit",
    }
  );
  const planPath = path.join(
    REPO_ROOT,
    `deployments/sepolia/plan-${rotation.release}.json`
  );
  const plan = readJson(planPath);
  assertRotationPlan(plan, rotation, artifacts);
  writeInventoryPending(rotation, artifacts);
  writeImpactReport(rotation, artifacts);
  writeSourcePin(rotation);

  const packagePath = path.join(
    REPO_ROOT,
    `deployments/sepolia/ceremony-${rotation.release}-eoa.json`
  );
  const packageOutput = execFileSync(
    process.execPath,
    [
      "scripts/plan.js",
      "ceremony-package",
      "--plan",
      planPath,
      "--mode",
      "eoa",
      "--out",
      packagePath,
    ],
    { cwd: REPO_ROOT, encoding: "utf8" }
  );
  process.stdout.write(packageOutput);
  fs.writeFileSync(
    packagePath.replace(/\.json$/, ".digest.txt"),
    isCurrentCeremony(rotation)
      ? packageOutput
          .split("\n")
          .filter((line) => !line.startsWith("Ceremony package written:"))
          .join("\n")
      : packageOutput,
    "utf8"
  );
  console.log(
    `Sepolia v${rotation.protocolVersion} activation generated: ${
      entries.filter(({ kind }) => kind === "deploy").length
    } deploys, ${entries.filter(({ kind }) => kind === "call").length} calls, 0 authority changes, 0 factory retirements`
  );
}

function validate() {
  const rotation = config();
  const artifacts = loadArtifacts(rotation, changedDeploymentSources(rotation));
  const planPath = path.join(
    REPO_ROOT,
    `deployments/sepolia/plan-${rotation.release}.json`
  );
  assertRotationPlan(readJson(planPath), rotation, artifacts);
  console.log(
    `Sepolia v${
      rotation.protocolVersion
    } factory-replacement plan valid with fixed authority: ${path.relative(
      REPO_ROOT,
      planPath
    )}`
  );
}

function buildRehearsalPlan(plan) {
  const rehearsal = JSON.parse(JSON.stringify(plan));
  rehearsal.network = "anvil";
  rehearsal.chainId = ANVIL_CHAIN_ID;
  rehearsal.release = `${plan.release}${REHEARSAL_SUFFIX}`;
  for (const transaction of rehearsal.transactions) {
    transaction.envelope.chainId = ANVIL_CHAIN_ID;
  }
  return rehearsal;
}

function assertRehearsalPlan(plan, canonicalPlan) {
  const generic = validatePlan(plan);
  if (!generic.ok) {
    throw new Error(
      `Invalid rehearsal plan:\n${generic.errors
        .map((error) => `- ${error}`)
        .join("\n")}`
    );
  }
  assertEqual(
    plan,
    buildRehearsalPlan(canonicalPlan),
    "Anvil rehearsal transform"
  );
}

function generateRehearsal(args) {
  const rotation = config();
  const artifacts = loadArtifacts(rotation, changedDeploymentSources(rotation));
  const canonicalPlanPath = path.join(
    REPO_ROOT,
    `deployments/sepolia/plan-${rotation.release}.json`
  );
  const canonicalPlan = readJson(canonicalPlanPath);
  assertRotationPlan(canonicalPlan, rotation, artifacts);

  const rehearsalRelease = `${rotation.release}${REHEARSAL_SUFFIX}`;
  const planPath = resolveOutputPath(
    args.plan,
    `deployments/anvil/plan-${rehearsalRelease}.json`
  );
  const packagePath = resolveOutputPath(
    args.package,
    `deployments/anvil/ceremony-${rehearsalRelease}-eoa.json`
  );
  const plan = buildRehearsalPlan(canonicalPlan);
  assertRehearsalPlan(plan, canonicalPlan);
  writeJson(planPath, plan);

  const packageOutput = execFileSync(
    process.execPath,
    [
      "scripts/plan.js",
      "ceremony-package",
      "--plan",
      planPath,
      "--mode",
      "eoa",
      "--out",
      packagePath,
    ],
    { cwd: REPO_ROOT, encoding: "utf8" }
  );
  process.stdout.write(packageOutput);
  fs.writeFileSync(
    packagePath.replace(/\.json$/, ".digest.txt"),
    packageOutput,
    "utf8"
  );
  console.log(
    `Anvil rehearsal twin generated from ${path.relative(
      REPO_ROOT,
      canonicalPlanPath
    )}; only network, chain ID, release label, and envelope chain IDs differ`
  );
}

function sameAddress(actual, expected, context) {
  if (getAddress(actual) !== getAddress(expected)) {
    throw new Error(`${context}: expected ${expected}, got ${actual}`);
  }
}

function resolveOutputPath(value, fallback) {
  if (
    value !== undefined &&
    (typeof value !== "string" || value.length === 0)
  ) {
    throw new Error("Output path must be a non-empty string");
  }
  return path.resolve(REPO_ROOT, value || fallback);
}

async function authoritySnapshot(provider, rotation) {
  const arch = new Contract(
    rotation.authority.archController,
    [
      "function owner() view returns (address)",
      "function sphereXEngine() view returns (address)",
      "function sphereXAdmin() view returns (address)",
      "function sphereXOperator() view returns (address)",
      "function pendingSphereXAdmin() view returns (address)",
    ],
    provider
  );
  const helper = new Contract(
    rotation.authority.helper,
    [
      "function version() view returns (string)",
      "function archController() view returns (address)",
      "function authorizedAccounts(address) view returns (bool)",
      "function getAuthorizedAccounts() view returns (address[])",
    ],
    provider
  );

  const [
    owner,
    helperVersion,
    helperArchController,
    authorizedAccounts,
    executorAuthorized,
    sphereXEngine,
    sphereXAdmin,
    sphereXOperator,
    pendingSphereXAdmin,
  ] = await Promise.all([
    arch.owner(),
    helper.version(),
    helper.archController(),
    helper.getAuthorizedAccounts(),
    helper.authorizedAccounts(rotation.expectedExecutor),
    arch.sphereXEngine(),
    arch.sphereXAdmin(),
    arch.sphereXOperator(),
    arch.pendingSphereXAdmin(),
  ]);

  sameAddress(owner, rotation.authority.helper, "ArchController owner");
  if (helperVersion !== "2") {
    throw new Error(`Authority helper version is ${helperVersion}, expected 2`);
  }
  sameAddress(
    helperArchController,
    rotation.authority.archController,
    "Authority helper ArchController"
  );
  if (!executorAuthorized) {
    throw new Error(
      "Expected executor is not authorized by the existing helper"
    );
  }
  sameAddress(
    pendingSphereXAdmin,
    ZERO_ADDRESS,
    "Pending ArchController SphereX admin"
  );
  if ((await provider.getCode(sphereXEngine)) === "0x") {
    throw new Error(`SphereX engine has no code at ${sphereXEngine}`);
  }

  const engine = new Contract(
    sphereXEngine,
    [
      "function defaultAdmin() view returns (address)",
      "function pendingDefaultAdmin() view returns (address,uint48)",
    ],
    provider
  );
  const [engineDefaultAdmin, pendingDefaultAdmin] = await Promise.all([
    engine.defaultAdmin(),
    engine.pendingDefaultAdmin(),
  ]);
  sameAddress(
    pendingDefaultAdmin[0],
    ZERO_ADDRESS,
    "Pending SphereX engine default admin"
  );
  if (Number(pendingDefaultAdmin[1]) !== 0) {
    throw new Error(
      `Pending SphereX engine admin schedule is ${pendingDefaultAdmin[1]}, expected 0`
    );
  }

  return {
    policy: rotation.authorityPolicy,
    archController: rotation.authority.archController,
    owner: getAddress(owner),
    helper: rotation.authority.helper,
    helperVersion,
    helperArchController: getAddress(helperArchController),
    authorizedAccounts: Array.from(authorizedAccounts, getAddress),
    expectedExecutor: rotation.expectedExecutor,
    executorAuthorized: true,
    sphereXEngine: getAddress(sphereXEngine),
    sphereXAdmin: getAddress(sphereXAdmin),
    sphereXOperator: getAddress(sphereXOperator),
    pendingSphereXAdmin: getAddress(pendingSphereXAdmin),
    engineDefaultAdmin: getAddress(engineDefaultAdmin),
    pendingEngineDefaultAdmin: getAddress(pendingDefaultAdmin[0]),
    pendingEngineDefaultAdminAt: Number(pendingDefaultAdmin[1]),
  };
}

async function preflight(args) {
  const rotation = config();
  const artifacts = loadArtifacts(rotation, changedDeploymentSources(rotation));
  if (isTemplateUpdate(rotation)) assertTemplateBaseline(rotation, artifacts);
  const reusedDeployments = assertReusedArtifacts(rotation, artifacts);
  const rehearsal = args.rehearsal === true;
  if (args.rehearsal !== undefined && !rehearsal) {
    throw new Error("--rehearsal does not take a value");
  }
  const executionNetwork = rehearsal ? "anvil" : rotation.network;
  const executionChainId = rehearsal ? ANVIL_CHAIN_ID : rotation.chainId;
  const executionRelease = rehearsal
    ? `${rotation.release}${REHEARSAL_SUFFIX}`
    : rotation.release;
  const rpcUrl = args["rpc-url"] || process.env.RPC_URL || DEFAULT_RPC_URL;
  const provider = new JsonRpcProvider(rpcUrl, executionChainId);
  const network = await provider.getNetwork();
  if (Number(network.chainId) !== executionChainId) {
    throw new Error(
      `RPC chain ID is ${network.chainId}, expected ${executionChainId}`
    );
  }
  const block = await provider.getBlock("latest");
  if (!block) throw new Error("Could not read the latest Sepolia block");

  const arch = new Contract(
    rotation.authority.archController,
    [
      "function owner() view returns (address)",
      "function isRegisteredControllerFactory(address) view returns (bool)",
      "function isRegisteredController(address) view returns (bool)",
    ],
    provider
  );
  const fixedAuthority = await authoritySnapshot(provider, rotation);

  const codeTargets = {
    ...rotation.authority,
    ...rotation.reused,
    ...existingBindings(rotation),
  };
  for (const [label, address] of Object.entries(codeTargets)) {
    if ((await provider.getCode(address)) === "0x") {
      throw new Error(`${label} has no code at ${address}`);
    }
  }
  for (const [output, record] of reusedDeployments) {
    assertEqual(keccak256(await provider.getCode(record.address)), record.runtimeCodeHash,
      `${output} deployed runtime differs from its pinned receipt-backed source`);
  }

  const factoryAbi = [
    "function archController() view returns (address)",
    "function sanctionsSentinel() view returns (address)",
    "function wrapperFactory() view returns (address)",
    "function borrowerIdentityRegistry() view returns (address)",
    "function getHooksTemplates() view returns (address[])",
    "function getHooksTemplateDetails(address) view returns ((address,uint80,uint16,bool,bool,uint24,address,string))",
    "function getHooksTemplateInitCodeHash(address) view returns (bytes32)",
    "function marketInitCodeHash() view returns (uint256)",
    "function marketInitCodeStorage() view returns (address)",
  ];
  const factories = [
    ["standard", existingBindings(rotation).standardHooksFactory],
    ["revolving", existingBindings(rotation).revolvingHooksFactory],
  ];
  const factoryState = [];
  for (const [marketType, address] of factories) {
    if (!(await arch.isRegisteredControllerFactory(address))) {
      throw new Error(
        `${marketType} predecessor is not a registered controller factory`
      );
    }
    if (!(await arch.isRegisteredController(address))) {
      throw new Error(
        `${marketType} predecessor is not a registered controller`
      );
    }
    const factory = new Contract(address, factoryAbi, provider);
    sameAddress(
      await factory.archController(),
      rotation.authority.archController,
      `${marketType} factory ArchController`
    );
    sameAddress(
      await factory.sanctionsSentinel(),
      rotation.authority.sanctionsSentinel,
      `${marketType} factory sanctions sentinel`
    );
    sameAddress(
      await factory.wrapperFactory(),
      existingBindings(rotation).wrapperFactory,
      `${marketType} factory wrapper factory`
    );
    sameAddress(
      await factory.borrowerIdentityRegistry(),
      rotation.reused.borrowerIdentityRegistry,
      `${marketType} factory identity registry`
    );
    const templates = await factory.getHooksTemplates();
    if (isTemplateUpdate(rotation)) {
      assertEqual(Array.from(templates, getAddress), Object.values(rotation.previousTemplates), `${marketType} baseline templates`);
      const oldPlan = baselineJson(rotation, `plan-${rotation.baseRelease}.json`);
      const marketEntry = oldPlan.transactions.find(({ output }) => output ===
        `wildcat-market${marketType === "revolving" ? "-revolving" : ""}-init-code-storage`);
      assertEqual((await factory.marketInitCodeHash()).toString(),
        BigInt(marketEntry.predicate.initCodeHash).toString(), `${marketType} market commitment`);
      sameAddress(await factory.marketInitCodeStorage(),
        rotation.reused[`${marketType}MarketInitCodeStorage`], `${marketType} existing market store`);
      for (const [index, template] of templates.entries()) {
        const oldEntry = oldPlan.transactions.find(({ output }) => output ===
          `${["open-term", "fixed-term", "periodic-term"][index]}-hooks-init-code-storage`);
        assertEqual(await factory.getHooksTemplateInitCodeHash(template), oldEntry.predicate.initCodeHash,
          `${marketType} baseline template commitment`);
      }
    }
    const templateSource = rotation.reusedDeployments?.find((entry) =>
      entry.output === "open-term-hooks-init-code-storage");
    const baselineTemplates = templateSource
      ? baselineJson(rotation, path.basename(templateSource.handoff)) : null;
    if (baselineTemplates) {
      assertEqual(Array.from(templates, getAddress), [
        ...baselineTemplates.templates.map((entry) => entry.previousAddress),
        ...baselineTemplates.templates.map((entry) => entry.address),
      ], `${marketType} predecessor template history`);
    } else if (templates.length !== 3) {
      throw new Error(
        `${marketType} predecessor has ${templates.length} templates`
      );
    }
    const templateState = [];
    for (const template of templates) {
      const details = await factory.getHooksTemplateDetails(template);
      sameAddress(
        details[0],
        rotation.templateFees.originationFeeAsset,
        `${marketType} ${template} origination-fee asset`
      );
      sameAddress(
        details[6],
        rotation.templateFees.feeRecipient,
        `${marketType} ${template} fee recipient`
      );
      if (
        Number(details[1]) !== rotation.templateFees.originationFeeAmount ||
        Number(details[2]) !== rotation.templateFees.protocolFeeBips ||
        details[3] !== true ||
        details[4] !== (baselineTemplates ? baselineTemplates.templates.some((entry) =>
          entry.address.toLowerCase() === template.toLowerCase()) : true)
      ) {
        throw new Error(
          `${marketType} ${template} fee or enabled state differs`
        );
      }
      templateState.push({
        address: getAddress(template),
        name: details[7],
        feeRecipient: getAddress(details[6]),
        protocolFeeBips: Number(details[2]),
        enabled: details[4],
      });
      const reused = Array.from(reusedDeployments.values()).find((entry) => entry.address === getAddress(template));
      if (reused?.initCodeHash) assertEqual(await factory.getHooksTemplateInitCodeHash(template),
        reused.initCodeHash, `${marketType} reused template commitment`);
    }
    factoryState.push({
      marketType,
      address,
      controllerFactoryRegistered: true,
      controllerRegistered: true,
      templates: templateState,
    });
  }

  const wrapper = new Contract(
    existingBindings(rotation).wrapperFactory,
    [
      "function archController() view returns (address)",
      "function v1Factory() view returns (address)",
    ],
    provider
  );
  sameAddress(
    await wrapper.archController(),
    rotation.authority.archController,
    "Predecessor wrapper ArchController"
  );
  sameAddress(
    await wrapper.v1Factory(),
    rotation.reused.v1WrapperFactory,
    "Predecessor v1 wrapper factory"
  );

  execFileSync(
    process.execPath,
    ["scripts/check-eip1153.js", "--rpc-url", rpcUrl, "--quiet"],
    { cwd: REPO_ROOT, stdio: "inherit" }
  );
  const report = {
    schemaVersion: "1.0.0",
    release: executionRelease,
    protocolVersion: rotation.protocolVersion,
    network: executionNetwork,
    chainId: executionChainId,
    targetRelease: rotation.release,
    targetNetwork: rotation.network,
    targetChainId: rotation.chainId,
    rehearsal,
    checkedAt: new Date(Number(block.timestamp) * 1000).toISOString(),
    blockNumber: block.number,
    blockHash: block.hash,
    status: "green",
    activationScope: rotation.activationScope || "factories",
    authority: fixedAuthority,
    executor: {
      nonce: await provider.getTransactionCount(
        rotation.expectedExecutor,
        "pending"
      ),
      balanceWei: (
        await provider.getBalance(rotation.expectedExecutor)
      ).toString(),
    },
    factories: factoryState,
    ...(reusedDeployments.size ? { reusedDeployments: Array.from(reusedDeployments.values(),
      ({ bytecode, ...record }) => record) } : {}),
    authorityPolicy: rotation.authorityPolicy,
    noAuthorityRotation: true,
  };
  const outputPath = resolveOutputPath(
    args.out,
    `deployments/${executionNetwork}/preflight-${executionRelease}.json`
  );
  writeJson(outputPath, report);
  console.log(
    `${
      rehearsal ? "Anvil rehearsal" : "Sepolia"
    } factory-replacement preflight GREEN at block ${
      block.number
    }: ${path.relative(REPO_ROOT, outputPath)}`
  );
}

function requiredPathArg(args, name) {
  const value = args[name];
  if (typeof value !== "string" || value.length === 0) {
    throw new Error(`Missing --${name} <path>`);
  }
  return path.resolve(REPO_ROOT, value);
}

function deploymentOutputs(plan, runState) {
  const outputs = new Map();
  for (const transaction of plan.transactions) {
    const entry = runState[transaction.id];
    if (!entry || entry.status !== "verified") {
      throw new Error(`Run-state entry ${transaction.id} is not verified`);
    }
    if (transaction.kind !== "deploy") continue;
    if (!entry.resolvedAddress) {
      throw new Error(`Run-state deployment ${transaction.id} has no address`);
    }
    outputs.set(transaction.output, getAddress(entry.resolvedAddress));
  }
  return outputs;
}

function outputAddress(outputs, name) {
  const value = outputs.get(name);
  if (!value) throw new Error(`Missing deployment output ${name}`);
  return value;
}

async function verifyReplacementFactory({
  provider,
  arch,
  rotation,
  artifacts,
  outputs,
  marketType,
}) {
  const factoryAddress = outputAddress(outputs, `hooks-factory-${marketType}`);
  const wrapperFactory = outputAddress(outputs, "wildcat-4626-wrapper-factory");
  const marketStore = outputAddress(
    outputs,
    marketType === "standard"
      ? "wildcat-market-init-code-storage"
      : "wildcat-market-revolving-init-code-storage"
  );
  const marketHash = keccak256(
    marketType === "standard"
      ? artifacts.standardMarket.bytecode
      : artifacts.revolvingMarket.bytecode
  );
  const templateSpecs = [
    ["open-term-hooks-init-code-storage", "OpenTermHooks"],
    ["fixed-term-hooks-init-code-storage", "FixedTermHooks"],
    ["periodic-term-hooks-init-code-storage", "PeriodicTermHooks"],
  ];
  const factory = new Contract(
    factoryAddress,
    [
      "function archController() view returns (address)",
      "function sanctionsSentinel() view returns (address)",
      "function wrapperFactory() view returns (address)",
      "function borrowerIdentityRegistry() view returns (address)",
      "function marketInitCodeStorage() view returns (address)",
      "function marketInitCodeHash() view returns (uint256)",
      "function isApprovedNukeProtectionFactory(address) view returns (bool)",
      "function getHooksTemplateInitCodeHash(address) view returns (bytes32)",
      "function getHooksTemplates() view returns (address[])",
      "function getHooksTemplateDetails(address) view returns ((address,uint80,uint16,bool,bool,uint24,address,string))",
    ],
    provider
  );

  if (!(await arch.isRegisteredControllerFactory(factoryAddress))) {
    throw new Error(`${marketType} replacement is not a controller factory`);
  }
  if (!(await arch.isRegisteredController(factoryAddress))) {
    throw new Error(`${marketType} replacement is not a controller`);
  }
  sameAddress(
    await factory.archController(),
    rotation.authority.archController,
    `${marketType} replacement ArchController`
  );
  sameAddress(
    await factory.sanctionsSentinel(),
    rotation.authority.sanctionsSentinel,
    `${marketType} replacement sanctions sentinel`
  );
  sameAddress(
    await factory.wrapperFactory(),
    wrapperFactory,
    `${marketType} replacement wrapper factory`
  );
  if (rotation.approveWrapperForNukeProtection) {
    assertEqual(await factory.isApprovedNukeProtectionFactory(wrapperFactory), true,
      `${marketType} wrapper factory approval`);
  }
  sameAddress(
    await factory.borrowerIdentityRegistry(),
    rotation.reused.borrowerIdentityRegistry,
    `${marketType} replacement identity registry`
  );
  sameAddress(
    await factory.marketInitCodeStorage(),
    marketStore,
    `${marketType} replacement market store`
  );
  if ((await factory.marketInitCodeHash()) !== BigInt(marketHash)) {
    throw new Error(`${marketType} replacement market init-code hash differs`);
  }

  const templates = Array.from(await factory.getHooksTemplates(), getAddress);
  const previousTemplates = isTemplateUpdate(rotation) ? Object.values(rotation.previousTemplates) : [];
  const expectedTemplates = templateSpecs.map(([name]) =>
    outputAddress(outputs, name)
  );
  assertEqual(
    templates,
    [...previousTemplates, ...expectedTemplates],
    `${marketType} replacement templates`
  );
  const verifiedTemplates = [];
  for (let index = 0; index < templateSpecs.length; index += 1) {
    const [output, expectedName] = templateSpecs[index];
    const address = outputAddress(outputs, output);
    const details = await factory.getHooksTemplateDetails(address);
    sameAddress(
      details[0],
      rotation.templateFees.originationFeeAsset,
      `${marketType} ${expectedName} origination-fee asset`
    );
    sameAddress(
      details[6],
      rotation.templateFees.feeRecipient,
      `${marketType} ${expectedName} fee recipient`
    );
    if (
      Number(details[1]) !== rotation.templateFees.originationFeeAmount ||
      Number(details[2]) !== rotation.templateFees.protocolFeeBips ||
      details[3] !== true ||
      details[4] !== true ||
      Number(details[5]) !== index + previousTemplates.length ||
      details[7] !== expectedName
    ) {
      throw new Error(`${marketType} ${expectedName} template state differs`);
    }
    const commitment = {};
    if (isCurrentCeremony(rotation)) {
      const artifact = Object.values(artifacts).find(
        ({ contract }) => contract === expectedName
      );
      const initCodeHash = keccak256(artifact.bytecode);
      assertEqual(
        (await factory.getHooksTemplateInitCodeHash(address)).toLowerCase(),
        initCodeHash,
        `${marketType} ${expectedName} init-code commitment`
      );
      commitment.initCodeHash = initCodeHash;
    }
    verifiedTemplates.push({ address, name: expectedName, ...commitment });
  }

  return {
    marketType,
    address: factoryAddress,
    controllerFactoryRegistered: true,
    controllerRegistered: true,
    wrapperFactory,
    ...(rotation.approveWrapperForNukeProtection ? { wrapperFactoryApproved: true } : {}),
    marketInitCodeStorage: marketStore,
    marketInitCodeHash: marketHash,
    borrowerIdentityRegistry: rotation.reused.borrowerIdentityRegistry,
    templates: verifiedTemplates,
  };
}

async function verifyActivation(args) {
  const rotation = config();
  const artifacts = loadArtifacts(rotation, changedDeploymentSources(rotation));
  const canonicalPlanPath = path.join(
    REPO_ROOT,
    `deployments/sepolia/plan-${rotation.release}.json`
  );
  const canonicalPlan = readJson(canonicalPlanPath);
  assertRotationPlan(canonicalPlan, rotation, artifacts);
  const rehearsal = args.rehearsal === true;
  if (args.rehearsal !== undefined && !rehearsal) {
    throw new Error("--rehearsal does not take a value");
  }
  const executionNetwork = rehearsal ? "anvil" : rotation.network;
  const executionChainId = rehearsal ? ANVIL_CHAIN_ID : rotation.chainId;
  const executionRelease = rehearsal
    ? `${rotation.release}${REHEARSAL_SUFFIX}`
    : rotation.release;
  const planPath = rehearsal
    ? resolveOutputPath(
        args.plan,
        `deployments/anvil/plan-${executionRelease}.json`
      )
    : canonicalPlanPath;
  const plan = readJson(planPath);
  if (rehearsal) {
    assertRehearsalPlan(plan, canonicalPlan);
  } else {
    assertEqual(plan, canonicalPlan, "Live activation plan");
  }

  const runStatePath = requiredPathArg(args, "run-state");
  const preflightPath = resolveOutputPath(
    args.preflight,
    `deployments/${executionNetwork}/preflight-${executionRelease}.json`
  );
  if (!fs.existsSync(runStatePath)) {
    throw new Error(`Run state not found: ${runStatePath}`);
  }
  if (!fs.existsSync(preflightPath)) {
    throw new Error(`Preflight not found: ${preflightPath}`);
  }
  const runState = readJson(runStatePath);
  const preflightReport = readJson(preflightPath);
  if (
    preflightReport.release !== executionRelease ||
    preflightReport.network !== executionNetwork ||
    preflightReport.chainId !== executionChainId ||
    preflightReport.targetRelease !== rotation.release ||
    preflightReport.targetNetwork !== rotation.network ||
    preflightReport.targetChainId !== rotation.chainId ||
    preflightReport.rehearsal !== rehearsal ||
    preflightReport.status !== "green" ||
    (isTemplateUpdate(rotation) && preflightReport.activationScope !== "templates") ||
    preflightReport.authority?.policy !== "fixed"
  ) {
    throw new Error("Preflight is not a green fixed-authority baseline");
  }

  const rpcUrl = args["rpc-url"] || process.env.RPC_URL || DEFAULT_RPC_URL;
  const provider = new JsonRpcProvider(rpcUrl, executionChainId);
  const network = await provider.getNetwork();
  if (Number(network.chainId) !== executionChainId) {
    throw new Error(
      `RPC chain ID is ${network.chainId}, expected ${executionChainId}`
    );
  }

  execFileSync(
    process.execPath,
    [
      "scripts/plan.js",
      "verify",
      "--plan",
      planPath,
      "--run-state",
      runStatePath,
      "--rpc",
      rpcUrl,
    ],
    { cwd: REPO_ROOT, env: process.env, stdio: "inherit" }
  );
  execFileSync(
    process.execPath,
    [
      "scripts/plan.js",
      "verify-eoa-run-state",
      "--plan",
      planPath,
      "--run-state",
      runStatePath,
      "--rpc",
      rpcUrl,
    ],
    { cwd: REPO_ROOT, env: process.env, stdio: "inherit" }
  );

  const outputs = deploymentOutputs(plan, runState);
  for (const [name, record] of loadReusedDeployments(rotation)) {
    assertEqual(keccak256(await provider.getCode(record.address)), record.runtimeCodeHash,
      `${name} reused runtime`);
    outputs.set(name, record.address);
  }
  if (isTemplateUpdate(rotation)) {
    for (const [name, address] of templateReuseOutputs(rotation)) outputs.set(name, address);
  }
  for (const [name, address] of outputs) {
    if ((await provider.getCode(address)) === "0x") {
      throw new Error(`Replacement output ${name} has no code at ${address}`);
    }
  }

  let kycRoleProvider;
  if (rotation.kycRoleProvider) {
    const address = outputAddress(outputs, KYC_ROLE_PROVIDER.output);
    const kyc = new Contract(address, [
      "function administrator() view returns (address)",
      "function isPullProvider() view returns (bool)",
    ], provider);
    const administrator = await kyc.administrator();
    const runtimeCodeHash = keccak256(await provider.getCode(address));
    sameAddress(administrator, rotation.kycRoleProvider.administrator, "KYC administrator");
    assertEqual(runtimeCodeHash, rotation.kycRoleProvider.runtimeCodeHash, "KYC runtime");
    assertEqual(await kyc.isPullProvider(), true, "KYC pull provider");
    kycRoleProvider = { address, administrator, runtimeCodeHash, isPullProvider: true };
  }
  let kycV2;
  if (rotation.kycV2) {
    const registry = outputAddress(outputs, KYC_REGISTRY.output);
    const factory = outputAddress(outputs, KYC_FACTORY.output);
    const administratorGetter = "function administrator() view returns (address)";
    const registryContract = new Contract(registry, [administratorGetter], provider);
    const factoryContract = new Contract(factory, [administratorGetter,
      "function registry() view returns (address)", "function getApprovedHooksFactories() view returns (address[])",
    ], provider);
    const [registryAdmin, factoryAdmin, boundRegistry, approvedHooksFactories] = await Promise.all([
      registryContract.administrator(), factoryContract.administrator(),
      factoryContract.registry(), factoryContract.getApprovedHooksFactories(),
    ]);
    sameAddress(registryAdmin, rotation.kycV2.administrator, "KYC registry administrator");
    sameAddress(factoryAdmin, rotation.kycV2.administrator, "KYC factory administrator");
    sameAddress(boundRegistry, registry, "KYC factory registry");
    assertEqual(Array.from(approvedHooksFactories, getAddress), [
      getAddress(outputAddress(outputs, "hooks-factory-standard")),
      getAddress(outputAddress(outputs, "hooks-factory-revolving")),
    ], "KYC approved hooks factories");
    kycV2 = { registry, factory, administrator: registryAdmin, approvedHooksFactories };
  }
  const currentAuthority = await authoritySnapshot(provider, rotation);
  assertEqual(
    currentAuthority,
    preflightReport.authority,
    "Authority state changed during factory replacement"
  );

  const arch = new Contract(
    rotation.authority.archController,
    [
      "function isRegisteredControllerFactory(address) view returns (bool)",
      "function isRegisteredController(address) view returns (bool)",
    ],
    provider
  );
  for (const [marketType, predecessor] of [
    ["standard", existingBindings(rotation).standardHooksFactory],
    ["revolving", existingBindings(rotation).revolvingHooksFactory],
  ]) {
    if (
      !(await arch.isRegisteredControllerFactory(predecessor)) ||
      !(await arch.isRegisteredController(predecessor))
    ) {
      throw new Error(
        `${marketType} predecessor was retired during activation`
      );
    }
  }

  const wrapperAddress = outputAddress(outputs, "wildcat-4626-wrapper-factory");
  const wrapper = new Contract(
    wrapperAddress,
    [
      "function archController() view returns (address)",
      "function v1Factory() view returns (address)",
    ],
    provider
  );
  sameAddress(
    await wrapper.archController(),
    rotation.authority.archController,
    "Replacement wrapper ArchController"
  );
  sameAddress(
    await wrapper.v1Factory(),
    rotation.reused.v1WrapperFactory,
    "Replacement wrapper v1 factory"
  );

  const factories = [];
  for (const marketType of ["standard", "revolving"]) {
    factories.push(
      await verifyReplacementFactory({
        provider,
        arch,
        rotation,
        artifacts,
        outputs,
        marketType,
      })
    );
  }

  const standardFactory = outputAddress(outputs, "hooks-factory-standard");
  const lensSpecs = [
    ["market-lens-core", []],
    ["market-lens-aggregator", []],
    ["market-lens-live", []],
    [
      "market-lens",
      [
        ["coreHelper", "market-lens-core"],
        ["aggregationHelper", "market-lens-aggregator"],
        ["liveHelper", "market-lens-live"],
      ],
    ],
  ];
  const lenses = [];
  for (const [output, helperSpecs] of lensSpecs) {
    const address = outputAddress(outputs, output);
    const abi = [
      "function archController() view returns (address)",
      "function hooksFactory() view returns (address)",
      ...helperSpecs.map(
        ([getter]) => `function ${getter}() view returns (address)`
      ),
    ];
    const lens = new Contract(address, abi, provider);
    sameAddress(
      await lens.archController(),
      rotation.authority.archController,
      `${output} ArchController`
    );
    sameAddress(
      await lens.hooksFactory(),
      standardFactory,
      `${output} hooks factory`
    );
    const helpers = {};
    for (const [getter, helperOutput] of helperSpecs) {
      const expected = outputAddress(outputs, helperOutput);
      sameAddress(await lens[getter](), expected, `${output} ${getter}`);
      helpers[getter] = expected;
    }
    lenses.push({
      name: output,
      address,
      hooksFactory: standardFactory,
      ...helpers,
    });
  }

  const block = await provider.getBlock("latest");
  if (!block)
    throw new Error("Could not read the activation verification block");
  const report = {
    schemaVersion: "1.0.0",
    release: executionRelease,
    protocolVersion: rotation.protocolVersion,
    network: executionNetwork,
    chainId: executionChainId,
    targetRelease: rotation.release,
    targetNetwork: rotation.network,
    targetChainId: rotation.chainId,
    rehearsal,
    verifiedAt: new Date(Number(block.timestamp) * 1000).toISOString(),
    blockNumber: block.number,
    blockHash: block.hash,
    status: "green",
    activationScope: rotation.activationScope || "factories",
    ...(isTemplateUpdate(rotation) ? { disabledTemplates: rotation.previousTemplates } : {}),
    authority: currentAuthority,
    authorityChanged: false,
    wrapperFactory: wrapperAddress,
    factories,
    lenses,
    ...(kycRoleProvider ? { kycRoleProvider } : {}),
    ...(kycV2 ? { kycV2 } : {}),
    predecessorsRemainRegistered: true,
    retirementExecuted: false,
  };
  const outputPath = resolveOutputPath(
    args.out,
    `deployments/${executionNetwork}/post-activation-${executionRelease}.json`
  );
  writeJson(outputPath, report);
  console.log(
    `${
      rehearsal ? "Anvil rehearsal" : "Sepolia"
    } factory-replacement activation GREEN with fixed authority at block ${
      block.number
    }: ${path.relative(REPO_ROOT, outputPath)}`
  );
  return report;
}

function buildTemplateUpdateHandoff(rotation, plan, runState, deployments, baselineSha256) {
  if (!isTemplateUpdate(rotation)) throw new Error("Not a template update");
  const records = [];
  const updatedDeployments = { ...deployments };
  const registration = (id, factory) => {
    const state = runState[id];
    if (state?.status !== "verified" || !/^0x[0-9a-fA-F]{64}$/.test(state.txHash) ||
        !Number.isSafeInteger(state.blockNumber) || state.blockNumber <= 0) {
      throw new Error(`Missing verified template transaction ${id}`);
    }
    return { factory, transactionId: id, txHash: state.txHash, blockNumber: state.blockNumber };
  };
  for (const [index, [name, previousAddress]] of Object.entries(rotation.previousTemplates).entries()) {
    const term = ["open-term", "fixed-term", "periodic-term"][index];
    const id = `deploy-${term}-hooks-init-code-storage`;
    const entry = plan.transactions.find((entry) => entry.id === id);
    const state = runState[id];
    registration(id, null);
    const address = getAddress(state.resolvedAddress);
    const key = `${name}_initCodeStorage_${rotation.release}`;
    if (updatedDeployments[key] && updatedDeployments[key] !== address) {
      throw new Error(`Conflicting receipt-backed deployment ${key}`);
    }
    updatedDeployments[key] = address;
    updatedDeployments[`${name}_initCodeStorage`] = address;
    records.push({
      name, deploymentKey: key, address, previousAddress,
      startBlock: state.blockNumber, deployTxHash: state.txHash,
      initCodeHash: entry.predicate.initCodeHash,
      forgeArtifactName: entry.artifactName,
      abiArtifactName: `src/access/${name}.sol:${name}`,
      registrations: ["standard", "revolving"].map((kind) => ({
        marketType: kind,
        ...registration(`add-${kind}-${term}-template`, rotation.existing[`${kind}HooksFactory`]),
        previousTemplateDisabled: registration(`disable-${kind}-${term}-template`, rotation.existing[`${kind}HooksFactory`]),
      })),
    });
  }
  return {
    deployments: updatedDeployments,
    handoff: {
      schemaVersion: "1.0.0",
      kind: "hook-template-update",
      release: rotation.release,
      chain: { network: rotation.network, chainId: rotation.chainId },
      contractSourceCommit: rotation.contractSourceCommit,
      baseHandoff: {
        path: `deployments/sepolia/handoff-${rotation.baseRelease}.json`,
        sha256: baselineSha256,
        inventoryBaselineCommit: rotation.inventoryBaselineCommit,
      },
      sources: {
        plan: `deployments/sepolia/plan-${rotation.release}.json`,
        runState: `deployments/sepolia/run-state-${rotation.release}.json`,
      },
      factoryInventoryChanged: false,
      factories: rotation.existing,
      templates: records,
      routing: "Use these three enabled templates on the existing factories. The base handoff retains authority for all other deployments and indexing policy. Disabled templates cannot create new hook instances; existing instances remain usable on-chain.",
    },
  };
}

async function finalizeTemplateUpdate(args) {
  const rotation = config();
  if (!isTemplateUpdate(rotation) || args.rehearsal) {
    throw new Error("Template finalization requires the Sepolia template-update plan");
  }
  const verification = await verifyActivation(args);
  const baselinePath = `deployments/sepolia/handoff-${rotation.baseRelease}.json`;
  const baselineBytes = fs.readFileSync(path.join(REPO_ROOT, baselinePath));
  assertEqual(JSON.parse(baselineBytes), baselineJson(rotation, `handoff-${rotation.baseRelease}.json`),
    "Receipt-backed base handoff");
  const plan = readJson(path.join(REPO_ROOT, `deployments/sepolia/plan-${rotation.release}.json`));
  const result = buildTemplateUpdateHandoff(rotation, plan,
    readJson(requiredPathArg(args, "run-state")),
    readJson(path.join(REPO_ROOT, "deployments/sepolia/deployments.json")),
    createHash("sha256").update(baselineBytes).digest("hex"));
  const directory = resolveOutputPath(args["output-dir"], "deployments/sepolia");
  Object.assign(result.handoff, {
    verifiedAt: verification.verifiedAt,
    verifiedBlockNumber: verification.blockNumber,
    verifiedBlockHash: verification.blockHash,
  });
  writeJson(path.join(directory, "deployments.json"), result.deployments);
  writeJson(path.join(directory, `template-update-${rotation.release}.json`), result.handoff);
  console.log(`Template aliases and receipt-backed update handoff written to ${path.relative(REPO_ROOT, directory)}; factory inventory unchanged.`);
}

async function main() {
  const [command, ...argv] = process.argv.slice(2);
  if (!command || command === "--help" || command === "-h") {
    usage();
    return;
  }
  const args = parseArgs(argv);
  if (args.config !== undefined) {
    if (typeof args.config !== "string")
      throw new Error("--config requires a path");
    process.env.SEPOLIA_REPLACEMENT_CONFIG = args.config;
  }
  if (command === "generate") return generate();
  if (command === "generate-inventory-pending")
    return generateInventoryPending();
  if (command === "generate-rehearsal") return generateRehearsal(args);
  if (command === "validate") return validate();
  if (command === "preflight") return preflight(args);
  if (command === "verify-activation") return verifyActivation(args);
  if (command === "finalize-template-update") return finalizeTemplateUpdate(args);
  throw new Error(`Unknown command: ${command}`);
}

if (require.main === module) {
  main().catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}

module.exports = {
  ARTIFACTS,
  EXPECTED_IDS,
  assertRotationPlan,
  assertRehearsalPlan,
  buildRehearsalPlan,
  buildEntries,
  buildInventoryPendingRecords,
  changedSourceFiles,
  config,
  loadDeployArtifact,
  loadArtifacts,
  assertReusedArtifacts,
  prepareStorage,
  stripMetadata,
  buildTemplateUpdateHandoff,
};
