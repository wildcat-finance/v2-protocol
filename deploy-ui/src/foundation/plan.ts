import {
  concat, encodeAbiParameters, encodeFunctionData, getAddress, getCreate2Address, keccak256,
  parseAbiItem, parseAbiParameters, stringToHex, zeroAddress, type Address, type Hex,
} from 'viem'
import { CREATE_CALL, CREATE_CALL_ABI, multiSendData } from '../engine/safeCompiler'
import inputs from './release.json'
import periodicMainnet from './periodic-mainnet.json'
import testnets from './testnets.json'
import { mainnet, plasma, plasmaTestnet, sepolia } from 'viem/chains'

export const release = inputs.release
export const maxBatchGas = 16_777_216n
export const packageHash = keccak256(stringToHex(JSON.stringify(inputs)))
export const testnetHash = keccak256(stringToHex(JSON.stringify(testnets)))
export const oldExecutor = getAddress(testnets.oldExecutor)
export const safe = getAddress(inputs.safe)
export const batcher = getAddress('0x9641d764fc13c8B624c04430C7356C1C7C8102e2')
export const templates = ['OpenTermHooks', 'FixedTermHooks', 'PeriodicTermHooks'] as const
export const fees = inputs.fees
export const periodicMainnetHash = '0x5d78b0caeb9b3301e0f83a0e9d9b710f49f71bc4825803c273b3ba660b015950'
export type Call = { to: Address; data: Hex }
type Creation = keyof typeof inputs.creation
type Store = keyof typeof inputs.storage

export function networkFor(chainId: number) {
  const labs = testnets.networks.find(({ id }) => id === chainId)
  const n = labs ?? inputs.networks.find(({ id }) => id === chainId)
  const chain = [mainnet, plasma, sepolia, plasmaTestnet].find(c => c.id === chainId)
  if (!n || !chain) throw new Error('Unsupported deployment network.')
  const name = chainId === 9746 ? 'Plasma testnet' : chain.name
  return {
    id: n.id, name, label: labs ? name : name + ' mainnet', symbol: chain.nativeCurrency.symbol, chain,
    labs: labs && { ...labs, helper: getAddress(labs.helper), engine: getAddress(labs.engine) },
    controller: getAddress(n.controller), legacy: getAddress(n.legacy),
    v1Wrapper: getAddress(n.v1Wrapper), feeRecipient: getAddress(n.feeRecipient),
    kycAdmin: getAddress(n.kycAdmin), kycFactory: getAddress(n.kycFactory), registry: getAddress(n.registry),
  }
}

export function call(to: Address, signature: string, ...args: unknown[]): Call {
  const fn = parseAbiItem('function ' + signature)
  if (fn.type !== 'function') throw new Error('Invalid release ABI')
  return { to, data: encodeFunctionData({ abi: [fn], args }) }
}

export function pack(calls: Call[]): Hex {
  return multiSendData(calls.map(({ to, data }) => ({ to, data, operation: 0, value: '0' })))
}

interface Contract {
  name: string
  address: Address
  artifact: Creation
  constructorArgs: Hex
  runtimeHash: Hex
  offsets: number[]
  create: Call
}

