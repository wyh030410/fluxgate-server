import { CNY_PER_USD } from '../lib/price.ts'
import { discountLabel, plazaDiscount } from '../lib/plaza.ts'
import { useSite } from '../session.tsx'
import { useRef } from 'react'
import { createPortal } from 'react-dom'

/** How to top up. Same wording as the desktop client's dialog (contact-developer.js): online payment is not offered. */
export const CONTACT = '请联系开发者 微信：wyh17808353591'

export function TopUp() {
  const dialog = useRef<HTMLDialogElement>(null)
  const discount = discountLabel(plazaDiscount(useSite().plaza))
  return (
    <>
      <button type="button" onClick={() => dialog.current?.showModal()}>
        充值
      </button>
      {createPortal(
        // The dialog itself has no padding, so a click whose target is the dialog is on the backdrop.
        <dialog
          ref={dialog}
          className="contactDialog"
          aria-labelledby="contact-text"
          aria-describedby="contact-rate"
          onClick={(event) => event.target === event.currentTarget && event.currentTarget.close()}
        >
          <div>
            <p id="contact-text">{CONTACT}</p>
            <p id="contact-rate">
              充值按 1 美元余额 = {CNY_PER_USD} 元人民币折算。{discount && `模型价格为${discount}。`}
            </p>
            <button type="button" onClick={() => dialog.current?.close()}>
              关闭
            </button>
          </div>
        </dialog>,
        document.body,
      )}
    </>
  )
}
