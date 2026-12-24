import { useEffect, useLayoutEffect } from 'react'

/** Goes to the section named in the address once it is on the page: the browser looks before React renders it. */
export function useLinkedSection(id?: string) {
  useEffect(() => {
    const linked = location.hash.slice(1)
    if (linked && (!id || id === linked)) document.getElementById(linked)?.scrollIntoView()
  }, [id])
}

/** Lets the elements matching `selector` rise into place when they are first scrolled into view. */
export function useReveal(selector: string) {
  useLayoutEffect(() => {
    // Without the class, and with reduced motion, everything is simply visible.
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const observer = new IntersectionObserver(
      (entries) => {
        entries
          .filter((entry) => entry.isIntersecting)
          .forEach(({ target }, order) => {
            observer.unobserve(target)
            // Elements that come into view together follow one another.
            window.setTimeout(() => target.classList.add('revealed'), Math.min(order, 6) * 70)
          })
      },
      { rootMargin: '0px 0px -8% 0px', threshold: 0.12 },
    )
    const elements = document.querySelectorAll(selector)
    for (const element of elements) {
      element.classList.add('reveal')
      observer.observe(element)
    }
    return () => {
      observer.disconnect()
      for (const element of elements) element.classList.remove('reveal', 'revealed')
    }
  }, [selector])
}
