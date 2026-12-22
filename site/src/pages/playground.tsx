import { useEffect, useRef, useState } from 'react'
import { loadModels, streamChat, type ChatEnd, type ChatMessage } from '../lib/chat.ts'
import { loadKeys, type ApiKey } from '../lib/keys.ts'
import { consolePaths, pages } from '../lib/links.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

interface Turn {
  id: number
  prompt: string
  model: string
  reply: string
  state: 'streaming' | 'stopped' | ChatEnd | 'error'
  error?: string
}

const STATE_NOTE: Partial<Record<Turn['state'], string>> = {
  stopped: '已停止，回复不完整。',
  interrupted: '连接中断，回复可能不完整。',
  length: '已达到输出长度上限，回复不完整。',
}

const messageOf = (error: unknown) => (error instanceof Error ? error.message : '未知错误')

function Chat({ keys }: { keys: ApiKey[] }) {
  const [keyId, setKeyId] = useState(keys[0]!.id)
  const [models, setModels] = useState<string[] | null>(null)
  const [modelsError, setModelsError] = useState('')
  const [model, setModel] = useState('')
  const [draft, setDraft] = useState('')
  // Kept in memory only: nothing from the conversation is stored in the browser.
  const [turns, setTurns] = useState<Turn[]>([])
  const running = useRef<AbortController | null>(null)
  const log = useRef<HTMLDivElement>(null)
  const key = keys.find((entry) => entry.id === keyId)!
  const busy = turns.at(-1)?.state === 'streaming'

  useEffect(() => {
    const request = new AbortController()
    setModels(null)
    setModelsError('')
    loadModels(key.key, request.signal).then(
      (list) => {
        setModels(list)
        setModel((current) => (list.includes(current) ? current : (list[0] ?? '')))
      },
      (error) => {
        if (!request.signal.aborted) setModelsError(messageOf(error))
      },
    )
    return () => request.abort()
  }, [key])
  useEffect(() => () => running.current?.abort(), [])
  useEffect(() => {
    log.current?.scrollTo({ top: log.current.scrollHeight })
  }, [turns])

  const send = async (prompt: string, history: Turn[]) => {
    const id = Date.now()
    const update = (change: (turn: Turn) => Partial<Turn>) =>
      setTurns((list) => list.map((turn) => (turn.id === id ? { ...turn, ...change(turn) } : turn)))
    // Exchanges without a reply are left out, so roles keep alternating.
    const messages: ChatMessage[] = history
      .filter((turn) => turn.reply)
      .flatMap((turn) => [
        { role: 'user' as const, content: turn.prompt },
        { role: 'assistant' as const, content: turn.reply },
      ])
    const controller = new AbortController()
    running.current = controller
    setTurns([...history, { id, prompt, model, reply: '', state: 'streaming' }])
    try {
      const end = await streamChat(
        { key: key.key, model, messages: [...messages, { role: 'user', content: prompt }], signal: controller.signal },
        (text) => update((turn) => ({ reply: turn.reply + text })),
      )
      update(() => ({ state: end }))
    } catch (error) {
      update(() => (controller.signal.aborted ? { state: 'stopped' } : { state: 'error', error: messageOf(error) }))
    }
  }

  const submit = () => {
    const prompt = draft.trim()
    if (!prompt || !model || busy) return
    setDraft('')
    void send(prompt, turns)
  }

  return (
    <>
      <div className="filters">
        <label>
          密钥
          <select value={keyId} disabled={busy} onChange={(event) => setKeyId(Number(event.target.value))}>
            {keys.map((entry) => (
              <option key={entry.id} value={entry.id}>
                {entry.name}（{entry.group!.name}）
              </option>
            ))}
          </select>
        </label>
        <label>
          模型
          <select value={model} disabled={busy || !models?.length} onChange={(event) => setModel(event.target.value)}>
            {!models?.length && <option value="">{models ? '没有可用模型' : modelsError ? '读取失败' : '正在读取…'}</option>}
            {models?.map((id) => (
              <option key={id}>{id}</option>
            ))}
          </select>
        </label>
        {turns.length > 0 && (
          <button type="button" className="button small" disabled={busy} onClick={() => setTurns([])}>
            清空对话
          </button>
        )}
      </div>
      {modelsError && (
        <p className="state" role="alert">
          模型列表读取失败：{modelsError}
        </p>
      )}
      <div className="chatLog" ref={log} tabIndex={0} role="log" aria-label="对话">
        {!turns.length && <p className="muted">选好密钥和模型，在下面写一句话。</p>}
        {turns.map((turn, index) => (
          <div className="turn" key={turn.id}>
            <p className="prompt">{turn.prompt}</p>
            <div className="reply">
              <small>{turn.model}</small>
              {turn.reply && <p>{turn.reply}</p>}
              {turn.state === 'streaming' && !turn.reply && <p className="muted">正在等待回复…</p>}
              {turn.state === 'done' && !turn.reply && <p className="muted">模型没有返回文字内容。</p>}
              {STATE_NOTE[turn.state] && <p className="note">{STATE_NOTE[turn.state]}</p>}
              {turn.state === 'error' && <p className="error">请求失败：{turn.error}</p>}
              {index === turns.length - 1 && (turn.state === 'error' || turn.state === 'interrupted') && (
                <button type="button" className="textButton" disabled={!model} onClick={() => void send(turn.prompt, turns.slice(0, -1))}>
                  重试
                </button>
              )}
            </div>
          </div>
        ))}
      </div>
      <form
        className="composer"
        onSubmit={(event) => {
          event.preventDefault()
          submit()
        }}
      >
        <textarea
          rows={3}
          value={draft}
          aria-label="消息"
          placeholder="输入消息，Enter 发送，Shift+Enter 换行"
          onChange={(event) => setDraft(event.target.value)}
          onKeyDown={(event) => {
            if (event.key === 'Enter' && !event.shiftKey && !event.nativeEvent.isComposing) {
              event.preventDefault()
              submit()
            }
          }}
        />
        {busy ? (
          <button type="button" className="button" onClick={() => running.current?.abort()}>
            停止
          </button>
        ) : (
          <button type="submit" className="button primary" disabled={!draft.trim() || !model}>
            发送
          </button>
        )}
      </form>
    </>
  )
}

function Gate() {
  const { session } = useSite()
  const [keys, setKeys] = useState<ApiKey[] | null>(null)
  const [error, setError] = useState('')
  const token = session?.token

  useEffect(() => {
    if (token) loadKeys(token).then(setKeys, (reason) => setError(messageOf(reason)))
  }, [token])

  if (session === null) {
    return (
      <p className="state">
        登录后才能使用操练场。<a className="button primary small" href={consolePaths.login}>去登录</a>
      </p>
    )
  }
  if (error) {
    return (
      <p className="state" role="alert">
        密钥读取失败：{error}
      </p>
    )
  }
  if (!keys) return <p className="state" role="status">正在读取你的密钥…</p>
  if (!keys.length) {
    return (
      <p className="state">
        你还没有可用的 API 密钥。先创建一个并选择分组，再回到这里。
        <a className="button primary small" href={consolePaths.keys}>
          去创建密钥
        </a>
      </p>
    )
  }
  return <Chat keys={keys} />
}

mount(
  <main className="page playground">
    <h1>操练场</h1>
    <p className="lede">
      用你自己的 API 密钥发送真实请求，费用从账户余额扣除，可在<a href={consolePaths.usage}>使用记录</a>查看。对话不会保存，刷新页面后清空。价格见
      <a href={pages.models}>模型广场</a>。
    </p>
    <Gate />
  </main>,
)
