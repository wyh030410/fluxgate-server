import { useState } from 'react'

export function Copy({ value, label = '复制', name }: { value: string; label?: string; name?: string }) {
  const [state, setState] = useState('')
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(value)
      setState('已复制')
    } catch {
      setState('请手动复制')
    }
    window.setTimeout(() => setState(''), 1600)
  }
  return (
    <button type="button" className="copy" onClick={copy} aria-label={name && !state ? `${label} ${name}` : undefined}>
      <span aria-live="polite">{state || label}</span>
    </button>
  )
}
