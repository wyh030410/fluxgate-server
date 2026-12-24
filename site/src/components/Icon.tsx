import type { ICONS } from './icons.ts'

/** A pixel picture beside a text that says the same. */
export const Icon = ({ name }: { name: (typeof ICONS)[number] }) => <span className={`icon icon-${name}`} aria-hidden="true" />

/** The pet beside a message about loading or an error. */
export const Mascot = ({ mood }: { mood: 'work' | 'sad' | 'sleep' }) => <span className={`mascot petSprite ${mood}`} aria-hidden="true" />
