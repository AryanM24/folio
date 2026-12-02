import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, writeFile, readFile, symlink } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { workspace } from '../src/files.mjs'

async function setup(text) {
  const dir = await mkdtemp(path.join(tmpdir(), 'folio-agent-'))
  const file = path.join(dir, 'notes.md')
  await writeFile(file, text)
  return { ws: workspace(file), file, dir }
}

test('edits exact text once, and refuses missing or ambiguous text', async () => {
  const { ws, file } = await setup('# Title\n\nhello world, hello')
  await ws.edit(undefined, 'world', 'Folio')
  assert.equal(await readFile(file, 'utf8'), '# Title\n\nhello Folio, hello')
  await assert.rejects(ws.edit(undefined, 'missing', 'x'), /not found/)
  await assert.rejects(ws.edit(undefined, 'hello', 'hi'), /appears 2 times/)
  assert.equal((await ws.edit(undefined, 'hello', 'hi', true)).replaced, 2)
  assert.equal(await readFile(file, 'utf8'), '# Title\n\nhi Folio, hi')
})

test('replacement text with $ patterns is written literally', async () => {
  const { ws, file } = await setup('price: X')
  await ws.edit(undefined, 'X', "$& and $1 and $'")
  assert.equal(await readFile(file, 'utf8'), "price: $& and $1 and $'")
})

test('writes stay inside the open file folder', async () => {
  const { ws, dir } = await setup('a')
  await ws.write('sub-ok.txt', 'b')
  assert.equal(await readFile(path.join(dir, 'sub-ok.txt'), 'utf8'), 'b')
  await assert.rejects(ws.write('../escape.txt', 'x'), /only works inside/)
  await assert.rejects(ws.write('/etc/hosts', 'x'), /only works inside/)
})

test('reads, lists and writes refuse symlinks that lead out of the folder', async () => {
  const { ws, dir } = await setup('a')
  const outside = await mkdtemp(path.join(tmpdir(), 'folio-outside-'))
  await writeFile(path.join(outside, 'secret.txt'), 'secret')
  await symlink(outside, path.join(dir, 'link'))
  await assert.rejects(ws.read('link/secret.txt'), /only works inside/)
  await assert.rejects(ws.write('link/new.txt', 'x'), /only works inside/)
  await assert.rejects(ws.list('link'), /only works inside/)
  await assert.rejects(ws.read('../../etc/hosts'))
  await symlink(path.join(outside, 'planted.txt'), path.join(dir, 'dangling.txt'))
  await assert.rejects(ws.write('dangling.txt', 'x'), /can't follow/)
  await assert.rejects(readFile(path.join(outside, 'planted.txt')))
})

test('binary files are flagged instead of read as text', async () => {
  const { ws, dir } = await setup('a')
  await writeFile(path.join(dir, 'img.bin'), Buffer.from([0x89, 0x50, 0x00, 0x01]))
  const out = await ws.read('img.bin')
  assert.equal(out.binary, true)
})
