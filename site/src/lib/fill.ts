const ENTITIES: Record<string, string> = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }
const escapeHtml = (text: string) => text.replace(/[&<>"']/g, (character) => ENTITIES[character]!)

/** Replaces each {{name}} in `html` with its value, shown exactly as written. */
export function fill(html: string, values: Record<string, string>): string {
  // The replacement is a function because `$&` and `$$` have a meaning in a replacement string.
  return Object.entries(values).reduce((text, [name, value]) => text.replaceAll(`{{${name}}}`, () => escapeHtml(value)), html)
}
