import { useState, type CSSProperties } from 'react'
import { GLYPH_HEIGHT, GLYPHS, HEADLINE } from './headlineGlyphs.ts'

/** Where the sparks of a touched character fly, in pixels of the drawing. */
const SPARKS = [[-9, -9], [8, -11], [12, -3], [-12, -2]]

function Glyph({ char, order, accent }: { char: string; order: number; accent: boolean }) {
  // Set by a touch and cleared when the jump ends, so a quick pass of the pointer still plays all of it.
  const [hop, setHop] = useState(false)
  const [width, path] = GLYPHS[char]!
  const start = () => setHop(true)
  return (
    <span className={`glyph${accent ? ' accent' : ''}${hop ? ' hop' : ''}`} style={{ '--order': order } as CSSProperties} onPointerEnter={start} onPointerDown={start}>
      <svg viewBox={`0 0 ${width} ${GLYPH_HEIGHT}`} style={{ width: `${width / GLYPH_HEIGHT}em` }} onAnimationEnd={(event) => event.target === event.currentTarget && setHop(false)}>
        <path className="shade" d={path} transform="translate(1 2)" />
        <path d={path} />
        {hop && SPARKS.map(([x, y], i) => <rect key={i} x={width / 2 - 1} y="8" width="2" height="2" style={{ '--x': `${x}px`, '--y': `${y}px` } as CSSProperties} />)}
      </svg>
    </span>
  )
}

/** The headline in pixels: typed when the page opens, and every character jumps when it is touched. */
export function Headline() {
  let order = 0
  return (
    <h1 className="headline" aria-label={HEADLINE.join('')}>
      {HEADLINE.map((line, i) => (
        <span className="line" aria-hidden="true" key={line}>
          {[...line].map((char, k) =>
            char === ' ' ? <span className="gap" key={k} /> : <Glyph key={k} char={char} order={order++} accent={/[a-z]/i.test(char)} />,
          )}
          {i === HEADLINE.length - 1 && <span className="caret" />}
        </span>
      ))}
    </h1>
  )
}
