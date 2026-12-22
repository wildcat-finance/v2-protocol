import { getAddress, keccak256, stringToHex, zeroAddress, type Address, type PublicClient } from 'viem'
import { CREATE_CALL } from '../engine/safeCompiler'
import { code, expectRead, read, requireMatch } from './checks'
import { call, oldExecutor, type Call, type Plan } from './plan'

const operatorRole = keccak256(stringToHex('OPERATOR_ROLE'))
const senderRole = keccak256(stringToHex('SENDER_ADDER_ROLE'))
const hasRole = 'hasRole(bytes32,address) view returns (bool)'

export type Action = Call & { label: string; account: Address }

const kinds = ['standard', 'revolving']

export function kycActions(plan: Plan): Action[] {
  return plan.approveKyc.map((tx, i) => ({
    ...tx, account: plan.network.kycAdmin, label: 'Approve KYC access · ' + kinds[i],
  }))
}

export function walletActions(plan: Plan) {
  const kyc = kycActions(plan)
  if (!plan.network.labs) return kyc
  const { authority, setup } = testnetActions(plan)
  return [...authority, ...kyc, ...setup]
}

// A step may be resumed only if the onchain results form a prefix of the reviewed sequence.
export function completed(flags: boolean[]) {
  const missing = flags.indexOf(false)
  if (missing < 0) return flags.length
  requireMatch(!flags.slice(missing).some(Boolean), 'Unexpected order of testnet changes. Review the chain before continuing.')
  return missing
}

export function testnetActions(plan: Plan) {
  const { labs, controller } = plan.network
  requireMatch(labs, 'Select a testnet.')
  const { helper, engine, migration } = labs
  const action = (label: string, tx: Call, account = plan.deployer): Action => ({ label, ...tx, account })
  const forward = (label: string, tx: Call) =>
    action(label, call(helper, 'executeProtocolAction(address,bytes)', tx.to, tx.data))
  const authority = migration ? [
    action('Deploy the replacement helper', call(CREATE_CALL, 'performCreate2(uint256,bytes,bytes32)',
      0n, migration.init, migration.salt), oldExecutor),
    action('Return controller ownership to the previous executor',
      call(getAddress(migration.oldHelper), 'returnOwnership()'), oldExecutor),
    action('Transfer controller ownership to the new helper',
      call(controller, 'transferOwnership(address)', helper), oldExecutor),
    action('Start the controller admin transfer',
      call(controller, 'transferSphereXAdminRole(address)', helper), oldExecutor),
    action('Start the SphereX engine admin transfer',
      call(engine, 'beginDefaultAdminTransfer(address)', helper), oldExecutor),
    forward('Accept controller admin', call(controller, 'acceptSphereXAdminRole()')),
    forward('Move the controller operator role', call(controller, 'changeSphereXOperator(address)', helper)),
    forward('Accept SphereX engine admin', call(engine, 'acceptDefaultAdminTransfer()')),
    forward('Grant the helper the engine operator role', call(engine, 'grantRole(bytes32,address)', operatorRole, helper)),
    forward('Remove the previous direct engine operator',
      call(engine, 'revokeRole(bytes32,address)', operatorRole, oldExecutor)),
  ] : []
  const labels = ['Register factory', 'Register controller', 'Add open terms', 'Add fixed terms',
    'Add periodic terms', 'Approve wrapper protection']
  const setup = plan.activate.map((tx, i) => action(labels[i % 6] + ' · ' + kinds[Math.floor(i / 6)], tx))
  return { authority, setup }
}

// The helper is bound to this ArchController and a specific pair of executors. Check its
// runtime and every inbound role again on resume, including the one-hour pending state.
export async function testnetAuthority(client: PublicClient, plan: Plan) {
  const { labs, controller } = plan.network
  requireMatch(labs, 'Select a testnet.')
  const { helper, engine, migration } = labs
  const [runtime, owner, admin, pending, operator, engineAdmin, transfer, oldOp, newOp] = await Promise.all([
    client.getCode({ address: helper }),
    read(client, controller, 'owner() view returns (address)'),
    read(client, controller, 'sphereXAdmin() view returns (address)'),
    read(client, controller, 'pendingSphereXAdmin() view returns (address)'),
    read(client, controller, 'sphereXOperator() view returns (address)'),
    read(client, engine, 'defaultAdmin() view returns (address)'),
    read(client, engine, 'pendingDefaultAdmin() view returns (address,uint48)'),
    read(client, engine, hasRole, operatorRole, oldExecutor),
    read(client, engine, hasRole, operatorRole, helper),
    expectRead(client, controller, 'sphereXEngine() view returns (address)', engine),
    expectRead(client, engine, hasRole, true, senderRole, controller),
  ])
  requireMatch(Array.isArray(transfer), 'Missing SphereX transfer details.')
  const [next, timestamp] = transfer
  const deployed = !!runtime && runtime !== '0x'
  if (deployed) {
    requireMatch(keccak256(runtime) === labs.helperHash, 'Unexpected testnet helper bytecode.')
    await Promise.all([
      expectRead(client, helper, 'version() view returns (string)', '2'),
      expectRead(client, helper, 'archController() view returns (address)', controller),
      expectRead(client, helper, 'getAuthorizedAccountsCount() view returns (uint256)', 2n),
      ...[oldExecutor, plan.deployer].map(a =>
        expectRead(client, helper, 'authorizedAccounts(address) view returns (bool)', true, a)),
    ])
  }
  const previous = migration && getAddress(migration.oldHelper)
  const valid = (value: unknown) => value === helper || (migration && value === oldExecutor)
  requireMatch((deployed || migration) && (valid(owner) || (previous && owner === previous)) &&
    valid(admin) && valid(operator) && valid(engineAdmin) &&
    (pending === zeroAddress || (pending === helper && admin !== helper)) &&
    ((next === zeroAddress && Number(timestamp) === 0) ||
     (next === helper && engineAdmin !== helper && Number(timestamp) > 0)),
  'Unexpected owner or pending transfer. Review the testnet authorities.')
  const cursor = completed([deployed, owner !== previous, owner === helper, pending === helper || admin === helper,
    next === helper || engineAdmin === helper, admin === helper, operator === helper, engineAdmin === helper,
    newOp === true, oldOp === false])
  if (!migration) {
    requireMatch(cursor === 10, 'Sepolia authority migration is incomplete.')
  } else {
    if (cursor < 5) await expectRead(client, engine, 'defaultAdminDelay() view returns (uint48)', 3600)
    if (previous && owner === previous) {
      requireMatch(keccak256(await code(client, previous)) === migration.oldHash, 'Unexpected previous helper.')
      await expectRead(client, previous, 'authorizedAccounts(address) view returns (bool)', true, oldExecutor)
    }
  }
  return { cursor, unlockAt: Number(timestamp) }
}
