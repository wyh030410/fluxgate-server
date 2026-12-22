import { useEffect, useState } from 'react'
import { Copy } from '../components/Copy.tsx'
import { apiOrigin, consolePaths, pages, windowsClient } from '../lib/links.ts'
import { loadPlaza, sampleModels } from '../lib/plaza.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

function DownloadLink({ className }: { className?: string }) {
  return (
    <a className={className} href={windowsClient.href} download>
      下载 Windows 版
    </a>
  )
}

function Hero() {
  const { session, settings } = useSite()
  return (
    <section className="hero" id="download">
      <div className="beams" aria-hidden="true">
        <i />
        <i />
        <i />
      </div>
      <div className="heroInner">
        <h1>
          <span>Claude 对话</span> 与 API 接入
        </h1>
        <p className="lede">
          Fluxgate 是按用量计费的 Claude API 网关。把 API 密钥粘贴到 Windows 客户端即可对话，也可以接入 Claude Code 或自己的应用。
        </p>
        <div className="actions">
          <a className="button primary" href={pages.models}>
            查看模型与价格
          </a>
          <a className="button" href={pages.docs}>
            查看接入文档
          </a>
          <DownloadLink className="button" />
        </div>
        {!session && settings?.registration_enabled !== false && (
          <p>
            还没有账号？<a href={consolePaths.register}>注册 Fluxgate 账号</a>
          </p>
        )}
        <div className="release">
          <p>
            <strong>Windows {windowsClient.version}</strong>，支持 Windows 10/11 64 位。macOS 版即将推出。
          </p>
          <p>
            图片/视频创作功能已下线，历史素材仍可查看和打开。已安装 r1 或 r2 的用户可下载新版覆盖安装，原有会话和素材会保留。仅在使用 Git
            工作树和 PR 功能时需要安装 Git for Windows。
          </p>
          <details>
            <summary>校验安装包</summary>
            <p>大小：{windowsClient.size}。</p>
            <p>
              在下载目录打开 PowerShell，运行 <code>Get-FileHash .\{windowsClient.file} -Algorithm SHA256</code>。结果应与下方 SHA256 及
              <a href={windowsClient.checksums}>官方校验清单</a>一致。
            </p>
            <code className="hash">{windowsClient.sha256}</code>
            <p>
              此安装包未签名。Windows SmartScreen 可能提示“Windows 已保护你的电脑”或显示未知发布者。请先核对下载来源和校验值，如有差异请取消运行。确认来自官网且
              SHA256 一致后，如需继续且 Windows 提供该选项，可选择“更多信息”→“仍要运行”。无需更改系统保护设置。
            </p>
          </details>
        </div>
      </div>
      <div className="appMock" role="img" aria-label="Fluxgate 客户端界面示意图">
        <div className="appBar">
          <b>Fluxgate 客户端</b>
          <small>示意图</small>
        </div>
        <div className="appBody">
          <div className="appSide">
            <strong>＋ 新对话</strong>
            <span className="on">整理会议纪要</span>
            <span>解释一段代码</span>
            <span>翻译产品说明</span>
            <span>写一封邮件</span>
          </div>
          <div className="appMain">
            <p className="fromUser">帮我把这段会议记录整理成三条要点。</p>
            <p>
              好的，整理如下：
              <br />
              1. 确定了下季度的上线时间。
              <br />
              2. 设计稿周五前交付。
              <br />
              3. 测试环境由运维同事负责。
            </p>
            <span className="appInput">输入消息…</span>
          </div>
        </div>
      </div>
    </section>
  )
}

const FEATURES = [
  ['配置简单', '粘贴一次 API 密钥就能用，不用填写 Base URL。'],
  ['账户余额', '客户端显示账户余额，单位是美元。点「打开网页用量页」，在网页的使用记录页查看每次请求的明细。'],
  ['对话记录', '保留你的对话，方便接着上次的内容继续。'],
  ['同一个账号', 'macOS 版推出后，使用同一个账号和余额。'],
] as const

