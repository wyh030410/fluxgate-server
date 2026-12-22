async function failure(response: Response): Promise<Error> {
  const body = (await response.json().catch(() => null)) as { error?: { message?: string }; message?: string } | null
  return new Error(body?.error?.message || body?.message || `请求失败（HTTP ${response.status}）`)
}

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

/** Splits server-sent events into `data:` payloads, keeping any unfinished line for the next chunk. */
export function takeEvents(buffer: string): { events: string[]; rest: string } {
  const lines = buffer.split(/\r?\n/)
  const rest = lines.pop() ?? ''
  return { events: lines.filter((line) => line.startsWith('data:')).map((line) => line.slice(5).trim()), rest }
}

export type ChatEnd = 'done' | 'length' | 'interrupted'

/**
 * Streams one reply. Resolves to 'interrupted' when the connection closes before
 * the server says the reply is finished, so a cut-off answer is never shown as complete.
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
    const { events, rest } = takeEvents(done ? `${buffer}\n` : buffer + value)
    buffer = rest
    for (const event of events) {
      if (event === '[DONE]') {
        if (end === 'interrupted') end = 'done'
        continue
      }
      let chunk: {
        error?: { message?: string }
        choices?: { delta?: { content?: string | null }; finish_reason?: string | null }[]
      }
      try {
        chunk = JSON.parse(event)
      } catch {
        continue
      }
      if (chunk.error) throw new Error(chunk.error.message || '模型返回错误')
      const choice = chunk.choices?.[0]
      if (choice?.delta?.content) onText(choice.delta.content)
      if (choice?.finish_reason) end = choice.finish_reason === 'length' ? 'length' : 'done'
    }
    if (done) return end
  }
}
