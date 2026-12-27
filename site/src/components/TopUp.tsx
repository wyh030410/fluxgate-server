import { CNY_PER_USD } from '../lib/price.ts'
import { useSite } from '../session.tsx'
import { useId, useRef } from 'react'
import { createPortal } from 'react-dom'
import { Copy } from './Copy.tsx'

const WECHAT = 'wyh17808353591'
/** How to top up. Online payment is not offered. */
export const CONTACT = `请联系开发者 微信：${WECHAT}`

const TEXT = {
  zh: {
    title: '充值：加开发者微信',
    add: '加微信',
    copyId: '复制微信号',
    send: '把这句话发过去',
    copyMessage: '复制这句话',
    rate: `${10 * CNY_PER_USD} 元 = 10 美元余额。`,
    close: '关闭',
  },
  en: {
    title: 'Top up: add the developer on WeChat',
    add: 'Add on WeChat',
    copyId: 'Copy the WeChat ID',
    send: 'Send this message',
    copyMessage: 'Copy the message',
    rate: `${10 * CNY_PER_USD} yuan = 10 US dollars of balance.`,
    close: 'Close',
  },
} as const
type Language = keyof typeof TEXT

/** Chinese in both languages: the developer reads it. The amount is always left to the customer. */
const message = (email = '____') => `你好，我要给 Fluxgate 充值。登录邮箱：${email}，金额：____ 元。`

function Row({ title, value, label, language }: { title: string; value: string; label: string; language: Language }) {
  const text = useRef<HTMLSpanElement>(null)
  return (
    <li>
      <b>{title}</b>
      <div>
        <span ref={text}>{value}</span>
        <Copy value={value} label={label} language={language} onFailed={() => window.getSelection()?.selectAllChildren(text.current!)} />
      </div>
    </li>
  )
}

export function TopUp({ label = '充值', language = 'zh', className }: { label?: string; language?: Language; className?: string }) {
  const dialog = useRef<HTMLDialogElement>(null)
  const id = useId()
  const email = useSite().session?.user.email
  const text = TEXT[language]
  return (
    <>
      <button type="button" className={className} onClick={() => dialog.current?.showModal()}>
        {label}
      </button>
      {createPortal(
        // The dialog itself has no padding, so a click whose target is the dialog is on the backdrop.
        <dialog
          ref={dialog}
          className="contactDialog"
          aria-labelledby={id}
          onClick={(event) => event.target === event.currentTarget && event.currentTarget.close()}
        >
          <div>
            <h2 id={id}>{text.title}</h2>
            <ol>
              <Row title={text.add} value={WECHAT} label={text.copyId} language={language} />
              <Row title={text.send} value={message(email || undefined)} label={text.copyMessage} language={language} />
            </ol>
            <p>{text.rate}</p>
            <button type="button" onClick={() => dialog.current?.close()}>
              {text.close}
            </button>
          </div>
        </dialog>,
        document.body,
      )}
    </>
  )
}
