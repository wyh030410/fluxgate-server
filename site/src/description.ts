import { useEffect } from 'react'

/** Adds the discount to the page's meta description. The HTML file cannot say it: the multiplier is set in sub2api. */
export function useDiscountDescription(discount: string | null) {
  useEffect(() => {
    const meta = document.querySelector<HTMLMetaElement>('meta[name="description"]')
    if (!meta || !discount) return
    const original = meta.content
    meta.content = `${original}价格为${discount}。`
    return () => {
      meta.content = original
    }
  }, [discount])
}
