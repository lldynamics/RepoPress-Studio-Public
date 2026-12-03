'use strict';

// This document has an opaque sandbox origin and cannot access the paired editor.
(async () => {
  const output = document.querySelector('main');
  const source = decodeURIComponent(location.hash.slice(1));
  if (!source || source.length > 16000) { output.textContent = source; return; }
  const darkMedia = typeof matchMedia === 'function' ? matchMedia('(prefers-color-scheme: dark)') : null;
  let renderSeq = 0;
  async function renderDiagram() {
    try {
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        maxTextSize: 16000,
        suppressErrorRendering: true,
        theme: darkMedia?.matches ? 'dark' : 'default',
        flowchart: { htmlLabels: false }
      });
      const { svg } = await mermaid.render('diagram-' + (++renderSeq), source);
      output.innerHTML = svg;
    } catch {
      output.textContent = source;
    }
  }
  await renderDiagram();
  darkMedia?.addEventListener?.('change', () => { void renderDiagram(); });
})();
