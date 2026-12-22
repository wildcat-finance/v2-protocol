import { decodeFunctionData, getAddress, isHash, keccak256, parseAbi, stringToHex, type PublicClient } from 'viem'
import { MULTI_SEND } from '../engine/safeCompiler'
import { walletActions } from './authority'
import { handoff, readRecord, record, type Phase } from './files'
import { checkChain, requireMatch } from './checks'
import { batcher, pack, safe, type Plan } from './plan'
import { inspect, type Review, type Run } from './runner'

const format = 'wildcat-ceremony-evidence-v1'

export function evidence({ plan, hashes, actions }: Run, review: Review) {
  const all = [...hashes, ...Object.values(actions ?? {})]
  requireMatch(all.every(hash => review.receipts[hash]?.transactionHash === hash) &&
    all.length === Object.keys(review.receipts).length &&
    hashes.every((hash, i) => String(review.receipts[hash].blockNumber) === review.blocks[i]),
  'Recheck all wallet receipts before saving evidence.')
  const inventory = handoff(plan, hashes, review.blocks, actions)
  const contracts = plan.batches.flatMap(batch => batch.contracts.map(c => {
    const runtimeHash = review.runtimeHashes[c.name]
    requireMatch(runtimeHash, 'Missing runtime hash for ' + c.name)
    const storage = c.artifact === 'LinkedInitCodeStorage' || c.artifact === 'PreparedInitCodeStorage'
    return {
      name: c.name, ...inventory.contracts[c.name], runtimeHash, artifact: c.artifact,
      ...(storage ? { verification: 'storage-image' } : { verification: 'bytecode', constructorArgs: c.constructorArgs }),
    }
  }))
  return {
    format, recordedAt: new Date().toISOString(), nextStep: review.state,
    unrecordedWalletCalls: walletActions(plan).map(a => a.label).filter(label => !actions?.[label]),
    record: record(plan, hashes, actions), handoff: inventory, receipts: review.receipts, contracts,
  }
}

// Reuse only the original record. Receipts, addresses and source arguments from
// a downloaded evidence file never determine what the local verifier publishes.
export function readExport(raw: string) {
  const input = JSON.parse(raw)
  return readRecord(input?.format === format ? JSON.stringify(input.record) : raw)
}

export async function recheckEvidence(client: PublicClient, run: Run) {
  requireMatch(run.hashes.length === run.plan.batches.length, 'Finish all four deployment transactions first.')
  return evidence(run, await inspect(client, run))
}

// Safe Transaction Builder can choose MultiSend or MultiSendCallOnly. Accept
// the canonical helpers in Safe 1.3.0, 1.4.1 and 1.5.0 for a direct execution.
const helpers = [
  batcher, MULTI_SEND, '0x40A2aCCbd92BCA938b02010E17A5b8929b49130D', '0xA238CBeb142c10Ef7Ad8442C6D1f9E89e07e7761',
  '0xA83c336B20401Af773B6219BA5027174338D1836', '0x218543288004CD07832472D464648173c77D7eB7',
]
const execute = parseAbi(['function execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)'])
const success = keccak256(stringToHex('ExecutionSuccess(bytes32,uint256)'))

export async function safeExecution(client: PublicClient, plan: Plan, phase: Phase, hash: string) {
  requireMatch(!plan.network.labs && isHash(hash), 'Supply a mainnet execution transaction hash.')
  await checkChain(client, plan)
  const [tx, receipt] = await Promise.all([client.getTransaction({ hash }), client.getTransactionReceipt({ hash })])
  requireMatch(tx.chainId === plan.network.id && tx.hash === hash && tx.to && getAddress(tx.to) === safe &&
    tx.blockHash === receipt.blockHash && receipt.transactionHash === hash && receipt.status === 'success',
  'Expected a successful direct transaction to the Foundation Safe.')
  const { args: [target, value, data, operation] } = decodeFunctionData({ abi: execute, data: tx.input })
  requireMatch(helpers.includes(target) && value === 0n && operation === 1 &&
    data.toLowerCase() === pack(plan[phase]).toLowerCase(),
    'Safe execution differs from the ' + phase + ' batch.')
  const events = receipt.logs.filter(log => getAddress(log.address) === safe && log.topics[0] === success)
  const safeTxHash = events[0]?.topics[1] ?? events[0]?.data.slice(0, 66)
  requireMatch(events.length === 1 && safeTxHash && isHash(safeTxHash), 'Missing Safe execution success.')
  return { safeTxHash, receipt }
}

export function json(value: unknown) {
  return JSON.stringify(value, (_, v) => typeof v === 'bigint' ? v.toString() : v, 2) + '\n'
}
