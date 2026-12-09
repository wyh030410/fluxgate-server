(() => {
  'use strict';

  const languageKey = 'fluxgate-docs-lang';
  const search = document.getElementById('search');
  const languageButton = document.getElementById('lang');
  const chinese = document.getElementById('zh-doc');
  const english = document.getElementById('en-doc');

  function groupSections(container) {
    const nodes = [...container.children];
    let section = null;

    for (const node of nodes) {
      if (node.tagName === 'H2') {
        section = document.createElement('section');
        section.className = 'doc-section';
        container.insertBefore(section, node);
      }
      if (section) section.appendChild(node);
    }
  }

  function clearMarks(section) {
    section.querySelectorAll('mark.match').forEach((mark) => {
      mark.replaceWith(document.createTextNode(mark.textContent));
    });
    section.normalize();
  }

  function highlight(section, query) {
    if (!query) return;
    const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
    const textNodes = [];

    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (node.parentElement.closest('script, style')) continue;
      textNodes.push(node);
    }

    textNodes.forEach((node) => {
      const text = node.nodeValue;
      const lower = text.toLowerCase();
      let index = lower.indexOf(query);
      if (index < 0) return;

      const fragment = document.createDocumentFragment();
      let start = 0;
      while (index >= 0) {
        fragment.append(document.createTextNode(text.slice(start, index)));
        const mark = document.createElement('mark');
        mark.className = 'match';
        mark.textContent = text.slice(index, index + query.length);
        fragment.append(mark);
        start = index + query.length;
        index = lower.indexOf(query, start);
      }
      fragment.append(document.createTextNode(text.slice(start)));
      node.replaceWith(fragment);
    });
  }

  function filter() {
    const query = search ? search.value.trim().toLowerCase() : '';
    const active = english.classList.contains('hidden') ? chinese : english;

    active.querySelectorAll('.doc-section').forEach((section) => {
      clearMarks(section);
      const matches = !query || section.textContent.toLowerCase().includes(query);
      section.classList.toggle('hidden', !matches);
      if (matches) highlight(section, query);
    });
  }

  function setLanguage(language) {
    const showEnglish = language === 'en';
    chinese.classList.toggle('hidden', showEnglish);
    english.classList.toggle('hidden', !showEnglish);
    document.documentElement.lang = showEnglish ? 'en' : 'zh-CN';
    if (languageButton) languageButton.textContent = showEnglish ? '中文' : 'EN';
    localStorage.setItem(languageKey, language);
    filter();
  }

  function revealSection(hash) {
    const heading = document.getElementById(hash.slice(1));
    const section = heading?.closest('.doc-section');
    if (!section) return;

    if (section.classList.contains('hidden') && search) search.value = '';
    setLanguage(chinese.contains(section) ? 'zh' : 'en');
  }

  document.addEventListener('click', (event) => {
    const anchor = event.target.closest('a[href^="#"]');
    if (anchor) revealSection(anchor.hash);

    const button = event.target.closest('.code button');
    if (!button) return;
    const source = button.parentElement.querySelector('pre');
    const label = button.textContent;
    const done = () => {
      button.textContent = button.dataset.ok || 'Copied';
      setTimeout(() => { button.textContent = label; }, 1400);
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(source.textContent).then(done, () => {});
    }
  });

  groupSections(chinese);
  groupSections(english);
  setLanguage(localStorage.getItem(languageKey) || 'zh');
  if (location.hash) {
    revealSection(location.hash);
    document.getElementById(location.hash.slice(1))?.scrollIntoView();
  }
  window.addEventListener('hashchange', () => {
    revealSection(location.hash);
    document.getElementById(location.hash.slice(1))?.scrollIntoView();
  });
  if (search) search.addEventListener('input', filter);
  if (languageButton) languageButton.addEventListener('click', () => {
    setLanguage(english.classList.contains('hidden') ? 'en' : 'zh');
  });
})();
