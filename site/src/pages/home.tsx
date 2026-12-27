import { useState } from 'react'
import { CLIENT_PET, ClientDownload, ClientLine, ClientSentence, ClientSteps, HeroButtons, MockTitle, TerminalWay, useClientRelease } from '../components/ClientDownload.tsx'
import { Copy } from '../components/Copy.tsx'
import { Benchmarks } from '../components/Benchmarks.tsx'
import { Featured } from '../components/Featured.tsx'
import { Headline } from '../components/Headline.tsx'
import { Icon } from '../components/Icon.tsx'
import { Pet } from '../components/Pet.tsx'
import { TopUp } from '../components/TopUp.tsx'
import { useDiscountDescription } from '../description.ts'
import { apiOrigin, consolePaths, pages } from '../lib/links.ts'
import { discountLabel, plazaDiscount, sampleModels } from '../lib/plaza.ts'
import { CNY_PER_USD } from '../lib/price.ts'
import { useLinkedSection, useReveal } from '../motion.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

const petLines = (start: string) => ['嗨，我是 Fluxgate 的桌宠！', start, '把我拎起来试试？', '想看价格，去模型广场逛逛。']

function Hero() {
  const release = useClientRelease()
  const { session, settings, plaza, plazaError } = useSite()
  const discount = discountLabel(plazaDiscount(plaza))
  useDiscountDescription(discount)
  const closed = settings?.registration_enabled === false
  return (
    <section className="hero">
      <div className="heroCopy">
        <Headline />
        <p className="lede">
          <strong>0 注入、0 掺水，纯血 Claude，无需 VPN。</strong>
          <ClientSentence>
            注册、充值后创建一把 API 密钥，填进 Claude Code 就能用。目前只支持 Claude Code，<a href="/docs.html#why">了解原因</a>。
          </ClientSentence>
        </p>
        {/* The row is there while the prices load, so that the buttons below do not move. */}
        {(discount || (!plaza && !plazaError)) && (
          <p className="heroDiscount">
            {discount ? (
              <>
                全部模型<strong>{discount}</strong>，按 1 美元余额 = {CNY_PER_USD} 元人民币折算。
              </>
            ) : (
              '\u00a0'
            )}
          </p>
        )}
        <div className="actions">
          <HeroButtons
            account={session ? ['进入控制台', consolePaths.dashboard] : closed ? ['登录', consolePaths.login] : ['注册账号', consolePaths.register]}
          />
        </div>
        <ClientLine />
        {session ? (
          !release && (
            <p className="prelaunch">
              已登录。<a href={consolePaths.keys}>创建 API 密钥</a>
            </p>
          )
        ) : (
          session === null &&
          !closed && (
            <p className="prelaunch">
              已有账号？<a href={consolePaths.login}>直接登录</a>
            </p>
          )
        )}
      </div>
      <div className="appMock" role="img" aria-label="对话示意图">
        <div className="appBar">
          <span className="dots">
            <i />
            <i />
            <i />
          </span>
          <b>
            <MockTitle />
          </b>
          <small>示意图</small>
        </div>
        <div className="appBody">
          <div className="appSide">
            <span className="appNew">＋ 新对话</span>
            <span className="on">整理会议纪要</span>
            <span>解释一段代码</span>
            <span>翻译产品说明</span>
            <span>写一封邮件</span>
            <span className="appBalance">
              账户余额 <b>$ 12.80</b>
            </span>
          </div>
          <div className="appMain">
            <span className="appModel">
              模型：Claude <i>切换</i>
            </span>
            <p className="fromUser">帮我把这段会议记录整理成三条要点。</p>
            <div className="botTurn">
              <span className="botFace">
                <Icon name="terminal" />
              </span>
              <div className="fromBot">
                <small>Claude</small>
                <p>好的，整理如下：</p>
                <p>1. 确定了下季度的上线时间。</p>
                <p>2. 设计稿周五前交付。</p>
                <p>3. 测试环境由运维同事负责。</p>
              </div>
            </div>
            <span className="appInput">
              <span>输入消息…</span>
              <b>发送</b>
            </span>
          </div>
        </div>
      </div>
      <div className="town" aria-hidden="true">
        <span className="cloud one" />
        <span className="cloud two" />
        <span className="cloud three" />
        <span className="train" />
      </div>
    </section>
  )
}

function Steps() {
  const release = useClientRelease()
  return (
    <section className="section" id="steps">
      <h2>四步上手</h2>
      <ol className="steps">
        <li>
          <Icon name="envelope" />
          <h3>注册账号</h3>
          <p>
            推荐用邮箱<a href={consolePaths.register}>注册</a>，Google 登录需要能访问 Google 的网络。已有账号就直接<a href={consolePaths.login}>登录</a>。
          </p>
        </li>
        <li>
          <Icon name="coin" />
          <h3>充值余额</h3>
          <p>
            加开发者微信，把准备好的话发过去。
            <TopUp label="查看微信号" />
          </p>
        </li>
        {release ? (
          <ClientSteps />
        ) : (
          <>
            <li>
              <Icon name="key" />
              <h3>创建 API 密钥</h3>
              <p>
                在控制台的 <a href={consolePaths.keys}>API 密钥</a>页新建一把密钥，分组选 Claude 模型所在的分组。
              </p>
            </li>
            <li>
              <Icon name="terminal" />
              <h3>开始使用</h3>
              <p>
                按<a href="/docs.html#claude">文档</a>把密钥填进 Claude Code，运行 <code>claude</code> 就能开始对话。
              </p>
            </li>
          </>
        )}
      </ol>
      {release && <TerminalWay />}
    </section>
  )
}

