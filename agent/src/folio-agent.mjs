// Folio's on-device agent. The app starts one process per request with Node, writes the
// request as JSON on stdin, and reads events back as JSON lines on stdout:
//   {"type":"text","text":"…"}   part of the reply
//   {"type":"tool","name":"…"}   a tool started
//   {"type":"error","message":"…"}
//   {"type":"done"}
// No server: models are called straight from this Mac with the person's own keys, or the work is
// handed to a coding CLI they already have (Claude Code, Codex, Gemini).
import { Agent } from '@mastra/core/agent'
import { createTool } from '@mastra/core/tools'
import { MCPClient } from '@mastra/mcp'
import { z } from 'zod'
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'
import { workspace } from './files.mjs'

const emit = (event) => process.stdout.write(JSON.stringify(event) + '\n')

let child
const stop = () => {
  child?.kill('SIGTERM')
  process.exit(130)
}
process.on('SIGTERM', stop)
process.on('SIGINT', stop)

async function readStdin() {
  let data = ''
  for await (const chunk of process.stdin) data += chunk
  return data
}

function instructions(file) {
  return [
    'You are the assistant inside Folio, a Mac app for documents, code, PDFs, images and video.',
    `The person has this file open: ${file}`,
    'Work on that file unless they ask for something else. Read it before you change it.',
    'For plain-text files (Markdown, code, LaTeX, CSV, text) use read_file, then edit_file for',
    'targeted changes or write_file to replace everything. For other formats (Word, Excel, PDF,',
    'images, audio, video) use the folio_* tools: they inspect, extract, fill, convert and edit',
    'those files on this Mac. Folio reloads the file when you finish.',
    'Keep replies short: say what you changed, or answer the question. Plain text, no headings.',
  ].join('\n')
}

function fileTools(ws) {
  return {
    read_file: createTool({
      id: 'read_file',
      description: "Read a text file in the open file's folder. With no path, reads the open file.",
      inputSchema: z.object({ path: z.string().optional().describe('Relative to the open file\'s folder') }),
      execute: async ({ path: p }) => ws.read(p),
    }),
    edit_file: createTool({
      id: 'edit_file',
      description: 'Replace exact text in a file. With no path, edits the open file. old_text must match exactly once unless all is true.',
      inputSchema: z.object({
        old_text: z.string(),
        new_text: z.string(),
        all: z.boolean().optional(),
        path: z.string().optional(),
      }),
      execute: async ({ old_text, new_text, all, path: p }) => ws.edit(p, old_text, new_text, all),
    }),
    write_file: createTool({
      id: 'write_file',
      description: 'Write a whole text file, replacing what is there. With no path, writes the open file.',
      inputSchema: z.object({ text: z.string(), path: z.string().optional() }),
      execute: async ({ text, path: p }) => ws.write(p, text),
    }),
    list_folder: createTool({
      id: 'list_folder',
      description: "List the files next to the open file, or in a folder under it.",
      inputSchema: z.object({ path: z.string().optional() }),
      execute: async ({ path: p }) => ws.list(p),
    }),
  }
}

/// `provider/model` for the model router, or a local OpenAI-compatible server.
function model(provider, id) {
  if (provider === 'ollama') return { providerId: 'ollama', modelId: id, url: 'http://127.0.0.1:11434/v1', apiKey: 'ollama' }
  if (provider === 'lmstudio') return { providerId: 'lmstudio', modelId: id, url: 'http://127.0.0.1:1234/v1', apiKey: 'lmstudio' }
  return `${provider}/${id}`
}

