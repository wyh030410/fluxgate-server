import { useEffect, useRef, useState, type PointerEvent } from 'react'

// The pixel pet. It stands at the bottom of the window, can be dragged, and falls back
// down. pet.png holds one row per mood in the order of MOODS, four frames of 60 x 74 pixels each.
const MOODS = ['idle', 'typing', 'work', 'alert', 'happy', 'sad', 'sleep', 'love', 'tea', 'twirl'] as const
type Mood = (typeof MOODS)[number]

const TEA_AFTER = 20_000
const SLEEP_AFTER = 60_000
const HIDDEN_KEY = 'fluxgate-pet'
/** Shorter movements are clicks. */
const DRAG_FROM = 5

function isHidden(): boolean {
  try {
    return localStorage.getItem(HIDDEN_KEY) === 'off'
  } catch {
    return false
  }
}

const TEXT = {
  zh: { hide: '隐藏桌宠', show: '叫出桌宠' },
  en: { hide: 'Hide the pet', show: 'Show the pet' },
} as const

export function Pet({ lines, language = 'zh' }: { lines: readonly string[]; language?: keyof typeof TEXT }) {
  const [hidden, setHidden] = useState(isHidden)
  const [mood, setMood] = useState<Mood>('idle')
  const [line, setLine] = useState('')
  /** The pet stands in the left half, so what it says must open to the right. */
  const [left, setLeft] = useState(false)
  const [held, setHeld] = useState(false)
  const box = useRef<HTMLDivElement>(null)
  const timers = useRef<number[]>([])
  const pokes = useRef(0)
  const drag = useRef<{ x: number; y: number; left: number; moved: boolean } | null>(null)

  const later = (action: () => void, delay: number) => timers.current.push(window.setTimeout(action, delay))
  const clear = () => {
    timers.current.forEach(window.clearTimeout)
    timers.current = []
  }
  const rest = () => {
    clear()
    setMood('idle')
    setLine('')
    later(() => setMood('tea'), TEA_AFTER)
    later(() => setMood('idle'), TEA_AFTER + 8000)
    later(() => setMood('sleep'), SLEEP_AFTER)
  }
  const react = (next: Mood, duration: number) => {
    clear()
    setMood(next)
    later(rest, duration)
  }

  useEffect(() => {
    if (hidden) return
    rest()
    const typing = () => {
      setLine('')
      react('typing', 1500)
    }
    const copied = (event: MouseEvent) => {
      if (event.target instanceof Element && event.target.closest('.copy')) react('happy', 2560)
    }
    const fit = () => {
      // Until it is dragged, the pet keeps its place at the right edge by itself.
      if (box.current?.style.left) move(box.current.offsetLeft)
    }
    document.addEventListener('input', typing)
    document.addEventListener('click', copied)
    window.addEventListener('resize', fit)
    return () => {
      clear()
      document.removeEventListener('input', typing)
      document.removeEventListener('click', copied)
      window.removeEventListener('resize', fit)
    }
  }, [hidden])

  const toggle = (hide: boolean) => {
    setHidden(hide)
    try {
      if (hide) localStorage.setItem(HIDDEN_KEY, 'off')
      else localStorage.removeItem(HIDDEN_KEY)
    } catch {
      // Storage may be blocked; the choice still applies to this page.
    }
  }

  /** Keeps the pet inside the window. */
  const move = (left: number) => {
    const element = box.current!
    const room = document.documentElement.clientWidth - element.offsetWidth
    element.style.left = `${Math.max(0, Math.min(room, left))}px`
    element.style.right = 'auto'
  }

  const grab = (event: PointerEvent) => {
    if (event.button) return
    event.currentTarget.setPointerCapture(event.pointerId)
    drag.current = { x: event.clientX, y: event.clientY, left: box.current!.offsetLeft, moved: false }
  }
  const pull = (event: PointerEvent) => {
    const from = drag.current
    if (!from) return
    const [x, y] = [event.clientX - from.x, event.clientY - from.y]
    if (!from.moved) {
      if (Math.hypot(x, y) < DRAG_FROM) return
      from.moved = true
      clear()
      setLine('')
      setMood('alert')
      setHeld(true)
    }
    move(from.left + x)
    const lift = Math.min(0, Math.max(box.current!.offsetHeight - window.innerHeight, y))
    box.current!.style.transform = `translateY(${lift}px)`
  }
  const release = () => {
    const from = drag.current
    drag.current = null
    if (!from?.moved) return
    setHeld(false)
    box.current!.style.transform = ''
    react('happy', 2560)
  }
  const poke = () => {
    // The click that ends a drag comes after pointerup, when the pet is already happy.
    if (mood === 'happy' && !line) return
    const count = pokes.current++
    react(count % 2 ? 'twirl' : 'love', count % 2 ? 2560 : 3200)
    setLeft(box.current!.offsetLeft + box.current!.offsetWidth / 2 < document.documentElement.clientWidth / 2)
    setLine(lines[count % lines.length]!)
  }

  if (hidden) {
    return (
      <button type="button" className="petShow" onClick={() => toggle(false)}>
        {TEXT[language].show}
      </button>
    )
  }
  return (
    <div className={held ? 'pet held' : 'pet'} ref={box}>
      {/* Decoration only: whatever it says is on the page as well. */}
      <div className="petBody" aria-hidden="true">
        {line && <p className={left ? 'petLine left' : 'petLine'}>{line}</p>}
        <div className={`petSprite ${mood}`} data-mood={mood} />
        <div className="petTouch" onPointerDown={grab} onPointerMove={pull} onPointerUp={release} onPointerCancel={release} onClick={poke} />
      </div>
      <button type="button" className="petHide" aria-label={TEXT[language].hide} title={TEXT[language].hide} onClick={() => toggle(true)}>
        ×
      </button>
    </div>
  )
}
