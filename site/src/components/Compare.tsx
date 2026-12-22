import { useEffect, useRef } from 'react'
import { compareRows, type Offer } from '../lib/plaza.ts'

interface Props {
  offers: Offer[]
  onRemove: (key: string) => void
  onClose: () => void
}

export function Compare({ offers, onRemove, onClose }: Props) {
  const dialog = useRef<HTMLDialogElement>(null)
  useEffect(() => {
    const element = dialog.current
    element?.showModal()
    return () => element?.close()
  }, [])

  return (
    <dialog ref={dialog} className="compare" aria-labelledby="compare-title" onCancel={(event) => {
      event.preventDefault()
      onClose()
    }}>
      <div className="compareHead">
        <h2 id="compare-title">模型对比</h2>
        <span className="muted">标色的是该行最低价</span>
        <button type="button" className="button small" onClick={onClose}>
          关闭
        </button>
      </div>
      <div className="scrollX" tabIndex={0} role="region" aria-label="对比表格，可横向滚动">
        <table>
          <thead>
            <tr>
              <th scope="col">项目</th>
              {offers.map(({ key, model, group }) => (
                <th scope="col" key={key}>
                  <code>{model.name}</code>
                  <span className="muted">{group.name}</span>
                  <button type="button" className="textButton" onClick={() => onRemove(key)} aria-label={`移除 ${model.name}（${group.name}）`}>
                    移除
                  </button>
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {compareRows(offers).map((row) => (
              <tr key={row.label}>
                <th scope="row">{row.label}</th>
                {row.cells.map((cell, index) => (
                  <td key={offers[index]!.key} className={row.best.includes(index) ? 'best' : undefined}>
                    {cell ?? '—'}
                  </td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </dialog>
  )
}