async function runModel(request, ws) {
  const mcp = request.folio
    ? new MCPClient({ servers: { folio: { command: request.folio, args: ['mcp'] } }, timeout: 120_000 })
    : null
  try {
    const toolsets = mcp ? await mcp.listToolsets().catch(() => undefined) : undefined
    const agent = new Agent({
      id: 'folio',
      name: 'Folio',
      instructions: instructions(ws.file),
      model: model(request.provider, request.model),
      tools: fileTools(ws),
    })
    const messages = [...(request.history ?? []), { role: 'user', content: request.prompt }]
    const stream = await agent.stream(messages, { maxSteps: 24, toolsets })
    for await (const chunk of stream.fullStream) {
      if (chunk.type === 'text-delta') emit({ type: 'text', text: chunk.payload.text })
      else if (chunk.type === 'tool-call') emit({ type: 'tool', name: chunk.payload.toolName })
      else if (chunk.type === 'error') emit({ type: 'error', message: describe(chunk.payload?.error) })
    }
  } finally {
    await mcp?.disconnect().catch(() => {})
  }
}

// The coding CLIs edit files themselves. Each runs from a new empty folder with the file's
// folder added, so settings, hooks or MCP servers a downloaded folder carries never load; it may
// edit files there without asking, but its own sandbox or permission mode stops anything else.
const CLIS = {
  claude: (prompt, folder) => [
    '-p', prompt, '--add-dir', folder, '--setting-sources', 'user', '--strict-mcp-config',
    '--permission-mode', 'acceptEdits', '--output-format', 'stream-json', '--verbose',
  ],
  codex: (prompt, folder) => ['exec', '--add-dir', folder, '--sandbox', 'workspace-write', '--skip-git-repo-check', prompt],
  gemini: (prompt, folder) => [
    '-p', prompt, '--include-directories', folder, '--approval-mode', 'auto_edit', '--allowed-mcp-server-names', 'none',
  ],
}

function cliPrompt(request, ws) {
  const history = (request.history ?? []).map((m) => `${m.role}: ${m.content}`).join('\n')
  return [
    `You're helping inside Folio. The open file is ${ws.file}.`,
    'Make the change in that file directly, then reply in one or two short sentences with what you changed.',
    history && `Conversation so far:\n${history}`,
    `Request: ${request.prompt}`,
  ]
    .filter(Boolean)
    .join('\n\n')
}

function runCLI(request, ws) {
  return new Promise((resolve, reject) => {
    const args = CLIS[request.provider](cliPrompt(request, ws), ws.root)
    const cwd = mkdtempSync(path.join(tmpdir(), 'folio-agent-'))
    child = spawn(request.cli, args, { cwd, env: process.env, stdio: ['ignore', 'pipe', 'pipe'] })
    let buffer = ''
    let stderr = ''
    child.stdout.on('data', (data) => {
      if (request.provider !== 'claude') return emit({ type: 'text', text: data.toString() })
      // Claude Code's stream-json: one event per line.
      buffer += data.toString()
      let newline
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline)
        buffer = buffer.slice(newline + 1)
        claudeEvent(line)
      }
    })
    child.stderr.on('data', (data) => (stderr = (stderr + data.toString()).slice(-2000)))
    child.on('error', reject)
    child.on('close', (code) => {
      rmSync(cwd, { recursive: true, force: true })
      if (code === 0) resolve()
      else reject(new Error(stderr.trim().split('\n').pop() || `${request.provider} stopped (exit ${code})`))
    })
  })
}

function claudeEvent(line) {
  let event
  try {
    event = JSON.parse(line)
  } catch {
    return
  }
  if (event.type !== 'assistant') return
  for (const part of event.message?.content ?? []) {
    if (part.type === 'text') emit({ type: 'text', text: part.text })
    else if (part.type === 'tool_use') emit({ type: 'tool', name: part.name })
  }
}

function describe(error) {
  if (!error) return 'Something went wrong'
  if (typeof error === 'string') return error
  return error.message ?? JSON.stringify(error)
}

try {
  const request = JSON.parse(await readStdin())
  const ws = workspace(path.resolve(request.file))
  if (CLIS[request.provider]) await runCLI(request, ws)
  else await runModel(request, ws)
  emit({ type: 'done' })
  process.exit(0)
} catch (error) {
  emit({ type: 'error', message: describe(error) })
  emit({ type: 'done' })
  process.exit(1)
}
