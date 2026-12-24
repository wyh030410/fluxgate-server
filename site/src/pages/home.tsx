import { useState } from 'react'
import { ClientDownload, useClientRelease } from '../components/ClientDownload.tsx'
import { Copy } from '../components/Copy.tsx'
import { useDiscountDescription } from '../description.ts'
import { apiOrigin, consolePaths, pages } from '../lib/links.ts'
import { discountLabel, plazaDiscount, sampleModels } from '../lib/plaza.ts'
import { CNY_PER_USD } from '../lib/price.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

function Hero() {
  const { session, settings, plaza } = useSite()
  const discount = discountLabel(plazaDiscount(plaza))
  useDiscountDescription(discount)
  const [label, href] = session
    ? ['创建 API 密钥', consolePaths.keys]
    : settings?.registration_enabled === false
      ? ['登录', consolePaths.login]
      : ['注册账号', consolePaths.register]
  return (
    <section className="hero">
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
          Fluxgate 是按用量计费的 Claude API 网关。注册后创建一把 API 密钥，就可以在网页操练场里对话，也可以接入 Claude Code、Cherry Studio 或自己的应用。
        </p>
        {discount && (
          <p className="heroDiscount">
            全部模型<strong>{discount}</strong>，按 1 美元余额 = {CNY_PER_USD} 元人民币折算。
          </p>
        )}
        <div className="actions">
          <a className="button primary" href={href}>
            {label}
          </a>
          <a className="button" href={pages.models}>
            查看模型与价格
          </a>
          <a className="button" href={pages.docs}>
            查看接入文档
          </a>
        </div>
      </div>
      <div className="appMock" role="img" aria-label="操练场界面示意图">
        <div className="appBar">
          <b>操练场</b>
          <small>示意图</small>
        </div>
        <div className="appBody">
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
    </section>
  )
}

function Steps() {
  return (
    <section className="section" id="steps">
      <h2>三步上手</h2>
      <ol className="cards three plain">
        <li>
          <h3>注册账号</h3>
          <p>
            用邮箱<a href={consolePaths.register}>注册</a>，已有账号就直接<a href={consolePaths.login}>登录</a>。
          </p>
        </li>
        <li>
          <h3>创建 API 密钥</h3>
          <p>
            在控制台的 <a href={consolePaths.keys}>API 密钥</a>页新建一把密钥，分组选 Claude 模型所在的分组。
          </p>
        </li>
        <li>
          <h3>开始使用</h3>
          <p>
            在<a href={pages.playground}>操练场</a>选择密钥和模型，直接对话。也可以把密钥填进 <a href="/docs.html#claude">Claude Code</a> 或{' '}
            <a href="/docs.html#cherry">Cherry Studio</a>。
          </p>
        </li>
      </ol>
    </section>
  )
}

function Client() {
  const release = useClientRelease()
  return release && <ClientDownload release={release} id="client" className="section" />
}

const EXAMPLES = [
  ['读长文档', '一份项目交付说明和几条想确认的问题。', '请它整理', '交付项、截止时间和对应原文小节，标出文档里没写清的地方。'],
  ['改代码', '一段 CSV 导入函数、带空行的输入和报错。', '请它写出', '一份修复建议和覆盖空行的回归测试草稿。'],
  ['拆解复杂问题', '两周上线期限、团队人手和三项功能的依赖。', '请它列出', '可先交付的范围、任务顺序和需要确认的风险。'],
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
    </section>
  )
}

function Developers() {
  const { plaza } = useSite()
  const [model, setModel] = useState('')
  // Only suggestions for the sample; the page works without them.
  const models = plaza ? sampleModels(plaza) : []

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
        <p className="muted">操练场、控制台和 Claude Code / API 使用同一个 Fluxgate 账号和余额。</p>
        <p>
          在自己的程序里调用时，把接口地址改成 <code>{apiOrigin}/v1</code>，再填入 API 密钥。
        </p>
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
  const discount = discountLabel(plazaDiscount(useSite().plaza))
  return (
    <section className="section faq" id="faq">
      <h2>常见问题</h2>
      <details open>
        <summary>我的对话数据安全吗？</summary>
        <p>
          请求会经过 Fluxgate 转发到上游模型服务。请不要在对话里提交密码、密钥等敏感信息。操练场不保存对话，刷新页面后清空。
        </p>
      </details>
      <details>
        <summary>怎么计费？</summary>
        <p>
          按实际使用的 token 计费，单位是美元 / 每百万 token，输入和输出价格不同。支持缓存的模型，缓存读取和缓存写入单独计价。
          {discount && `全部模型${discount}。`}人民币价按 1 美元余额 = {CNY_PER_USD} 元人民币折算。具体价格见
          <a href={pages.models}>模型广场</a>，实际扣费以控制台的使用记录为准。
        </p>
      </details>
      <details>
        <summary>服务稳定吗？</summary>
        <p>我们会持续维护服务，但上游模型服务也可能出现波动或调整，因此无法保证任何时候都不中断。遇到问题可以通过公告或支持渠道联系我们。</p>
      </details>
    </section>
  )
}

mount(
  <main>
    <Hero />
    <Steps />
    <Client />
    <Claude />
    <Developers />
    <Faq />
  </main>,
)