export function buildPlan(chainId: number, sender: Address, replacePeriodic = false) {
  if (packageHash !== '0xe39c091649c45b2d599fd26d4e58df50584cc3c4502943bb561b4a52bccdf45e') {
    throw new Error('Release inputs differ from the reviewed package.')
  }
  const network = networkFor(chainId)
  const deployer = getAddress(sender)
  if (network.labs && testnetHash !== '0x8c6abe2f1979c3789fc6b83ef6455c8273dde787d18165f3cee49129c53324cb') {
    throw new Error('Testnet inputs differ from the reviewed package.')
  }
  if (network.labs && deployer !== network.kycAdmin) throw new Error('Use the Labs deployment account.')
  if (deployer === zeroAddress || deployer === safe) throw new Error('Connect the deployment wallet.')
  const { controller, registry, legacy, v1Wrapper, feeRecipient, kycFactory } = network
  const batches: { label: string; contracts: Contract[]; data: Hex }[] = []
  let contracts: Contract[] = []
  function finish(label: string) {
    batches.push({ label, contracts, data: pack(contracts.map(c => c.create)) })
    contracts = []
  }

  // Every outer transaction comes from the operator. The shared CreateCall contract is
  // the CREATE2 deployer, so its address (not the wallet or Safe) belongs in the formula.
  function create(artifact: Creation, args: unknown[], name: string = artifact, runtime?: Hex, saltLabel = name) {
    const spec = inputs.creation[artifact]
    const encoded = spec.inputs.length
      ? encodeAbiParameters(parseAbiParameters(spec.inputs.join(',')), args) : '0x'
    const bytecode = concat([spec.bytecode as Hex, encoded])
    const salt = keccak256(stringToHex([packageHash, chainId, deployer, saltLabel].join(':')))
    const address = getCreate2Address({ from: CREATE_CALL, salt, bytecode })
    const data = encodeFunctionData({
      abi: CREATE_CALL_ABI, functionName: 'performCreate2', args: [0n, bytecode, salt],
    })
    contracts.push({
      name, address, artifact, constructorArgs: encoded, create: { to: CREATE_CALL, data },
      runtimeHash: runtime ? keccak256(runtime) : spec.runtimeHash as Hex,
      offsets: spec.offsets,
    })
    return address
  }

  function store(name: Store) {
    const image = inputs.storage[name]
    const raw = image.primary as Hex
    if (!('secondary' in image)) return create('PreparedInitCodeStorage', [raw], name, raw)
    const tail = image.secondary as Hex
    const secondary = create('PreparedInitCodeStorage', [tail], name + 'Secondary', tail)
    // LinkedInitCodeStorage fills the 20-byte slot just before the two uint16 lengths.
    const runtime = concat([raw.slice(0, -48) as Hex, secondary, ('0x' + raw.slice(-8)) as Hex])
    return create('LinkedInitCodeStorage', [raw, secondary], name, runtime)
  }

  // Keep each atomic group under the per-transaction gas cap, including code deposit.
  const wrapper = create('Wildcat4626WrapperFactory', [controller, v1Wrapper])
  const open = store('OpenTermHooks')
  const standardStore = store('WildcatMarket')
  finish('Standard market code, open terms and wrapper')

  const sentinel = create('WildcatSanctionsSentinel', [controller, registry])
  const identity = create('WildcatBorrowerIdentityRegistry', [controller])
  let periodic = store('PeriodicTermHooks')
  const revolvingStore = store('WildcatMarketRevolving')
  finish('Revolving market code, periodic terms and registries')

  const fixed = store('FixedTermHooks')
  const standard = create('HooksFactory', [controller, sentinel, wrapper, standardStore,
    BigInt(inputs.storage.WildcatMarket.initCodeHash), identity])
  const revolving = create('HooksFactoryRevolving', [controller, sentinel, wrapper, revolvingStore,
    BigInt(inputs.storage.WildcatMarketRevolving.initCodeHash), identity])
  finish('Both factories and fixed terms')

  create('AccessListRoleProviderFactory', [])
  const pair = [controller, standard]
  const core = create('MarketLensCore', pair)
  const aggregator = create('MarketLensAggregator', pair)
  const live = create('MarketLensLive', pair)
  create('MarketLens', [...pair, core, aggregator, live])
  finish('Market lens and access lists')

  // The first four transactions are historical facts. Give the unused store
  // its own inventory entry so the canonical name follows the active policy.
  if (replacePeriodic) {
    if (network.labs || deployer !== network.kycAdmin || ![1, 9745].includes(chainId)) {
      throw new Error('The periodic replacement is for the two Labs mainnet deployments only.')
    }
    const raw = periodicMainnet.primary as Hex
    if (!raw.startsWith('0x00') || periodicMainnet.initCodeHash !== periodicMainnetHash ||
        keccak256(('0x' + raw.slice(4)) as Hex) !== periodicMainnetHash) {
      throw new Error('Unexpected mainnet periodic template.')
    }
    const original = batches.flatMap(b => b.contracts).find(c => c.address === periodic)
    if (!original) throw new Error('Missing original periodic store.')
    original.name = 'SupersededPeriodicTermHooks'
    periodic = create('PreparedInitCodeStorage', [raw], 'PeriodicTermHooks', raw,
      'PeriodicTermHooks-24h-8h:' + periodicMainnetHash)
    finish('Mainnet periodic terms · 24-hour period and 8-hour window minimums')
  }

  const policies = templates.map((name, i) => ({
    name, address: [open, fixed, periodic][i],
    hash: replacePeriodic && name === 'PeriodicTermHooks' ? periodicMainnetHash : inputs.storage[name].initCodeHash as Hex,
    ...fees[name], feeRecipient,
  }))
  const factories = [standard, revolving]
  // The testnet helper forwards owner calls. Each factory registers itself directly.
  const ownerCall = (c: Call) => network.labs
    ? call(network.labs.helper, 'executeProtocolAction(address,bytes)', c.to, c.data) : c
  const activate = factories.flatMap(factory => [
    ownerCall(call(controller, 'registerControllerFactory(address)', factory)),
    call(factory, 'registerWithArchController()'),
    ...policies.map(p => ownerCall(call(factory,
      'addHooksTemplate(address,string,address,address,uint80,uint16,bytes32)',
      p.address, p.name, p.feeRecipient, p.originationFeeAsset, BigInt(p.originationFeeAmount),
      p.protocolFeeBips, p.hash))),
    ownerCall(call(factory, 'setNukeProtectionFactoryApproval(address,bool)', wrapper, true)),
  ])
  const approveKyc = factories.map(factory => call(kycFactory, 'setHooksFactory(address,bool)', factory, true))
  const retire = network.labs ? [] : [
    call(controller, 'removeControllerFactory(address)', legacy),
    call(controller, 'removeController(address)', legacy),
  ]
  const digest = keccak256(stringToHex(JSON.stringify({
    ...(network.labs && { testnetHash }),
    packageHash, chainId, deployer, batches: batches.map(b => keccak256(b.data)), activate, approveKyc, retire,
  })))
  return {
    network, deployer, digest, batches, policies, factories, wrapper, sentinel, identity, replacePeriodic,
    standardStore, revolvingStore, activate, approveKyc, retire,
  }
}

export type Plan = ReturnType<typeof buildPlan>

// Only these two pre-activation runs need a fifth receipt. Keep their original
// records readable even after the replacement has been installed.
export function needsPeriodicReplacement(plan: Plan) {
  return plan.digest === '0xdc7ce5978ca83c55f8daec867eacf55b47190e8fce61cfbf874bcd442ed34837' ||
    plan.digest === '0x51ea13f88a7ee6358d3dae18133c7336e259424394bc2706f652b6508b19245a'
}

export function planForRecord(chainId: number, deployer: Address, digest: string) {
  const original = buildPlan(chainId, deployer)
  return original.digest !== digest && needsPeriodicReplacement(original)
    ? buildPlan(chainId, deployer, true) : original
}
