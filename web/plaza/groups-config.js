/* Edit labels here; pricing itself always comes from /api/pricing. */
window.FLUXGATE_GROUPS = {
  default: { title: '默认线路', source: '站点默认', stability: '标准', desc: '未指定分组时使用的公开线路。' },
  all: { title: '通用线路', source: '通用', stability: '标准', desc: '面向可见用户组开放。' }

  // Examples only — rename these keys to the operator's actual group names.
  // official: { title: '官转', source: '官方转发', stability: '高', desc: '示例：官方来源的转发线路。' },
  // pool: { title: '号池', source: '账号池', stability: '中', desc: '示例：共享账号池线路。' },
  // selfhost: { title: '自部署', source: '自部署', stability: '高', desc: '示例：自建上游线路。' },
  // promo: { title: '特价', source: '促销', stability: '按活动', desc: '示例：限时优惠线路。' }
};
