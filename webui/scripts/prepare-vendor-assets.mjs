import { cpSync, mkdirSync, readFileSync, rmSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { fileURLToPath } from 'node:url'
import path from 'node:path'
const root = fileURLToPath(new URL('..', import.meta.url))
const source = path.join(root, 'node_modules/monaco-editor')
const definition = JSON.parse(readFileSync(path.join(source, 'package.json'), 'utf8'))
const dependencies = JSON.parse(readFileSync(path.join(root, 'package.json'), 'utf8')).dependencies
const wanted = dependencies['monaco-editor']
if (definition.version !== wanted) throw new Error('Monaco package does not match the pinned version')
const output = path.join(root, 'public/vendor/monaco')
if (!output.startsWith(path.join(root, 'public/vendor') + path.sep) || path.basename(output) !== 'monaco') throw new Error('Unsafe generated vendor output')
rmSync(output, { recursive: true, force: true })
mkdirSync(output, { recursive: true })
cpSync(path.join(source, 'min/vs'), path.join(output, 'vs'), { recursive: true })

// Monaco 0.55.1 bundles its own DOMPurify in editor.api. An npm override
// alone updates the dependency tree but leaves that older code in the editor.
// Replace only the exact audited block; a different Monaco bundle needs review.
const sanitizer = path.join(root, 'node_modules/dompurify')
const sanitizerVersion = JSON.parse(readFileSync(path.join(sanitizer, 'package.json'), 'utf8')).version
if (sanitizerVersion !== dependencies.dompurify) throw new Error('DOMPurify package does not match the pinned version')
const vendorVs = path.join(output, 'vs')
const editorApi = path.join(vendorVs, 'editor.api-CalNCsUg.js')
const bundle = readFileSync(editorApi, 'utf8')
const amdHeader = 'define("vs/editor.api-CalNCsUg",["exports"],(function(so){'
const patchedHeader = 'define("vs/editor.api-CalNCsUg",["exports","./dompurify"],(function(so,K_){'
const startMarker = '/*! @license DOMPurify 3.2.7'
const endMarker = 'var K_=pq();'
const start = bundle.indexOf(startMarker)
const end = bundle.indexOf(endMarker, start)
const after = end + endMarker.length
const blockSha = createHash('sha256').update(bundle.slice(start, after)).digest('hex')
if (!bundle.startsWith(amdHeader) || start < 0 || end < start || bundle.lastIndexOf(startMarker) !== start ||
    blockSha !== '607ab5661c267ea57d35fe04c7ea7450ecb7d23cba105d819cc159739d2b5265') {
  throw new Error('Monaco embedded DOMPurify changed; verify before packaging')
}
cpSync(path.join(sanitizer, 'dist/purify.min.js'), path.join(vendorVs, 'dompurify.js'))
cpSync(path.join(sanitizer, 'LICENSE'), path.join(output, 'DOMPurify-LICENSE.txt'))
cpSync(path.join(sanitizer, 'LICENSE-MPL'), path.join(output, 'DOMPurify-LICENSE-MPL.txt'))
writeFileSync(editorApi, patchedHeader + bundle.slice(amdHeader.length, start) + bundle.slice(after))
console.log(`Prepared Monaco with DOMPurify ${sanitizerVersion}`)

// DST exposes a SQL editor only. Keep its core worker and tokenizer; omit
// workers used exclusively by TypeScript, CSS, HTML and JSON language services.
let omittedBytes = 0
for (const name of readdirSync(path.join(output, 'vs/assets'))) {
  if (/^(ts|css|html|json)\.worker-.*\.js$/.test(name)) {
    const file = path.join(output, 'vs/assets', name)
    omittedBytes += statSync(file).size
    rmSync(file)
  }
}
// The existing editor uses the default English messages and has no locale override.
for (const name of readdirSync(path.join(output, 'vs'))) {
  if (/^nls\.messages\.(?!js\.js$).+\.js\.js$/.test(name)) {
    const file = path.join(output, 'vs', name)
    omittedBytes += statSync(file).size
    rmSync(file)
  }
}
console.log(`Omitted ${omittedBytes} bytes of unused editor workers and translations`)
cpSync(path.join(source, 'LICENSE'), path.join(output, 'LICENSE.txt'))
cpSync(path.join(source, 'ThirdPartyNotices.txt'), path.join(output, 'ThirdPartyNotices.txt'))
console.log(`Prepared local Monaco ${definition.version} with its license notices`)

await import('./prepare-third-party-notices.mjs')
