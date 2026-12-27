import { BEHIND, CHECKED, INTELLIGENCE, TASKS, type Score } from '../lib/models.ts'

/** Bars from zero with every value written out, so the table is the chart. */
function Bars({ caption, scores, unit = '' }: { caption: string; scores: readonly Score[]; unit?: string }) {
  return (
    <table className="bars">
      <caption>{caption}</caption>
      <tbody>
        {scores.map(({ model, score, claude }) => (
          <tr key={model} className={claude ? 'claude' : undefined}>
            <th scope="row">{model}</th>
            <td>
              <div>
                <span className="barTrack" aria-hidden="true">
                  <i style={{ width: `${score}%` }} />
                </span>
                <b>
                  {unit ? score.toFixed(1) : score}
                  {unit}
                </b>
              </div>
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}

/** `folded` puts the four tasks into a closed element. */
export function Benchmarks({ folded = false }: { folded?: boolean }) {
  const tasks = (
    <div className="benchTasks">
      {TASKS.map(({ name, test, scores }) => (
        <article key={test}>
          <h3>{name}</h3>
          <Bars caption={test} scores={scores} unit="%" />
        </article>
      ))}
    </div>
  )
  return (
    <>
      <div className="benchMain">
        <div>
          <h3>综合智能指数</h3>
          <p className="muted">
            第三方机构 Artificial Analysis 用多项测试算出的总分。排行榜前五名里，三个是 Claude。
          </p>
        </div>
        <Bars caption="Artificial Analysis Intelligence Index v5.1" scores={INTELLIGENCE} />
      </div>
      {folded ? (
        <details className="fold">
          <summary>看四项具体测试</summary>
          {tasks}
        </details>
      ) : (
        tasks
      )}
      <p className="note">
        综合智能指数来自 <a href="https://artificialanalysis.ai/leaderboards/models" rel="noreferrer">Artificial Analysis 排行榜</a>，下面四项来自{' '}
        <a href="https://www.anthropic.com/claude-opus-5-6" rel="noreferrer">Anthropic 公布的对比表</a>，核对于 {CHECKED}。分数取各模型公布的较高推理强度，强度调低时会低一些。这里只选了四项，也有 Claude 不是第一的测试，比如 {BEHIND.test} 的第一名是 {BEHIND.first}。
      </p>
    </>
  )
}
