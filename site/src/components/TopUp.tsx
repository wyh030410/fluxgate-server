import { useRef } from 'react'
import { createPortal } from 'react-dom'

export const WECHAT = 'wyh17808353591'

/** How to top up. Same wording as the desktop client's dialog (contact-developer.js): online payment is not offered. */
export const CONTACT = `请联系开发者 微信：${WECHAT}`

export function TopUp() {
  const dialog = useRef<HTMLDialogElement>(null)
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
          onClick={(event) => event.target === event.currentTarget && event.currentTarget.close()}
        >
          <div>
            <p id="contact-text">{CONTACT}</p>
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
