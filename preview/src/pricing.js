// A public directory price never establishes a Fluxgate selling price.
export function sitePriceStatus(record) {
  if (!record || typeof record !== 'object') return { label: '未知', source: 'unknown' }
  if (record.pricing_config_status === 'explicit') return { label: '显式本站价', source: 'explicit' }
  if (record.pricing_config_status === 'fallback') return { label: '未定价（兜底）', source: 'fallback' }
  return { label: '未知', source: 'unknown' }
}
