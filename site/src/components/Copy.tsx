import { useState } from 'react'

const TEXT = {
  zh: { label: '复制', done: '已复制', failed: '请手动复制' },
  en: { label: 'Copy', done: 'Copied', failed: 'Copy it by hand' },
} as const

interface CopyProps {
  value: string
  language?: keyof typeof TEXT
  label?: string
  name?: string
  className?: string
  /** For example to select the text, so that the user can copy it by hand. */
  onFailed?: () => void
}

export function Copy({ value, language = 'zh', label = TEXT[language].label, name, className = 'copy', onFailed }: CopyProps) {
  const [state, setState] = useState('')
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(value)
      setState(TEXT[language].done)
    } catch {
      setState(TEXT[language].failed)
      onFailed?.()
    }
    window.setTimeout(() => setState(''), 1600)
  }
  return (
    <button type="button" className={className} onClick={copy} aria-label={name && !state ? `${label} ${name}` : undefined}>
      <span aria-live="polite">{state || label}</span>
    </button>
  )
}
