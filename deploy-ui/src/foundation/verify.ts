import {
  encodeAbiParameters, getAddress, hexToBytes, keccak256,
  stringToHex, type Address, type Hex, type PublicClient,
} from 'viem'
import { CREATE_CALL } from '../engine/safeCompiler'
import { batcher, call, pack, safe, type Plan } from './plan'
import type { Phase } from './files'

import { checkChain, code, expectRead, read, requireMatch } from './checks'
import { completed, kycActions, testnetActions, testnetAuthority, type Action } from './authority'

const details = 'getHooksTemplateDetails(address) view returns ((address,uint80,uint16,bool,bool,uint24,address,string))'
const list = 'getHooksTemplates() view returns (address[])'

export async function preflight(client: PublicClient, plan: Plan) {
  await checkChain(client, plan)
  const n = plan.network
  const [creationCode, batchCode, terms] = await Promise.all([
    code(client, CREATE_CALL), code(client, batcher),
    read(client, n.legacy, list),
    expectRead(client, n.legacy, 'archController() view returns (address)', n.controller),
    expectRead(client, n.kycFactory, 'administrator() view returns (address)', n.kycAdmin),
    expectRead(client, n.kycFactory, 'registry() view returns (address)', n.registry),
    code(client, n.registry),
  ])
  requireMatch(keccak256(creationCode) === '0x2b3060c55fcb8275653e99ad511a71f67ba76934ed66a7d74d6e68b52afff889' &&
    keccak256(batchCode) === '0xecd5bd14a08c5d2122379900b2f272bdf107a7e92423c10dd5fe3254386c9939',
    'Unexpected Safe deployment helper code.')
  if (!n.labs) {
    const [owners] = await Promise.all([
      read(client, safe, 'getOwners() view returns (address[])'),
      expectRead(client, safe, 'getThreshold() view returns (uint256)', 3n),
      expectRead(client, n.controller, 'owner() view returns (address)', safe),
    ])
    requireMatch(Array.isArray(owners) && owners.length === 5, 'Expected five Safe owners.')
  }
  requireMatch(Array.isArray(terms) && terms.length > 0, 'Missing legacy fee policy.')
  const policies = await Promise.all(terms.map(t => read(client, n.legacy, details, t)))
  const enabled = policies.filter(t => Array.isArray(t) && t[4])
  requireMatch(enabled.length && enabled.every(t => Array.isArray(t) && t[6] === n.feeRecipient),
    'Legacy fee recipient differs from the release. Review before continuing.')
  if (n.labs) {
    await checkLegacy(client, plan)
    if (n.labs.revolving) {
      requireMatch(await registered(client, plan, getAddress(n.labs.revolving)), 'Previous revolving factory missing.')
    }
    return testnetAuthority(client, plan)
  }
}

const creationEvent = keccak256(stringToHex('ContractCreation(address)'))

export async function checkTransaction(client: PublicClient, plan: Plan, hash: Hex, expected: Action) {
  const [tx, receipt] = await Promise.all([
    client.getTransaction({ hash }), client.getTransactionReceipt({ hash }),
  ])
  requireMatch(receipt.status === 'success' && receipt.transactionHash === hash &&
    tx.hash === hash && tx.blockHash === receipt.blockHash && tx.chainId === plan.network.id &&
    getAddress(tx.from) === expected.account && tx.to && getAddress(tx.to) === expected.to &&
    tx.value === 0n && tx.input.toLowerCase() === expected.data.toLowerCase(),
  'Transaction does not match ' + expected.label + '.')
  return receipt
}

export async function checkBatch(client: PublicClient, plan: Plan, index: number, hash: Hex) {
  const batch = plan.batches[index]
  const receipt = await checkTransaction(client, plan, hash, {
    account: plan.deployer, to: batcher, data: batch.data, label: 'deployment ' + (index + 1),
  })
  const events = receipt.logs.filter(log => getAddress(log.address) === CREATE_CALL && log.topics[0] === creationEvent)
  requireMatch(events.length === batch.contracts.length, 'Unexpected number of deployed contracts.')
  const hashes = await Promise.all(batch.contracts.map(async (contract, i) => {
    const topic = events[i].topics[1]
    requireMatch(topic && getAddress('0x' + topic.slice(-40)) === contract.address,
      'Unexpected deployment address for ' + contract.name)
    // The checked CREATE2 input binds constructor arguments. Mask only solc's immutable
    // offsets when comparing compiled runtimes. Storage images must match byte for byte.
    const runtime = hexToBytes(await code(client, contract.address))
    const actual = keccak256(runtime)
    for (const offset of contract.offsets) runtime.fill(0, offset, offset + 32)
    requireMatch(keccak256(runtime) === contract.runtimeHash, 'Unexpected code for ' + contract.name)
    return [contract.name, actual] as const
  }))
  return { receipt, runtimeHashes: Object.fromEntries(hashes) }
}

async function registered(client: PublicClient, plan: Plan, address: Address) {
  const [factory, controller] = await Promise.all(['isRegisteredControllerFactory', 'isRegisteredController']
    .map(method => read(client, plan.network.controller, method + '(address) view returns (bool)', address)))
  requireMatch(factory === controller, 'Incomplete registration for ' + address)
  return factory === true
}

export async function checkLegacy(client: PublicClient, plan: Plan) {
  requireMatch(await registered(client, plan, plan.network.legacy), 'The previous factory is no longer active.')
}

