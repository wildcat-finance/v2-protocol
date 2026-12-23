import { getAddress, isHash, keccak256, stringToHex, type Hex } from 'viem'
import { batcher, needsPeriodicReplacement, packageHash, planForRecord, release, safe, testnetHash, type Plan } from './plan'
import { walletActions } from './authority'

// Transaction Builder hashes each object's sorted keys followed by its values, not normal JSON.
// https://github.com/safe-global/safe-wallet-monorepo/blob/main/apps/tx-builder/src/lib/checksum.ts
function builderEncoding(value: unknown): string {
  if (Array.isArray(value)) return '[' + value.map(builderEncoding).join(',') + ']'
  if (value === null || typeof value !== 'object') return JSON.stringify(value)
  const keys = Object.keys(value).sort()
  const fields = keys.map(k => builderEncoding((value as Record<string, unknown>)[k]) + ',')
  return '{' + JSON.stringify(keys) + fields.join('') + '}'
}

export type Phase = 'activate' | 'retire'

export function safeFile(plan: Plan, phase: Phase, createdAt: number) {
  if (plan.network.labs) throw new Error('Testnets use the authority helper.')
  if (!__REHEARSAL_SESSION__ && phase === 'activate' && needsPeriodicReplacement(plan)) {
    throw new Error('This record predates the mainnet periodic replacement. Load the updated record with five deployments and two KYC approvals.')
  }
  const batch = {
    version: '1.0',
    chainId: String(plan.network.id),
    createdAt,
    meta: {
      name: phase === 'activate' ? 'Register and configure Wildcat ' + release : 'Retire old Wildcat factories',
      description: plan.network.name + ' • ' + plan.digest,
      createdFromSafeAddress: safe,
      createdFromOwnerAddress: '',
      txBuilderVersion: '2.1.0',
    },
    // Import plain CALL rows. Safe builds its own MultiSend and chooses its nonce at proposal time.
    transactions: plan[phase].map(({ to, data }) => ({ to, value: '0', data })),
  }
  const payload = builderEncoding({ ...batch, meta: { ...batch.meta, name: null } })
  return { ...batch, meta: { ...batch.meta, checksum: keccak256(stringToHex(payload)) } }
}

export function checkSafeFile(expected: ReturnType<typeof safeFile>, received: string) {
  if (received !== JSON.stringify(expected, null, 2) + '\n') {
    throw new Error('This file differs from the verified Safe batch. Do not sign it.')
  }
}

export type ActionHashes = Record<string, Hex>
export function record(plan: Plan, hashes: Hex[], actions: ActionHashes = {}) {
  return {
    ...(__REHEARSAL_SESSION__ && { rehearsal: __REHEARSAL_SESSION__ }),
    release, packageHash, chainId: plan.network.id, deployer: plan.deployer, digest: plan.digest,
    hashes, ...(plan.network.labs
      ? { helper: plan.network.labs.helper, testnetHash, actions }
      : { safe, ...(Object.keys(actions).length ? { actions } : {}) }), batcher,
    batches: plan.batches.map((b, i) => ({
      txHash: hashes[i] ?? null, inputHash: keccak256(b.data),
      expectedAddresses: Object.fromEntries(b.contracts.map(c => [c.name, c.address])),
    })),
    kycAdministrator: plan.network.kycAdmin,
    kycApprovals: plan.approveKyc,
  }
}

// Uploaded data can only select a deployment and supply transaction hashes.
// Rebuild every address, calldata byte and recipient from the pinned release.
export function readRecord(raw: string): { plan: Plan; hashes: Hex[]; actions?: ActionHashes } {
  const input = JSON.parse(raw)
  if (input?.release !== release || input.packageHash !== packageHash ||
      !Number.isSafeInteger(input.chainId) || typeof input.deployer !== 'string') {
    throw new Error('Choose a deployment record for this release.')
  }
  const plan = planForRecord(input.chainId, getAddress(input.deployer), input.digest)
  const hashes: unknown[] = input.hashes
  if (plan.digest !== input.digest || !Array.isArray(hashes) || hashes.length > plan.batches.length ||
      !hashes.every(h => typeof h === 'string' && isHash(h)) || new Set(hashes).size !== hashes.length) {
    throw new Error('Deployment identity or transaction hashes do not match this release.')
  }
  const verifiedHashes = hashes as Hex[]
  const actions: ActionHashes = {}
  const allowed = walletActions(plan)
  if (plan.replacePeriodic && (hashes.length !== plan.batches.length ||
      !allowed.every(step => input.actions?.[step.label]))) {
    throw new Error('Load the completed periodic replacement record with both KYC receipts.')
  }
  const seen = new Set(verifiedHashes)
  for (const [label, hash] of Object.entries(input.actions ?? {})) {
    if (!allowed.some(step => step.label === label) || typeof hash !== 'string' || !isHash(hash) || seen.has(hash) ||
        (!plan.network.labs && hashes.length !== plan.batches.length)) {
      throw new Error('Invalid wallet transaction record.')
    }
    seen.add(hash)
    actions[label] = hash
  }
  const expected = record(plan, verifiedHashes, actions)
  // Older records used the same calls with an order-specific field name.
  const { kycApprovals, ...fields } = expected
  const original = Object.hasOwn(input, 'kycApprovalsAfterRegistration') && (plan.network.labs || !input.actions)
    ? { ...fields, kycApprovalsAfterRegistration: kycApprovals } : expected
  if (JSON.stringify(original) !== JSON.stringify(input)) {
    throw new Error('The deployment record has been changed. Use the original export.')
  }
  return { plan, hashes: verifiedHashes, actions }
}

// A receipt-derived inventory for the subgraph and SDK. Keep this separate from
// resumable state so an imported file can never supply a trusted start block.
export function handoff(plan: Plan, hashes: Hex[], blocks: string[], actions: ActionHashes = {}) {
  if (hashes.length !== plan.batches.length || blocks.length !== hashes.length) {
    throw new Error('Verify all deployment receipts before exporting the handoff.')
  }
  const n = plan.network
  return {
    ...record(plan, hashes, actions),
    archController: n.controller, kycRegistry: n.registry, kycRoleProviderFactory: n.kycFactory,
    standardFactory: plan.factories[0], revolvingFactory: plan.factories[1], templates: plan.policies,
    contracts: Object.fromEntries(plan.batches.flatMap((batch, index) => batch.contracts.map(c => [
      c.name, { address: c.address, startBlock: Number(blocks[index]), transactionHash: hashes[index] },
    ]))),
  }
}
