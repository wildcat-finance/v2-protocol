#!/usr/bin/env node
// Build the public, wallet-independent inputs. The preview needs neither Forge nor an RPC key.
const fs = require("node:fs");
const path = require("node:path");
const { AbiCoder, concat, getAddress, getCreate2Address, id, keccak256, toUtf8Bytes, zeroPadValue, ZeroAddress } = require("ethers");
const { loadArtifacts, loadDeployArtifact, prepareStorage } = require("./sepolia-v2-5-fix-rotation");
const { version } = require("../package.json");
const { templates } = require("../deployments/template-fee-parameters.json");

const profile = { schemaVersion: "1.1.0" };
const target = path.resolve(__dirname, "../deploy-ui/src/foundation/release.json");

function network(name, id, controller, v1Wrapper, feeRecipient) {
  const { chainId, hooksFactory, administrator, contracts } = require(`../deployments/${name}/kyc-v2.json`);
  if (chainId !== id) throw new Error(`Unexpected chain for ${name}`);
  return {
    id, controller: getAddress(controller), legacy: getAddress(hooksFactory),
    v1Wrapper: getAddress(v1Wrapper), feeRecipient: getAddress(feeRecipient),
    kycAdmin: getAddress(administrator),
    registry: getAddress(contracts.KYCRegistry.address),
    kycFactory: getAddress(contracts.KYCRoleProviderFactory.address),
  };
}

function releaseArtifacts() {
  if (version !== "2.5.12") throw new Error("This package is for v2.5.12 only");
  const artifacts = loadArtifacts(profile);
  artifacts.sentinel = loadDeployArtifact(
    "src/WildcatSanctionsSentinel.sol", "WildcatSanctionsSentinel", profile, []
  );
  return artifacts;
}

function build(artifacts) {
  const creation = {};
  const storage = {};
  for (const [key, { artifact, bytecode }] of Object.entries(artifacts)) {
    const runtime = artifact.deployedBytecode;
    const [name] = Object.values(artifact.metadata.settings.compilationTarget);
    if (key === "splitReader") continue;
    if (artifacts[key].storedInitCode) {
      storage[name] = prepareStorage(bytecode, artifacts.splitReader.artifact.deployedBytecode.object);
      continue;
    }
    const constructor = artifact.abi.find((item) => item.type === "constructor");
    const offsets = Object.values(runtime.immutableReferences || {}).flat().map(({ start, length }) => {
      if (length !== 32) throw new Error(`Unexpected immutable width in ${name}`);
      return start;
    });
    creation[name] = {
      bytecode,
      inputs: constructor?.inputs.map(({ type }) => type) ?? [],
      runtimeHash: keccak256(runtime.object),
      offsets: offsets.sort((a, b) => a - b),
    };
  }
  return {
    release: `v${version}`,
    safe: getAddress("0xC15bE5214978d1fc509ECdd4f9D5BC067C94D9Ae"),
    networks: [
      network("mainnet", 1, "0xfEB516d9D946dD487A9346F6fee11f40C6945eE4",
        "0xEA6DE11f8F3F83c79bD9d8Db5517fCFDf2Bb148a", "0x35A5D1bd68F3139971027b92c1eE9384A0708554"),
      network("plasma-mainnet", 9745, "0xdb2e0DE97d6d96aa56754635704a4273E0F348ae",
        ZeroAddress, "0x437e0551892C2C9b06d3fFd248fe60572e08CD1A"),
    ],
    fees: templates, creation, storage,
  };
}

