import { buildSignatureBytes, generatePreValidatedSignature } from '@safe-global/protocol-kit'
import { getAddress, isHash, keccak256, stringToHex, zeroAddress, type Address, type Hex,
  type PublicClient, type TransactionReceipt } from 'viem'
import { expectRead, read, requireMatch } from './checks'
import { checkSafeFile, type Phase } from './files'
import { batcher, call, pack, safe, type Call, type Plan } from './plan'
import { verifiedFile, type Run } from './runner'

export type ForkProposal = {
  hash: Hex
  nonce: bigint
  owners: Address[]
  approvals: Address[]
  threshold: number
}

const success = keccak256(stringToHex('ExecutionSuccess(bytes32,uint256)'))
const fields = 'address,uint256,bytes,uint8,uint256,uint256,uint256,address,address'
const stale = 'The Safe transaction changed. Return to the ceremony and verify the batch again.'

function transactionArgs(plan: Plan, phase: Phase) {
  return [batcher, 0n, pack(plan[phase]), 1, 0n, 0n, 0n, zeroAddress, zeroAddress]
}

async function approvals(client: PublicClient, owners: Address[], hash: Hex) {
  const values = await Promise.all(owners.map(owner =>
    read(client, safe, 'approvedHashes(address,bytes32) view returns (uint256)', owner, hash)))
  return owners.filter((_, i) => values[i] === 1n)
}

export async function readForkProposal(client: PublicClient, plan: Plan, phase: Phase, expected?: Hex): Promise<ForkProposal> {
  const args = transactionArgs(plan, phase)
  const [nonce, owners, threshold] = await Promise.all([
    read(client, safe, 'nonce() view returns (uint256)'),
    read(client, safe, 'getOwners() view returns (address[])'),
    read(client, safe, 'getThreshold() view returns (uint256)'),
  ])
  requireMatch(typeof nonce === 'bigint' && Array.isArray(owners) && new Set(owners).size === 5 &&
    owners.length === 5 && threshold === 3n, 'Expected the Foundation 3-of-5 Safe.')
  const hash = await read(client, safe, 'getTransactionHash(' + fields + ',uint256) view returns (bytes32)', ...args, nonce)
  requireMatch(typeof hash === 'string' && isHash(hash) && (!expected || expected === hash), stale)
  return { nonce, owners, hash, threshold: Number(threshold), approvals: await approvals(client, owners, hash) }
}

// The fork uses Safe's approveHash in place of offchain wallet signatures.
// Only the forked Safe tracks approvals. Browser state cannot authorize execution.
export function forkSafe(client: PublicClient, run: Run, phase: Phase, confirmed: boolean,
  send: (owner: Address, tx: Call) => Promise<TransactionReceipt>) {
  const { plan } = run
  requireMatch(!plan.network.labs && confirmed, 'Confirm the mainnet rehearsal step first.')
  requireMatch(client.transport.type === 'http' && new URL(client.transport.url).hostname === '127.0.0.1',
    'This Safe rehearsal requires a local fork.')

  async function review(expected?: Hex, file?: string): Promise<ForkProposal> {
    const batch = await verifiedFile(client, run, phase, confirmed)
    if (file !== undefined) checkSafeFile(batch, file)
    return readForkProposal(client, plan, phase, expected)
  }

  async function approve(expected: Hex, owner: Address) {
    const current = await review(expected)
    requireMatch(current.owners.includes(owner), 'Select a Safe owner.')
    requireMatch(!current.approvals.includes(owner), 'This owner has already confirmed.')
    requireMatch(current.approvals.length < current.threshold, 'The Safe is ready for execution.')
    const receipt = await send(owner, call(safe, 'approveHash(bytes32)', current.hash))
    requireMatch(receipt.status === 'success', 'The local approval reverted.')
    const updated = await approvals(client, current.owners, current.hash)
    requireMatch(updated.includes(owner), 'The forked Safe did not record the approval.')
    await expectRead(client, safe, 'nonce() view returns (uint256)', current.nonce)
    return { ...current, approvals: updated }
  }

  async function execute(expected: Hex, executor: Address) {
    const current = await review(expected)
    requireMatch(current.approvals.length >= current.threshold, 'Three different owners must confirm before execution.')
    requireMatch(current.owners.includes(executor), 'Select a Safe owner to execute this rehearsal.')
    const signatures = buildSignatureBytes(current.approvals.slice(0, current.threshold).map(generatePreValidatedSignature))
    const receipt = await send(executor, call(safe, 'execTransaction(' + fields + ',bytes)', ...transactionArgs(plan, phase), signatures))
    // A mined outer transaction alone doesn't establish that the inner calls succeeded.
    requireMatch(receipt.status === 'success' && receipt.logs.some(log =>
      getAddress(log.address) === safe && log.topics[0] === success &&
      (log.topics[1] ?? log.data.slice(0, 66)) === current.hash), 'Missing Safe execution success. Recheck the fork.')
    await expectRead(client, safe, 'nonce() view returns (uint256)', current.nonce + 1n)
    return receipt
  }

  return { review, approve, execute }
}