function Client() {
  return (
    <>
      <section className="section" id="steps">
        <h2>三步上手</h2>
        <ol className="cards three plain">
          <li>
            <h3>下载客户端</h3>
            <p>
              <DownloadLink />（{windowsClient.version}）。macOS 版即将推出。
            </p>
          </li>
          <li>
            <h3>用 API 密钥连接</h3>
            <p>
              在 <a href={consolePaths.keys}>API 密钥</a>页创建一把名称为 Fluxgate Agent 的密钥（已经有就用原来的；要选分组时选 Claude 模型所在的分组），复制后粘贴到客户端，点「连接」。
              <a href="/docs.html#desktop">查看步骤</a>
            </p>
          </li>
          <li>
            <h3>开始对话</h3>
            <p>选择 Claude 模型，直接开始对话。</p>
          </li>
        </ol>
      </section>
      <section className="section" id="features">
        <h2>客户端能做什么</h2>
        <div className="cards four">
          {FEATURES.map(([title, text]) => (
            <article key={title}>
              <h3>{title}</h3>
              <p>{text}</p>
            </article>
          ))}
        </div>
      </section>
    </>
  )
}

const EXAMPLES = [
  ['读长文档', '一份项目交付说明和几条想确认的问题。', '请它整理', '交付项、截止时间和对应原文小节，标出文档里没写清的地方。'],
  ['改代码', '一段 CSV 导入函数、带空行的输入和报错。', '请它写出', '一份修复建议和覆盖空行的回归测试草稿。'],
  ['拆解复杂问题', '两周上线期限、团队人手和三项功能的依赖。', '请它列出', '可先交付的范围、任务顺序和需要确认的风险。'],
] as const

const SCORES = [
  ['Claude Fable 5.2', 65, '2026 年 11 月 9 日', 'claude-fable-5-2', 'claude-fable-and-mythos-5-2'],
  ['Claude Opus 5.5', 59, '2026 年 9 月 22 日', 'claude-opus-5-5', 'claude-opus-5-5'],
  ['Claude Sonnet 5.5', 55, '2026 年 9 月 28 日', 'claude-sonnet-5-5', 'claude-sonnet-5-5'],
] as const

function Claude() {
  return (
    <section className="section" id="claude">
      <h2>用 Claude 做什么</h2>
      <div className="cards three">
        {EXAMPLES.map(([title, input, verb, output]) => (
          <article key={title}>
            <h3>{title}</h3>
            <p>
              <strong>给它</strong> {input}
            </p>
            <p>
              <strong>{verb}</strong> {output}
            </p>
          </article>
        ))}
      </div>
      <h3 className="subhead">第三方模型测评</h3>
      <p className="muted">
        Artificial Analysis Intelligence Index v5.0.2 综合了九项评测。下列指数分取自同一榜单，均使用 Max 推理档位及 Default Fallback
        设置，分数越高代表在该套测试中的综合表现越强。动态榜单核对于 2026 年 12 月 9 日，发布日期来自 Anthropic。
      </p>
      <ul className="cards three plain">
        {SCORES.map(([name, score, released, benchmark, announcement]) => (
          <li key={name}>
            <h3 className="score">
              {name} <b>{score} 分</b>
            </h3>
            <p>发布于 {released}</p>
            <p className="inlineLinks">
              <a href={`https://artificialanalysis.ai/models/${benchmark}`} aria-label={`${name} 测评数据`}>
                测评数据
              </a>
              <a href={`https://www.anthropic.com/${announcement}`} aria-label={`${name} 官方发布`}>
                官方发布
              </a>
            </p>
          </li>
        ))}
      </ul>
      <p className="inlineLinks">
        <a href="https://artificialanalysis.ai/leaderboards/models">完整榜单</a>
        <a href="https://artificialanalysis.ai/methodology/intelligence-benchmarking">测评方法</a>
        <a href="https://platform.claude.com/docs/en/models/overview">Anthropic 模型目录</a>
      </p>
      <p className="muted">
        分数反映第三方测试环境下的表现。Fluxgate 的模型与价格请查看<a href={pages.models}>模型广场</a>，实际可选型号以登录后为准。
      </p>
    </section>
  )
}

