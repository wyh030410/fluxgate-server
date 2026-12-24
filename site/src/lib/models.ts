// What the site says about single models. Prices never come from here, only from the model plaza.

/** Family, version and name of a model ID: claude-opus-4-5-20251101 is Claude Opus 4.5. Null when the ID has another form. */
export function parseModel(id: string): { family: Family; version: number; title: string } | null {
  const [, family, major, minor] = /^claude-(opus|sonnet|haiku|fable)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?$/.exec(id) ?? []
  if (!family) return null
  return {
    family: family as Family,
    version: Number(major) * 100 + Number(minor ?? 0),
    title: `Claude ${family[0]!.toUpperCase()}${family.slice(1)} ${minor ? `${major}.${minor}` : major}`,
  }
}

/** In the order in which models of the same version are listed. */
export const FAMILIES = ['opus', 'sonnet', 'haiku', 'fable'] as const
export type Family = (typeof FAMILIES)[number]

export const FAMILY_TEXT: Record<Family, string> = {
  fable: '适合最难的推理和长时间任务。',
  opus: '适合长时间写代码和处理专业文档。',
  sonnet: '速度和能力兼顾，适合日常使用。',
  haiku: '反应最快，适合分类、提取这类量大的活。',
}

/** The models Anthropic lists as its latest: platform.claude.com/docs/en/models/overview, read on 2026-12-24. */
export const LATEST: readonly string[] = ['claude-fable-5-2', 'claude-opus-5-6', 'claude-sonnet-5-6', 'claude-haiku-5-5']

/** The models shown large, each with its picture. One that the plaza does not list is shown as not on sale. */
export const FEATURED = [
  { id: 'claude-fable-5-2', family: 'fable', badge: '旗舰' },
  { id: 'claude-opus-5-6', family: 'opus', badge: '最新' },
  { id: 'claude-sonnet-5-6', family: 'sonnet', badge: '最新' },
] as const

// Test results. Each number was read at its source on CHECKED; change them together and keep the sources.
export const CHECKED = '2026 年 12 月 24 日'

export interface Score {
  model: string
  score: number
  /** Results of Claude models are drawn in colour, the others in grey. */
  claude?: true
}

/** The first five of artificialanalysis.ai/leaderboards/models (Intelligence Index v5.1), highest effort of each model. */
export const INTELLIGENCE: readonly Score[] = [
  { model: 'Claude Opus 5.6', score: 65, claude: true },
  { model: 'Claude Fable 5.2', score: 62, claude: true },
  { model: 'GPT-6.3 Astra', score: 61 },
  { model: 'Gemini 4 Neon', score: 59 },
  { model: 'Claude Sonnet 5.6', score: 59, claude: true },
]

const results = (opus: number, fable: number, sonnet: number, astra: number, neon: number): readonly Score[] => [
  { model: 'Claude Opus 5.6', score: opus, claude: true },
  { model: 'Claude Fable 5.2', score: fable, claude: true },
  { model: 'Claude Sonnet 5.6', score: sonnet, claude: true },
  { model: 'GPT-6.3 Astra', score: astra },
  { model: 'Gemini 4 Neon', score: neon },
]

/** A test in the same tables in which another model is ahead of every Claude model: 71.0% to 63.0%. */
export const BEHIND = { test: 'AutomationBench 1.5', first: 'Gemini 4 Neon' }

/** From the tables in anthropic.com/claude-opus-5-6, in percent. */
export const TASKS = [
  { name: '写代码', test: 'FrontierCode 2.0 Main', scores: results(57.6, 50.2, 52.1, 44.1, 46.2) },
  { name: '在终端里完成任务', test: 'Terminal-Bench 4.1', scores: results(73.0, 68.0, 67.9, 67.3, 65.2) },
  { name: '科研任务', test: 'Terminal-Bench-Science 0.1', scores: results(79.3, 74.6, 74.9, 78.9, 70.5) },
  { name: '医疗问答', test: 'HealthBench Professional（AA，原始分）', scores: results(76.7, 71.1, 76.1, 72.0, 75.1) },
] as const
