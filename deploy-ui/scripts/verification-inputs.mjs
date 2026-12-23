import { readFileSync, realpathSync } from 'node:fs'
import { resolve, sep } from 'node:path'
import { keccak256, stringToHex } from 'viem'
import foundation from '../../scripts/foundation-package.js'

const root = resolve(import.meta.dirname, '../..')

// Reproduce both bundled packages, including every storage image. Only the
// ordinary Solidity runtimes and the new Plasma testnet helper go to Etherscan.
export function verificationInputs() {
  const artifacts = foundation.checkedArtifacts()
  const inputs = new Map()
  for (const [key, { artifact, bytecode, storedInitCode }] of Object.entries(artifacts)) {
    if (storedInitCode || key === 'splitReader') continue
    const { compiler, sources, settings } = artifact.metadata
    const { compilationTarget, ...options } = settings
    const [[path, name]] = Object.entries(compilationTarget)
    if (name === 'PreparedInitCodeStorage' || name === 'LinkedInitCodeStorage') continue
    const files = Object.entries(sources).map(([file, { keccak256: expected }]) => {
      const absolute = realpathSync(resolve(root, file))
      if (!absolute.startsWith(root + sep) || !/^(src|lib|script)\/.+\.sol$/.test(file)) {
        throw new Error('Unexpected source path for ' + name)
      }
      const content = readFileSync(absolute, 'utf8')
      if (keccak256(stringToHex(content)) !== expected) throw new Error('Changed source ' + file)
      return [file, { content }]
    })
    const sourceCode = JSON.stringify({
      language: 'Solidity', sources: Object.fromEntries(files),
      settings: {
        ...options, optimizer: { enabled: true, ...options.optimizer },
        outputSelection: { '*': { '*': ['abi', 'evm.bytecode', 'evm.deployedBytecode', 'metadata'] } },
      },
    })
    inputs.set(name, {
      path, name, bytecode, sourceCode, compiler: 'v' + compiler.version,
      inputHash: keccak256(stringToHex(sourceCode)),
    })
  }
  return inputs
}

export function verificationTargets(inputs, plan, snapshot) {
  const targets = snapshot.contracts.filter(c => c.verification === 'bytecode')
  const labs = plan.network.labs
  if (labs?.migration) {
    const name = 'MockArchControllerOwner'
    const { bytecode } = inputs.get(name)
    const { init } = labs.migration
    if (!init.startsWith(bytecode)) throw new Error('Unexpected helper creation code.')
    targets.push({ name, address: labs.helper, constructorArgs: '0x' + init.slice(bytecode.length) })
  }
  return targets.map(({ name, address, constructorArgs }) => {
    const input = inputs.get(name)
    if (!input || !constructorArgs) throw new Error('Missing verification input for ' + name)
    return { ...input, address, constructorArgs }
  })
}