async function configuration(client: PublicClient, plan: Plan, factory: Address) {
  const [addresses, protectedWrapper] = await Promise.all([
    read(client, factory, list),
    read(client, factory, 'isApprovedNukeProtectionFactory(address) view returns (bool)', plan.wrapper),
  ])
  requireMatch(Array.isArray(addresses) && addresses.length <= plan.policies.length, 'Unexpected number of templates.')
  for (const [index, p] of plan.policies.slice(0, addresses.length).entries()) {
    const d = await read(client, factory, details, p.address)
    requireMatch(addresses[index] === p.address && Array.isArray(d) && d[0] === p.originationFeeAsset &&
      d[1] === BigInt(p.originationFeeAmount) && d[2] === p.protocolFeeBips && d[3] && d[4] &&
      d[5] === index && d[6] === p.feeRecipient && d[7] === p.name, 'Review the configuration of ' + p.name)
    await expectRead(client, factory, 'getHooksTemplateInitCodeHash(address) view returns (bytes32)', p.hash, p.address)
  }
  return [...plan.policies.map((_, i) => i < addresses.length), protectedWrapper === true]
}

async function checkBindings(client: PublicClient, plan: Plan) {
  const n = plan.network
  const engine = await read(client, n.controller, 'sphereXEngine() view returns (address)')
  await Promise.all([
    ...[plan.wrapper, plan.sentinel, plan.identity].map(address =>
      expectRead(client, address, 'archController() view returns (address)', n.controller)),
    expectRead(client, plan.wrapper, 'v1Factory() view returns (address)', n.v1Wrapper),
    expectRead(client, plan.sentinel, 'kycRegistry() view returns (address)', n.registry),
  ])
  for (const [index, factory] of plan.factories.entries()) {
    const settings = {
      archController: n.controller, wrapperFactory: plan.wrapper, sanctionsSentinel: plan.sentinel,
      borrowerIdentityRegistry: plan.identity, sphereXEngine: engine,
      marketInitCodeStorage: index === 0 ? plan.standardStore : plan.revolvingStore,
    }
    await Promise.all(Object.entries(settings).map(([method, expected]) =>
      expectRead(client, factory, method + '() view returns (address)', expected)))
  }
}

// Unlike the Safe batch, any individual Frame prompt can be declined. Only resume
// after verifying the exact template order, fees, bytecode commitments and approvals.
export async function testnetSetup(client: PublicClient, plan: Plan) {
  await checkBindings(client, plan)
  const flags: boolean[] = []
  for (const factory of plan.factories) {
    const results = await Promise.all(['isRegisteredControllerFactory', 'isRegisteredController']
      .map(method => read(client, plan.network.controller, method + '(address) view returns (bool)', factory)))
    flags.push(...results.map(r => r === true), ...await configuration(client, plan, factory))
  }
  const remaining = testnetActions(plan).setup.slice(completed(flags))
  const pending = await pendingKyc(client, plan)
  return [...pending, ...remaining]
}

// The two approvals are independent. The admin may have already granted either one.
export async function pendingKyc(client: PublicClient, plan: Plan) {
  const approved = await Promise.all(plan.factories.map(f =>
    read(client, plan.network.kycFactory, 'isApprovedHooksFactory(address) view returns (bool)', f)))
  return kycActions(plan).filter((_, index) => !approved[index])
}

export async function stage(client: PublicClient, plan: Plan): Promise<{
  state: 'kyc' | 'activate' | 'restoreKyc' | 'retire' | 'complete'
  actions: Action[]
}> {
  const n = plan.network
  requireMatch(!n.labs, 'Select a mainnet for Safe review.')
  await checkBindings(client, plan)
  const states = await Promise.all(plan.factories.map(factory => registered(client, plan, factory)))
  requireMatch(states[0] === states[1], 'Only one new factory is registered. Review the chain state.')
  const legacy = await registered(client, plan, n.legacy)
  if (!states[0]) {
    requireMatch(legacy, 'Previous factory retired before registration.')
    const actions = await pendingKyc(client, plan)
    return { state: actions.length ? 'kyc' : 'activate', actions }
  }
  for (const factory of plan.factories) {
    requireMatch((await configuration(client, plan, factory)).every(Boolean), 'Incomplete factory configuration.')
  }
  if (!legacy) return { state: 'complete', actions: [] }
  const actions = await pendingKyc(client, plan)
  return { state: actions.length ? 'restoreKyc' : 'retire', actions }
}

// Safe returns the inner success word and return-data length by reverting, even on success.
const simulated = encodeAbiParameters([{ type: 'bool' }, { type: 'uint256' }], [true, 0n])

function successfulSimulation(value: unknown, depth = 0): boolean {
  if (value === simulated) return true
  if (typeof value !== 'object' || !value || depth > 6) return false
  return ['cause', 'data', 'error', 'originalError'].some(key =>
    successfulSimulation((value as Record<string, unknown>)[key], depth + 1))
}

export async function simulate(client: PublicClient, plan: Plan, phase: Phase) {
  requireMatch(!plan.network.labs, 'Safe simulation is only available on mainnet.')
  const request = call(safe, 'simulateAndRevert(address,bytes)', batcher, pack(plan[phase]))
  try {
    await client.request({ method: 'eth_call', params: [request, 'latest'] })
  } catch (error) {
    if (successfulSimulation(error)) return
  }
  throw new Error('Safe simulation failed or the wallet RPC omitted the result. No batch was exported.')
}
