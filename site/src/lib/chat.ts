interface ErrorBody {
  code?: unknown
  message?: string
  error?: { type?: string; message?: string }
}

/** An error the API reported. Only its message is kept, never the request or the rest of the body. */
export class ChatError extends Error {
  /**
   * The balance does not cover the request. sub2api gives the same answer when the money is
   * only reserved by the account's other running requests, so this may pass by itself.
   */
  readonly noBalance: boolean

  constructor(body: ErrorBody | null, fallback: string) {
    super(body?.error?.message || body?.message || fallback)
    // The first form comes from the key check, the second from the check after waiting in the queue.
    // Upstream accounts can run out too, with other types: that is not the user's balance.
    this.noBalance =
      body?.code === 'INSUFFICIENT_BALANCE' ||
      (body?.error?.type === 'billing_error' && /^insufficient balance$/i.test(this.message))
  }
}

const failure = async (response: Response) =>
  new ChatError((await response.json().catch(() => null)) as ErrorBody | null, `请求失败（HTTP ${response.status}）`)

export async function loadModels(key: string, signal?: AbortSignal): Promise<string[]> {
  const response = await fetch('/v1/models', { headers: { Authorization: `Bearer ${key}` }, signal })
  if (!response.ok) throw await failure(response)
  const body = (await response.json()) as { data?: { id: string }[] }
  return (body.data ?? []).map((model) => model.id)
}

export interface ChatMessage {
  role: 'user' | 'assistant'
  content: string
}

/**
 * Splits server-sent events into `data:` payloads, keeping any unfinished line for the next chunk.
 * Lines that start with `{` count too: when a queued request is refused, sub2api
 * writes the error as bare JSON into the stream it has already started.
 */
export function takeEvents(buffer: string): { events: string[]; rest: string } {
  const lines = buffer.split(/\r?\n/)
  const rest = lines.pop() ?? ''
  return { events: lines.filter((line) => /^(?:data:|\{)/.test(line)).map((line) => line.replace(/^data:/, '').trim()), rest }
}

/** The longest line accepted, in characters. A line that never ends would fill the memory. */
const MAX_LINE = 1024 * 1024

export type ChatEnd = 'done' | 'length' | 'interrupted'

/**
 * Streams one reply. Resolves to 'interrupted' when the connection closes before
 * the server says the reply is finished, so a cut-off answer is never shown as complete.
 * Throws a ChatError when the server reports an error, before or during the reply.
 */
export async function streamChat(
  options: { key: string; model: string; messages: ChatMessage[]; signal: AbortSignal },
  onText: (text: string) => void,
): Promise<ChatEnd> {
  const response = await fetch('/v1/chat/completions', {
    method: 'POST',
    headers: { Authorization: `Bearer ${options.key}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ model: options.model, messages: options.messages, stream: true }),
    signal: options.signal,
  })
  if (!response.ok) throw await failure(response)
  if (!response.body) throw new Error('浏览器不支持流式读取')

  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader()
  let buffer = ''
  let end: ChatEnd = 'interrupted'
  for (;;) {
    const { done, value } = await reader.read()
    buffer += done ? '\n' : value
    if (buffer.length > MAX_LINE && !buffer.includes('\n')) {
      reader.cancel().catch(() => undefined)
      throw new ChatError(null, '回复数据异常')
    }
    // Only split when a line has ended: splitting the whole buffer for every chunk is slow.
    if (!done && !value.includes('\n')) continue
    const { events, rest } = takeEvents(buffer)
    buffer = rest
    for (const event of events) {
      if (event === '[DONE]') {
        if (end === 'interrupted') end = 'done'
        continue
      }
      let chunk:
        | (ErrorBody & { choices?: { delta?: { content?: string | null }; finish_reason?: string | null }[] })
        | null
      try {
        chunk = JSON.parse(event)
      } catch {
        continue
      }
      if (typeof chunk !== 'object' || chunk === null) continue
      if (chunk.error) throw new ChatError(chunk, '模型返回错误')
      const choice = chunk.choices?.[0]
      if (choice?.delta?.content) onText(choice.delta.content)
      if (choice?.finish_reason) end = choice.finish_reason === 'length' ? 'length' : 'done'
    }
    if (done) return end
  }
}
