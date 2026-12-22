import { decodeFunctionResult, parseAbiItem, type Address, type PublicClient } from 'viem'
import { call, type Plan } from './plan'

export function requireMatch(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message)
}

export async function read(client: PublicClient, target: Address, sig: string, ...args: unknown[]): Promise<unknown> {
  const { data } = await client.call(call(target, sig, ...args))
  requireMatch(data, 'Missing result for ' + sig)
  const fn = parseAbiItem('function ' + sig)
  if (fn.type !== 'function') throw new Error('Invalid read ABI')
  return decodeFunctionResult({ abi: [fn], data })
}

export async function expectRead(client: PublicClient, target: Address, sig: string, expected: unknown, ...args: unknown[]) {
  const value = await read(client, target, sig, ...args)
  requireMatch(value === expected, 'Unexpected ' + sig.split('(')[0] + ' on ' + target)
}

export async function code(client: PublicClient, address: Address) {
  const data = await client.getCode({ address })
  requireMatch(data && data !== '0x', 'Missing contract at ' + address)
  return data
}

export async function checkChain(client: PublicClient, plan: Plan) {
  requireMatch(await client.getChainId() === plan.network.id, 'Switch to ' + plan.network.label + '.')
}