function Developers() {
  const { session } = useSite()
  const [models, setModels] = useState<string[]>([])
  const [model, setModel] = useState('')
  const ready = session !== undefined
  const token = session?.token

  useEffect(() => {
    if (!ready) return
    // Only suggestions for the sample; the page works without them.
    loadPlaza(token).then(
      (plaza) => setModels(sampleModels(plaza)),
      () => undefined,
    )
  }, [ready, token])

  const chosen = model || models[0] || '模型名称'
  const snippet = `curl ${apiOrigin}/v1/chat/completions \\
  -H "Authorization: Bearer sk-你的密钥" \\
  -H "Content-Type: application/json" \\
  -d '{
    "model": "${chosen}",
    "messages": [{"role": "user", "content": "你好"}]
  }'`

  return (
    <section className="section split" id="dev">
      <div>
        <h2>一个账号，多处使用</h2>
        <p className="muted">客户端、网页控制台和 Claude Code / API 使用同一个 Fluxgate 账号和余额。需要在自己的程序里调用时，按下面三步接入。</p>
        <ol className="steps">
          <li>
            <h3>注册并登录</h3>
            <p>用邮箱注册，登录后进入控制台。</p>
          </li>
          <li>
            <h3>创建 API 密钥</h3>
            <p>
              在控制台的 <a href={consolePaths.keys}>API 密钥</a>页新建一个密钥。
            </p>
          </li>
          <li>
            <h3>替换接口地址</h3>
            <p>
              把接口地址改成 <code>{apiOrigin}/v1</code>，填入密钥。
            </p>
          </li>
        </ol>
        <p>
          <a href={pages.docs}>查看完整文档</a>
        </p>
      </div>
      <div className="codePanel">
        <div className="codeHead">
          <span>POST</span>
          <code>/v1/chat/completions</code>
          <Copy value={snippet} name="请求示例" />
        </div>
        <pre>{snippet}</pre>
        {models.length > 0 && (
          <div className="chips" role="group" aria-label="示例中的模型">
            {models.map((name) => (
              <button type="button" key={name} aria-pressed={name === chosen} onClick={() => setModel(name)}>
                {name}
              </button>
            ))}
          </div>
        )}
      </div>
    </section>
  )
}

function Faq() {
  return (
    <section className="section faq" id="faq">
      <h2>常见问题</h2>
      <details open>
        <summary>我的对话数据安全吗？</summary>
        <p>
          请求会经过 Fluxgate 转发到上游模型服务。请不要在对话里提交密码、密钥等敏感信息。如果对客户端对话记录的存储方式有疑问，可以通过公告或支持渠道联系我们。
        </p>
      </details>
      <details>
        <summary>怎么计费？</summary>
        <p>
          按实际使用的 token 计费，单位是美元 / 每百万 token，输入和输出价格不同。支持缓存的模型，缓存读取和缓存写入单独计价。具体价格见
          <a href={pages.models}>模型广场</a>，实际扣费以控制台的使用记录为准。
        </p>
      </details>
      <details>
        <summary>服务稳定吗？</summary>
        <p>我们会持续维护服务，但上游模型服务也可能出现波动或调整，因此无法保证任何时候都不中断。遇到问题可以通过公告或支持渠道联系我们。</p>
      </details>
      <details>
        <summary>客户端支持哪些系统？</summary>
        <p>
          Windows 版支持 Windows 10/11 64 位，可直接
          <DownloadLink />（{windowsClient.version}）。macOS 版即将推出。安装后<a href="/docs.html#desktop">粘贴 API 密钥</a>即可使用。
        </p>
      </details>
    </section>
  )
}

mount(
  <main>
    <Hero />
    <Client />
    <Claude />
    <Developers />
    <Faq />
  </main>,
)
