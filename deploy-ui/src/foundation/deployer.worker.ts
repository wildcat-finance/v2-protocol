import { createBatchSigner, type BatchRequest } from './signing'

let signer: ReturnType<typeof createBatchSigner> | undefined

type Request = { key: Uint8Array; chainId: number } | BatchRequest

self.onmessage = async ({ data }: MessageEvent<Request>) => {
  try {
    if ('key' in data) {
      if (signer) throw new Error()
      signer = createBatchSigner(data.key, data.chainId)
      self.postMessage({ address: signer.address })
    } else {
      if (!signer) throw new Error()
      self.postMessage({ signed: await signer.sign(data) })
    }
  } catch {
    signer = undefined
    // Library errors can contain input values. Only return a fixed failure code.
    self.postMessage({ failed: true })
  }
}
