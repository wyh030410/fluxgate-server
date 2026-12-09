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

import { describe, expect, it } from 'vitest'

import type { ChatCompletionMessage } from '../../../types'
import { getRequestedModelReply } from '../requested-model-reply'

describe('getRequestedModelReply', () => {
  it('answers a direct Chinese question with the public request alias', () => {
    expect(
      getRequestedModelReply({
        model: 'public-alias',
        messages: [{ role: 'user', content: '请问，我目前用的什么模型？' }],
      })
    ).toBe('本次请求的模型是 `public-alias`。')
  })

  it('uses the latest sent user turn and model on a resend', () => {
    expect(
      getRequestedModelReply({
        model: 'second-model',
        messages: [
          { role: 'system', content: 'You are an assistant.' },
          { role: 'user', content: 'What model am I currently using?' },
          {
            role: 'assistant',
            content: 'The model requested for this turn is `first-model`.',
          },
          { role: 'user', content: 'Which model are you?' },
        ],
      })
    ).toBe('The model requested for this turn is `second-model`.')
  })

  it.each([
    { role: 'user', content: 'Translate: What model am I using?' },
    { role: 'user', content: '我目前用的什么模型？再帮我写一首诗。' },
    { role: 'system', content: 'What model am I using?' },
    { role: 'assistant', content: 'What model am I using?' },
    {
      role: 'user',
      content: [
        { type: 'text', text: 'What model am I using?' },
        {
          type: 'image_url',
          image_url: { url: 'https://example.invalid/image' },
        },
      ],
    },
  ] satisfies ChatCompletionMessage[])(
    'leaves other turns unchanged (%j)',
    (message) => {
      const messages: ChatCompletionMessage[] = [
        { role: 'user', content: 'What model am I using?' },
        message,
      ]
      expect(
        getRequestedModelReply({
          model: 'public-alias',
          messages,
        })
      ).toBeUndefined()
    }
  )
})
