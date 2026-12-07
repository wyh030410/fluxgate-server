(() => {
  'use strict';
  const key = 'fluxgate-theme';
  const stored = localStorage.getItem(key) || 'system';
  const systemDark = () => matchMedia('(prefers-color-scheme: dark)').matches;
  function apply(mode) {
    const actual = mode === 'system' ? (systemDark() ? 'dark' : 'light') : mode;
    document.documentElement.dataset.theme = actual;
    document.documentElement.dataset.themePref = mode;
    document.querySelectorAll('button[data-theme-mode]').forEach((button) => {
      button.setAttribute('aria-pressed', String(button.dataset.themeMode === mode));
    });
    document.querySelectorAll('model-plaza').forEach((p) => p.setAttribute('theme', actual));
  }
  apply(stored);
  document.addEventListener('DOMContentLoaded', () => {
    document.querySelectorAll('button[data-theme-mode]').forEach((button) => {
      button.addEventListener('click', () => {
        localStorage.setItem(key, button.dataset.themeMode);
        apply(button.dataset.themeMode);
      });
    });
  });
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => { if ((localStorage.getItem(key) || 'system') === 'system') apply('system'); });
})();
