// Public endpoints embedded in the static site. Never put credentialed RPC URLs here.
export const endpoints: Partial<Record<number, string>> = {
  1: 'https://ethereum-rpc.publicnode.com',
  9745: 'https://rpc.plasma.to',
}
