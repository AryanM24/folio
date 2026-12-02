// File tools for the agent, kept apart from Mastra so they can be tested on their own.
// Reads go anywhere the person can read; writes stay inside the folder of the file being edited.
import { readFile, writeFile, readdir, stat } from 'node:fs/promises'
import path from 'node:path'

const MAX_CHARS = 400_000

export function workspace(file) {
  const root = path.dirname(path.resolve(file))
  const resolve = (p) => (p ? path.resolve(root, p) : path.resolve(file))
  const writable = (p) => {
    const full = resolve(p)
    if (full !== root && !full.startsWith(root + path.sep)) {
      throw new Error(`Folio only writes inside ${root}`)
    }
    return full
  }

  return {
    root,
    file: path.resolve(file),

    async read(p) {
      const full = resolve(p)
      const data = await readFile(full)
      // A NUL byte in the first 8 KB means a binary format: the folio tools read those.
      if (data.subarray(0, 8192).includes(0)) {
        return { path: full, binary: true, bytes: data.length, note: 'Not plain text. Use the folio tools to inspect, extract or convert it.' }
      }
      const text = data.toString('utf8')
      return { path: full, text: text.slice(0, MAX_CHARS), truncated: text.length > MAX_CHARS }
    },

    async edit(p, oldText, newText, all = false) {
      const full = writable(p)
      const text = await readFile(full, 'utf8')
      const count = oldText ? text.split(oldText).length - 1 : 0
      if (count === 0) throw new Error('old_text was not found. Read the file again and copy the exact text.')
      if (count > 1 && !all) throw new Error(`old_text appears ${count} times. Add more context, or set all to true.`)
      const out = all ? text.split(oldText).join(newText) : text.replace(oldText, () => newText)
      await writeFile(full, out)
      return { path: full, replaced: all ? count : 1 }
    },

    async write(p, text) {
      const full = writable(p)
      await writeFile(full, text)
      return { path: full, chars: text.length }
    },

    async list(p) {
      const full = p ? resolve(p) : root
      const names = await readdir(full)
      const entries = await Promise.all(
        names
          .filter((n) => !n.startsWith('.'))
          .slice(0, 200)
          .map(async (name) => {
            const s = await stat(path.join(full, name)).catch(() => null)
            return { name, folder: s?.isDirectory() ?? false, bytes: s?.size ?? 0 }
          }),
      )
      return { path: full, entries }
    },
  }
}
