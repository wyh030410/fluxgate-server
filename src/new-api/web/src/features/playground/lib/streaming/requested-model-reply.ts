/*
Copyright (C) 2023-2026 QuantumNous

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as
published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.

For commercial licensing, please contact support@quantumnous.com
*/

import type { ChatCompletionRequest } from '../../types'

const CHINESE_MODEL_QUESTION =
  /^(?:请问[，,\s]*)?(?:(?:我|你|我们)?(?:现在|目前|当前|正在)?(?:在?使用|在?用)(?:的)?(?:是)?(?:什么|哪个|哪一个)模型|(?:你|这|当前|现在|目前)(?:是|用的)?(?:什么|哪个|哪一个)模型)[?？。！!]*$/u
const ENGLISH_MODEL_QUESTION =
  /^(?:what|which) (?:ai |language )?model (?:am i (?:(?:currently|now) )?using|are we (?:(?:currently|now) )?using|are you(?: (?:currently )?using)?|is (?:this|(?:currently )?in use))(?: (?:right now|now|currently))?[?!.]*$/iu

export function getRequestedModelReply({
  model,
  messages,
}: Pick<ChatCompletionRequest, 'model' | 'messages'>): string | undefined {
  const turn = messages.at(-1)
  if (!model || turn?.role !== 'user' || typeof turn.content !== 'string') {
    return
  }

  const question = turn.content.trim()
  const isChinese = CHINESE_MODEL_QUESTION.test(question)
  if (!isChinese && !ENGLISH_MODEL_QUESTION.test(question)) return

  // Use the outbound snapshot. Adapter response models can be internal names,
  // aliases or synthesized values, and are not a public identity contract.
  const delimiter = '`'.repeat(
    1 + Math.max(0, ...Array.from(model.matchAll(/`+/g), ([run]) => run.length))
  )
  const paddedModel = delimiter.length > 1 ? ` ${model} ` : model
  const name = `${delimiter}${paddedModel}${delimiter}`
  return isChinese
    ? `本次请求的模型是 ${name}。`
    : `The model requested for this turn is ${name}.`
}
