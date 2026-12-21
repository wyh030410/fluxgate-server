// A public directory price never establishes a Fluxgate selling price.
export function sitePriceStatus(record) {
  if (!record || typeof record !== 'object') return { label: '未知', source: 'unknown' }
  if (record.pricing_config_status === 'explicit' && record.site_price == null) return { label: '未定价', source: 'explicit' }
  if (record.pricing_config_status === 'fallback' && record.fallback_source) return { label: '未定价', source: 'fallback', detail: record.fallback_source }
  if (record.pricing_config_status === 'explicit' && Number.isFinite(record.site_price)) return { label: `$${record.site_price}`, source: 'explicit' }
  return { label: '未知', source: 'unknown' }
}
