// Keep fork controls in the loopback server. Live builds have no proxy or test node.
import { spawn } from 'node:child_process'
import { createServer } from 'node:net'
import { setTimeout as sleep } from 'node:timers/promises'
import { build, preview } from 'vite'
import networks from '../src/foundation/forks.json' with { type: 'json' }

const host = '127.0.0.1'
const port = 5199
const origin = 'http://' + host + ':' + port
const latest = process.argv.includes('--latest')
if (process.argv.slice(2).some(arg => arg !== '--latest')) throw Error('Usage: npm run rehearse [-- --latest]')
const forks = new Map()
const children = new Set()
const allowed = new Set([
  'eth_accounts', 'eth_blockNumber', 'eth_call', 'eth_chainId', 'eth_estimateGas', 'eth_gasPrice',
  'eth_getBalance', 'eth_getBlockByNumber', 'eth_getCode', 'eth_getTransactionByHash',
  'eth_getTransactionCount', 'eth_getTransactionReceipt', 'eth_sendTransaction',
  'anvil_impersonateAccount', 'anvil_setBalance', 'anvil_stopImpersonatingAccount',
  'anvil_mine', 'evm_setNextBlockTimestamp',
])

async function freePort() {
  const server = createServer()
  await new Promise((ok, fail) => server.once('error', fail).listen(0, host, ok))
  const address = server.address()
  await new Promise(ok => server.close(ok))
  return address.port
}

async function rpc(url, message) {
  const res = await fetch(url, {
    method: 'POST', redirect: 'error', headers: { 'content-type': 'application/json' },
    body: JSON.stringify(message), signal: AbortSignal.timeout(60_000),
  })
  if (!res.ok) throw Error('RPC returned ' + res.status)
  return res.json()
}

async function start(id) {
  const config = networks[id]
  const upstream = process.env[config.env] || config.url
  // The only direct upstream requests are chain and block reads. All user requests go to Anvil.
  async function read(method) {
    const reply = await rpc(upstream, { id: 1, jsonrpc: '2.0', method, params: [] })
    return Number(reply.result)
  }
  if (await read('eth_chainId') !== Number(id)) throw Error('Check ' + config.env + ' chain ID.')
  const block = latest ? await read('eth_blockNumber') : config.block
  if (!Number.isSafeInteger(block) || block <= 0) throw Error('Invalid fork block.')
  const localPort = await freePort()
  const url = 'http://' + host + ':' + localPort
  const child = spawn('anvil', [
    '--quiet', '--host', host, '--port', String(localPort), '--no-cors',
    '--accounts', '1', '--mnemonic-random', '12', '--no-fork-node-info', '--fork-state-by-number',
    '--fork-url', upstream, '--fork-block-number', String(block), '--chain-id', id,
  ], { stdio: 'ignore' })
  children.add(child)
  let exited = false
  child.on('error', () => { exited = true })
  child.on('exit', () => { exited = true; children.delete(child) })
  const send = async message => {
    if (exited) throw Error('Anvil is no longer running. Restart the rehearsal.')
    return rpc(url, message)
  }
  try {
    for (let i = 0; i < 150 && !exited; i++) {
      await sleep(200)
      const info = await send({ method: 'anvil_nodeInfo', jsonrpc: '2.0', id: 1, params: [] }).catch(() => null)
      if (!info) continue
      if (info.result?.environment.chainId !== Number(id) || info.result?.forkConfig.forkBlockNumber !== block) break
      console.log(config.name + ' fork ready at block ' + block)
      return { send, block, child }
    }
    throw Error('Anvil did not start. Check the installed version and archive endpoint.')
  } catch (err) {
    child.kill()
    throw err
  }
}

async function proxy(req, res, next) {
  if (!req.url.startsWith('/fork/')) return next()
  const id = req.url.slice(6)
  if (req.method !== 'POST' || req.headers.origin !== origin || req.headers.host !== host + ':' + port ||
      !req.headers['content-type']?.startsWith('application/json') || !Object.hasOwn(networks, id)) {
    return res.writeHead(403).end()
  }
  res.setHeader('Content-Type', 'application/json')
  let message
  try {
    let body = ''
    for await (const chunk of req) {
      body += chunk
      if (body.length > 1_000_000) return res.writeHead(413).end()
    }
    message = JSON.parse(body)
    if (!allowed.has(message.method) && !['rehearsal_info', 'rehearsal_reset'].includes(message.method)) {
      return res.writeHead(403).end()
    }
    if (!forks.has(id)) forks.set(id, start(id).catch(e => { forks.delete(id); throw e }))
    const { send, block, child } = await forks.get(id)
    if (message.method === 'rehearsal_reset') {
      child.kill()
      forks.delete(id)
    }
    const result = message.method.startsWith('rehearsal_')
      ? { id: message.id, jsonrpc: '2.0', result: block }
      : await send(message)
    // The fork mines on demand. Wait until a local transaction is visible before
    // viem polls for a new block that may not arrive until the next wallet prompt.
    if (message.method === 'eth_sendTransaction' && result.result) {
      for (let i = 0; i < 100; i++) {
        await sleep(150)
        const receipt = await send({ jsonrpc: '2.0', id: 1, method: 'eth_getTransactionReceipt', params: [result.result] })
        if (receipt.result) break
      }
    }
    res.end(JSON.stringify(result))
  } catch {
    const hint = 'Local ' + networks[id].name + ' fork failed. Check anvil and ' + networks[id].env + '.'
    console.error(hint)
    res.end(JSON.stringify({ jsonrpc: '2.0', id: message?.id, error: { code: -32000, message: hint } }))
  }
}

const mode = 'rehearsal'
const outDir = '.rehearsal'
await build({ mode, build: { outDir }, logLevel: 'warn' })
const server = await preview({
  mode, build: { outDir }, preview: { host, port, strictPort: true, cors: false },
  plugins: [{ name: 'local-fork', configurePreviewServer(vite) { vite.middlewares.use(proxy) } }],
})
function stop() {
  for (const child of children) child.kill()
}
process.on('exit', stop)
for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => { stop(); server.httpServer.close(); process.exit() })
console.log('Local rehearsal only • ' + (latest ? 'latest blocks' : 'pinned blocks') + ' • ' + origin)
