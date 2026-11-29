const { getAddress, isAddress, ZeroAddress, ZeroHash } = require("ethers");

const ROLE_PROVIDER_FACTORIES = [
  ["AccessList", "access-list", "ACCESS_LIST", "accessList"],
  ["Merkle", "merkle", "MERKLE", "merkle"],
  ["ERC20", "erc20", "ERC20", "erc20"],
  ["ERC721", "erc721", "ERC721", "erc721"],
  ["ERC1155", "erc1155", "ERC1155", "erc1155"],
  ["ERC4626Assets", "erc4626-assets", "ERC4626_ASSETS", "erc4626Assets"],
].map(([name, slug, providerKind, alias]) => {
  const contract = `${name}RoleProviderFactory`;
  const source = `src/providers/${contract}.sol`;
  return {
    contract,
    source,
    artifactName: `${source}:${contract}`,
    abiArtifactName: `src/providers/I${contract}.sol:I${contract}`,
    output: `${slug}-role-provider-factory`,
    providerKind,
    alias: `${alias}RoleProviderFactory`,
  };
});

const KYC_ROLE_PROVIDER = {
  contract: "KYCRoleProvider",
  source: "src/providers/KYCRoleProvider.sol",
  artifactName: "src/providers/KYCRoleProvider.sol:KYCRoleProvider",
  output: "kyc-role-provider",
};

const KYC_REGISTRY = {
  contract: "KYCRegistry",
  source: "src/providers/KYCRegistry.sol",
  artifactName: "src/providers/KYCRegistry.sol:KYCRegistry",
  abiArtifactName: "src/providers/IKYCRegistry.sol:IKYCRegistry",
  output: "kyc-registry",
  alias: "kycRegistry",
  kind: "kyc-registry",
};

const KYC_FACTORY = {
  contract: "KYCRoleProviderFactory",
  source: "src/providers/KYCRoleProviderFactory.sol",
  artifactName: "src/providers/KYCRoleProviderFactory.sol:KYCRoleProviderFactory",
  abiArtifactName: "src/providers/IKYCRoleProviderFactory.sol:IKYCRoleProviderFactory",
  output: "kyc-role-provider-factory",
  alias: "kycRoleProviderFactory",
  kind: "role-provider-factory",
};

function kycV2Deployments(settings) {
  const administrator = settings?.administrator;
  if (!isAddress(administrator) || administrator === ZeroAddress || getAddress(administrator) !== administrator) {
    throw new Error("Set kycV2.administrator to a nonzero checksummed address");
  }
  const registry = { $ref: KYC_REGISTRY.output };
  const hooksFactories = [{ $ref: "hooks-factory-standard" }, { $ref: "hooks-factory-revolving" }];
  return [
    {
      ...KYC_REGISTRY,
      args: [administrator, []],
      description: "Deploy the KYC v2 lender registry. The administrator can appoint keepers after activation.",
      predicate: { type: "callEq", target: registry,
        call: { sig: "administrator() view returns (address)", args: [] }, expect: administrator },
    },
    {
      ...KYC_FACTORY,
      args: [administrator, registry, hooksFactories],
      description: "Deploy the KYC v2 policy factory and allowlist the new standard and revolving hooks factories.",
      predicate: { type: "callEq", target: { $ref: KYC_FACTORY.output },
        call: { sig: "registry() view returns (address)", args: [] }, expect: registry },
    },
  ];
}

function validateKycRoleProvider(settings) {
  const administrator = settings?.administrator;
  if (!isAddress(administrator) || administrator === ZeroAddress || getAddress(administrator) !== administrator) {
    throw new Error("Set kycRoleProvider.administrator to a nonzero checksummed address");
  }
  if (!/^0x[0-9a-f]{64}$/.test(settings.runtimeCodeHash) || settings.runtimeCodeHash === ZeroHash) {
    throw new Error("Invalid KYC runtime code hash");
  }
}

module.exports = { ROLE_PROVIDER_FACTORIES, KYC_ROLE_PROVIDER, KYC_REGISTRY, KYC_FACTORY,
  kycV2Deployments, validateKycRoleProvider };
