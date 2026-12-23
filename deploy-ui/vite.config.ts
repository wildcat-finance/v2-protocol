import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { randomUUID } from 'node:crypto'
import { endpoints } from './src/foundation/endpoints'

function ceremonyPackage(): unknown | null {
  const packagePath = process.env.CEREMONY_PACKAGE
  if (!packagePath) return null
  const resolvedPath = resolve(process.cwd(), packagePath)
  try {
    return JSON.parse(readFileSync(resolvedPath, 'utf8')) as unknown
  } catch (error) {
    throw new Error(`Could not embed CEREMONY_PACKAGE ${resolvedPath}: ${(error as Error).message}`)
  }
}

export default defineConfig(({ mode }) => ({
  base: './',
  plugins: [react(), {
    name: 'foundation-entry',
    transformIndexHtml: {
      order: 'pre',
      handler(html, context) {
        if (mode !== 'foundation' && mode !== 'rehearsal') return html
        if (process.env.CEREMONY_PACKAGE) throw new Error('Foundation mode uses the bundled release only.')
        const page = html.replace('/src/main.tsx', '/src/foundation/main.tsx')
        if (context.server) return page
        const policy = [
          "default-src 'none'", "script-src 'self'", "worker-src 'self'", "style-src 'self'",
          "font-src 'self'", "base-uri 'none'", "form-action 'none'",
          mode === 'rehearsal' ? "connect-src 'self'" : 'connect-src ' + Object.values(endpoints).join(' '),
        ].join('; ')
        return page.replace('<title>Wildcat deployment ceremony</title>', '<title>Review</title>')
          .replace('<head>', '<head>\n    <meta http-equiv="Content-Security-Policy" content="' + policy + '" />')
      },
    },
  }],
  define: {
    __REHEARSAL_SESSION__: JSON.stringify(mode === 'rehearsal' ? randomUUID() : null),
    __CEREMONY_PACKAGE__: JSON.stringify(ceremonyPackage()),
  },
  test: {
    environment: 'node',
  },
}))
