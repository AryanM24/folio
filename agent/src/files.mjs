// File tools for the agent, kept apart from Mastra so they can be tested on their own.
// Reads, listings and writes all stay inside the folder of the file being edited, checked on
// real paths so a symlink can't lead out of it. A document can carry instructions meant to
// steer the model, so the model never gets more reach than that folder.
import { readFile, writeFile, readdir, stat, lstat, realpath } from 'node:fs/promises'
import path from 'node:path'

const MAX_CHARS = 400_000

export function workspace(file) {
  const root = path.dirname(path.resolve(file))
  const inside = (full, base) => full === base || full.startsWith(base + path.sep)

  // The real path of `p`, or of its folder when the file doesn't exist yet, must be under the
  // real path of the open file's folder.
  const confined = async (p) => {
    const full = p ? path.resolve(root, p) : path.resolve(file)
    const base = await realpath(root)
    let real
    try {
      real = await realpath(full)
    } catch {
      // Only a name that doesn't exist at all is a new file. A dangling symlink exists, and
      // writing to it would create its target, wherever that is.
      if (await lstat(full).then(() => true, () => false)) throw new Error(`Folio's agent can't follow ${full}`)
      real = path.join(await realpath(path.dirname(full)), path.basename(full))
    }
    if (!inside(real, base)) throw new Error(`Folio's agent only works inside ${root}`)
    return real
  }

  return {
    root,
    file: path.resolve(file),

    async read(p) {
      const full = await confined(p)
      const data = await readFile(full)
      // A NUL byte in the first 8 KB means a binary format: the folio tools read those.
      if (data.subarray(0, 8192).includes(0)) {
        return { path: full, binary: true, bytes: data.length, note: 'Not plain text. Use the folio tools to inspect, extract or convert it.' }
      }
      const text = data.toString('utf8')
      return { path: full, text: text.slice(0, MAX_CHARS), truncated: text.length > MAX_CHARS }
    },

    async edit(p, oldText, newText, all = false) {
      const full = await confined(p)
      const text = await readFile(full, 'utf8')
      const count = oldText ? text.split(oldText).length - 1 : 0
      if (count === 0) throw new Error('old_text was not found. Read the file again and copy the exact text.')
      if (count > 1 && !all) throw new Error(`old_text appears ${count} times. Add more context, or set all to true.`)
      const out = all ? text.split(oldText).join(newText) : text.replace(oldText, () => newText)
      await writeFile(full, out)
      return { path: full, replaced: all ? count : 1 }
    },

    async write(p, text) {
      const full = await confined(p)
      await writeFile(full, text)
      return { path: full, chars: text.length }
    },

    async list(p) {
      const full = await confined(p ?? '.')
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