// Keep the mainnet CREATE2 namespace independent of the testnet authority migration.
function testnets(helperArtifact) {
  const last = require("../deployments/sepolia/v2.5.10.json");
  const oldExecutor = getAddress("0xca732651410E915090d7A7D889A1E44eF4575fcE");
  const sepolia = network("sepolia", 11155111, last.authority.archController,
    last.reused.v1WrapperFactory, last.templateFees.feeRecipient);
  // The shared KYC manifest points at v2.1. Keep both v2.5.10 factories registered.
  sepolia.legacy = getAddress("0xdE957747C5B2a6831C947ec0fB33031b09f9c1EA");
  const plasma = network("plasma-testnet", 9746, "0x1EeBC079aE1e7dCDe31C74A7EF48fA8737673A6a",
    ZeroAddress, oldExecutor);
  const { bytecode, artifact } = helperArtifact;
  const init = concat([bytecode, AbiCoder.defaultAbiCoder().encode(
    ["address", "address[]"], [plasma.controller, [oldExecutor, plasma.kycAdmin]]
  )]);
  const salt = id("Wildcat:9746:MockArchControllerOwner:2");
  const helper = getCreate2Address("0x9b35Af71d77eaf8d7e40252370304687390A1A52", salt, keccak256(init));
  const runtime = Buffer.from(artifact.deployedBytecode.object.slice(2), "hex");
  const slots = Object.values(artifact.deployedBytecode.immutableReferences);
  if (slots.length !== 1) throw new Error("Expected only the ArchController immutable");
  for (const { start, length } of slots[0]) {
    if (length !== 32) throw new Error("Unexpected immutable width");
    runtime.write(zeroPadValue(plasma.controller, 32).slice(2), start, length, "hex");
  }
  return {
    oldExecutor,
    networks: [
      { ...sepolia, helper: last.authority.helper, engine: "0xCc65C2Ad8ab5b5c63489cfC77F782175E0c6A36e",
        helperHash: "0x71813272287ef573f8a2f96101f1a9ba6982761ad9de14a3e65e88c236a8a6fa",
        revolving: "0xbb18598f0dF5b1f039b236A6203aF640ca807893" },
      { ...plasma, helper, engine: "0x50e22a592E86a6f9e39B1Acaff7a6074cFB4fF60",
        helperHash: keccak256(runtime), migration: { init, salt,
          oldHelper: "0x2BF8b4eA29259C01eB2Cc6BF6bd21A6F4D23fD8f",
          oldHash: "0xecdfbda1b96b53f3d4ed7eaea649fa2feb838a29d00bf119e479d76e553dbc06" } },
    ],
  };
}

function packages(check) {
  const artifacts = releaseArtifacts();
  const helper = loadDeployArtifact(
    "script/mock/MockArchControllerOwner.sol", "MockArchControllerOwner", profile, []
  );
  // The original package hash is part of every CREATE2 salt, including Plasma
  // testnet. Reproduce all unchanged fields and verify the superseded store
  // against its original commitment. Ship the new mainnet store separately.
  const original = JSON.parse(fs.readFileSync(target, "utf8"));
  const pkg = build(artifacts);
  const replacement = pkg.storage.PeriodicTermHooks;
  const prior = original.storage.PeriodicTermHooks;
  const originalHash = keccak256(toUtf8Bytes(JSON.stringify(original)));
  if (originalHash !== "0xe39c091649c45b2d599fd26d4e58df50584cc3c4502943bb561b4a52bccdf45e" ||
      !prior.primary.startsWith("0x00") || keccak256("0x" + prior.primary.slice(4)) !== prior.initCodeHash ||
      replacement.initCodeHash !== "0x5d78b0caeb9b3301e0f83a0e9d9b710f49f71bc4825803c273b3ba660b015950") {
    throw new Error("Unexpected v2.5.12 package or periodic template. Rebuild with the deploy profile.");
  }
  pkg.storage.PeriodicTermHooks = prior;
  if (JSON.stringify(pkg) !== JSON.stringify(original)) throw new Error("The original v2.5.12 release changed");
  console.log(path.basename(target), originalHash);
  const dir = path.dirname(target);
  for (const [file, pkg] of [
    [path.join(dir, "periodic-mainnet.json"), replacement],
    [path.join(dir, "testnets.json"), testnets(helper)],
  ]) {
    const bytes = JSON.stringify(pkg, null, 2) + "\n";
    if (check) {
      if (fs.readFileSync(file, "utf8") !== bytes) throw new Error("Stale " + path.basename(file));
    } else {
      fs.mkdirSync(path.dirname(file), { recursive: true });
      fs.writeFileSync(file, bytes);
    }
    console.log(path.basename(file), keccak256(toUtf8Bytes(JSON.stringify(pkg))));
  }
  return { ...artifacts, helper };
}

if (require.main === module) packages(process.argv[2] === "--check");
module.exports = { checkedArtifacts: () => packages(true) };
