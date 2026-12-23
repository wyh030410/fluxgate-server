/**
 * What one US dollar of account credit costs, in yuan. This is the only place that says so: the yuan
 * prices, the top-up dialog and the docs all read it.
 *
 * PLACEHOLDER: null until the owner has named the number. tools/site-check fails until then.
 */
export const CNY_PER_USD: number | null = null

/** The same value as text. */
export const cnyRate = String(CNY_PER_USD ?? '待定')