function Models() {
  const { plaza } = useSite()
  return (
    <section className="section" id="models">
      <h2>主推模型</h2>
      <Featured plaza={plaza} />
      <p>
        <a className="accentLink" href={pages.models}>
          查看全部模型和价格 →
        </a>
      </p>
    </section>
  )
}

function Bench() {
  return (
    <section className="section" id="bench">
      <h2>Claude 有多强</h2>
      <Benchmarks folded />
    </section>
  )
}

function Features() {
  const { plaza } = useSite()
  const discount = discountLabel(plazaDiscount(plaza))
  return (
    <section className="section" id="features">
      <h2>用 Fluxgate 能得到什么</h2>
      <div className="cards four">
        <article>
          <Icon name="coin" />
          <h3>用多少付多少</h3>
          <p>按实际使用的 token 计费，没有月费。</p>
          {discount && <span className="tag">全部模型{discount}</span>}
        </article>
        <article>
          <Icon name="price" />
          <h3>价格写清楚</h3>
          <p>
            <a href={pages.models}>模型广场</a>列出每个模型的价格，旁边就是官方价和人民币价。
          </p>
        </article>
        <article>
          <Icon name="receipt" />
          <h3>每次扣费可查</h3>
          <p>
            在控制台的<a href={consolePaths.usage}>使用记录</a>里，能看到每次请求的用量和实际扣费。
          </p>
        </article>
        <article>
          <Icon name="jar" />
          <h3>支持提示缓存</h3>
          <p>连续处理同一个项目时，重复的内容按更低的缓存读取价计费。</p>
        </article>
      </div>
    </section>
  )
}

function Client() {
  const release = useClientRelease()
  return release && <ClientDownload release={release} id="client" className="section" />
}

const EXAMPLES = [
  ['book', '读长文档', '一份项目交付说明和几条想确认的问题。', '请它整理', '交付项、截止时间和对应原文小节，标出文档里没写清的地方。'],
  ['wrench', '改代码', '一段 CSV 导入函数、带空行的输入和报错。', '请它写出', '一份修复建议和覆盖空行的回归测试草稿。'],
  ['puzzle', '拆解复杂问题', '两周上线期限、团队人手和三项功能的依赖。', '请它列出', '可先交付的范围、任务顺序和需要确认的风险。'],
] as const

function Claude() {
  return (
    <section className="section" id="claude">
      <h2>用 Claude 做什么</h2>
      <div className="cards three filled">
        {EXAMPLES.map(([icon, title, input, verb, output]) => (
          <article key={title}>
            <Icon name={icon} />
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
  const snippet = `$env:ANTHROPIC_BASE_URL = "${apiOrigin}"
$env:ANTHROPIC_AUTH_TOKEN = "sk-你的密钥"
$env:ANTHROPIC_MODEL = "${chosen}"

claude`

  return (
    <section className="section" id="dev">
      <h2>在终端里用 Claude Code</h2>
      <details className="fold">
        <summary>给开发者：看接入方法</summary>
        <div className="split">
          <div>
            <p className="muted">在 PowerShell 里设好地址、密钥和模型，再启动 Claude Code。</p>
            <ol className="numbered">
              <li>
                <h3>填接口地址</h3>
                <p>
                  填 <code>{apiOrigin}</code>，后面不要加 <code>/v1</code>。
                </p>
              </li>
              <li>
                <h3>填 API 密钥</h3>
                <p>
                  在控制台的 <a href={consolePaths.keys}>API 密钥</a>页创建，保留开头的 <code>sk-</code>。
                </p>
              </li>
              <li>
                <h3>选模型</h3>
                <p>点示例下面的模型名，示例会跟着换。</p>
              </li>
            </ol>
            <p>
              <a className="accentLink" href={pages.docs}>
                查看完整文档 →
              </a>
            </p>
          </div>
          <div className="codePanel">
            <div className="codeHead">
              <span>PowerShell</span>
              <code>Claude Code</code>
              <Copy value={snippet} name="接入示例" />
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
        </div>
      </details>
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
          请求会经过 Fluxgate 转发到上游模型服务。请不要在对话里提交密码、密钥等敏感信息。
        </p>
      </details>
      <details>
        <summary>为什么只支持 Claude Code？</summary>
        <p>
          一些一键检测网站会伪造请求头和会话 ID，可能导致大家共用的上游账号被停用。所以我们只接受来自 Claude Code 的请求，详见
          <a href="/docs.html#why">文档</a>。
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

function Home() {
  const release = useClientRelease()
  useLinkedSection()
  useReveal('.section > h2, .steps > li, .cards > *, .featured > *, .benchMain, .fold, .faq details')
  return (
    <main>
      <Hero />
      <Steps />
      <Client />
      <Claude />
      <Models />
      <Features />
      <Bench />
      <Faq />
      <Developers />
      <Pet lines={petLines(release ? CLIENT_PET : '注册、充值、建一把密钥，就能用了。')} />
    </main>
  )
}

mount(<Home />)
