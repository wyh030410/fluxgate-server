(function () {
  'use strict';
  window.FLUXGATE_CATALOG = [
    { name: 'Haiku 5.5', id: 'claude-haiku-5-5', description: '最快，适合大批量的简单任务。', official: '$0.10 / $0.50', price: '¥0.20 / ¥1', cache: '¥0.02 / ¥0.25', extra: '完整输入超过 10 万 tokens 时，整笔按长档计价：输入 ¥1，输出 ¥5，缓存读 ¥0.10，缓存写 ¥1.25。' },
    { name: 'Sonnet 5.5', id: 'claude-sonnet-5-5', description: '速度和能力比较均衡，日常使用。', official: '$2 / $10', price: '¥4 / ¥20' },
    { name: 'Opus 5.5', id: 'claude-opus-5-5', description: '复杂推理和长任务。', official: '$4 / $20', price: '¥8 / ¥40', cache: '¥0.40 / ¥10' },
    { name: 'Fable 5.2', id: 'claude-fable-5-2', description: '目前最强的一档。', official: '$8 / $40', price: '¥16 / ¥80' },
    { name: 'Fable 5.1', id: 'claude-fable-5-1', description: '上一版 Fable。', official: '$10 / $50', price: '¥20 / ¥100' },
    { name: 'Fable 5', id: 'claude-fable-5', description: '更早的 Fable。', official: '$10 / $50', price: '¥20 / ¥100' },
    { name: 'Opus 5', id: 'claude-opus-5', description: '上一代 Opus。', official: '$5 / $25', price: '¥10 / ¥50' }
  ];
})();
