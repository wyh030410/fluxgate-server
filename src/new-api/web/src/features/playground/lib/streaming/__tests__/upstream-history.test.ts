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

import { DEFAULT_CONFIG, DEFAULT_PARAMETER_ENABLED } from '../../../constants'
import type { Message } from '../../../types'
import { buildChatCompletionPayload } from '../payload-builder'

describe('upstream history', () => {
  it.each(['upstream error', 'unfinished response'])(
    'omits failed assistant content (%s) and keeps completed turns',
    (content) => {
      const messages: Message[] = [
        {
          key: '1',
          from: 'user',
          versions: [{ id: '1', content: 'question' }],
        },
        {
          key: '2',
          from: 'assistant',
          status: 'error',
          versions: [{ id: '2', content }],
        },
        {
          key: '3',
          from: 'assistant',
          status: 'complete',
          versions: [{ id: '3', content }],
        },
      ]
      const payload = buildChatCompletionPayload(
        messages,
        DEFAULT_CONFIG,
        DEFAULT_PARAMETER_ENABLED
      )
      expect(payload.messages).toEqual([
        { role: 'user', content: 'question' },
        { role: 'assistant', content },
      ])
    }
  )
})
