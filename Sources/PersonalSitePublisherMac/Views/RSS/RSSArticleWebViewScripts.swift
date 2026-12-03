import Foundation
import WebKit

@MainActor
enum RSSArticleWebViewScripts {
  static let contentWorld = WKContentWorld.world(name: "RepoPress.RSSReader")
  static let scriptMessageChannels = [
    "rssSelection", "rssProgress", "rssFind", "rssImageTap",
  ]

  static func makeConfiguration(
    messageHandler: any WKScriptMessageHandler
  ) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    for script in allUserScripts() {
      configuration.userContentController.addUserScript(script)
    }
    let messageTrampoline = WeakScriptMessageHandler(target: messageHandler)
    for channel in scriptMessageChannels {
      configuration.userContentController.add(
        messageTrampoline, contentWorld: contentWorld, name: channel)
    }
    return configuration
  }

  static func allUserScripts() -> [WKUserScript] {
    [
      makeSelectionScript(),
      makeSpeechHighlightScript(),
      makeReadingPreferencesScript(),
      makeCodeHighlightScript(),
      makeProgressScript(),
      makeImageLightboxScript(),
      makeFindInPageScript(),
      makeTOCNavigationScript(),
    ]
  }

  static func makeSelectionScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          const report = () => {
            const value = (window.getSelection()?.toString() || '').trim();
            window.webkit.messageHandlers.rssSelection.postMessage(value);
          };
          document.addEventListener('selectionchange', report);
          document.addEventListener('mouseup', report);
          const allowedColors = new Set(['amber', 'emerald', 'sapphire', 'coral', 'violet']);
          const normalizeColor = raw => allowedColors.has(String(raw || '').toLowerCase()) ? String(raw).toLowerCase() : 'amber';
          window.rssApplyHighlight = (text, id, color) => {
            if (!text || !id) return;
            const paletteColor = normalizeColor(color);
            const root = document.getElementById('rss-article-container') || document.body;
            const existing = [...root.querySelectorAll('mark.rss-highlight')].find(mark => mark.dataset.highlightId === id);
            if (existing) {
              existing.dataset.highlightColor = paletteColor;
              return;
            }
            const normalizedNeedle = String(text).replace(/\\s+/g, ' ').trim();
            if (!normalizedNeedle) return;

            const blockSelector = 'address,article,aside,blockquote,div,dl,fieldset,figcaption,figure,footer,form,h1,h2,h3,h4,h5,h6,header,li,main,nav,ol,p,pre,section,table,td,th,ul';
            const blockElement = node => node.parentElement?.closest(blockSelector) || null;
            const characters = [];
            const positions = [];
            let previousBlock = null;
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (!node.nodeValue || node.parentElement?.closest('mark.rss-highlight,script,style,noscript')) {
                continue;
              }
              const currentBlock = blockElement(node);
              if (
                previousBlock &&
                currentBlock &&
                previousBlock !== currentBlock &&
                characters.length > 0 &&
                characters[characters.length - 1] !== ' '
              ) {
                characters.push(' ');
                positions.push({ node, offset: 0 });
              }
              for (let offset = 0; offset < node.nodeValue.length; offset += 1) {
                const character = node.nodeValue[offset];
                if (/\\s/.test(character)) {
                  if (characters.length > 0 && characters[characters.length - 1] !== ' ') {
                    characters.push(' ');
                    positions.push({ node, offset });
                  }
                } else {
                  characters.push(character);
                  positions.push({ node, offset });
                }
              }
              previousBlock = currentBlock;
            }
            while (characters[0] === ' ') {
              characters.shift();
              positions.shift();
            }
            while (characters[characters.length - 1] === ' ') {
              characters.pop();
              positions.pop();
            }

            const normalizedText = characters.join('');
            const matchStart = normalizedText.indexOf(normalizedNeedle);
            if (matchStart < 0) return;
            const startPosition = positions[matchStart];
            const endPosition = positions[matchStart + normalizedNeedle.length - 1];
            if (!startPosition || !endPosition) return;

            const range = document.createRange();
            range.setStart(startPosition.node, startPosition.offset);
            range.setEnd(endPosition.node, endPosition.offset + 1);
            const mark = document.createElement('mark');
            mark.className = 'rss-highlight';
            mark.dataset.highlightId = id;
            mark.dataset.highlightColor = paletteColor;
            mark.appendChild(range.extractContents());
            range.insertNode(mark);
          };
          window.rssScrollToHighlight = (id, fallbackText, color) => {
            if (!id) return false;
            const root = document.getElementById('rss-article-container') || document.body;
            let target = [...root.querySelectorAll('mark.rss-highlight')].find(mark => mark.dataset.highlightId === id);
            if (!target && fallbackText) {
              window.rssApplyHighlight(fallbackText, id, color);
              target = [...root.querySelectorAll('mark.rss-highlight')].find(mark => mark.dataset.highlightId === id);
            }
            if (!target) return false;
            root.querySelectorAll('mark.rss-highlight-focused').forEach(node => node.classList.remove('rss-highlight-focused'));
            target.classList.add('rss-highlight-focused');
            const prefersReduced = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
            target.scrollIntoView({ behavior: prefersReduced ? 'auto' : 'smooth', block: 'center', inline: 'nearest' });
            window.setTimeout(() => { target.classList.remove('rss-highlight-focused'); }, 2200);
            return true;
          };
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeSpeechHighlightScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          const speechBlockSelector = 'address,article,aside,blockquote,div,dl,fieldset,figcaption,figure,footer,form,h1,h2,h3,h4,h5,h6,header,li,main,nav,ol,p,pre,section,table,td,th,ul';
          const removeSpeechMarks = () => {
            document.querySelectorAll('mark.rss-speech-highlight').forEach(mark => {
              const parent = mark.parentNode;
              if (!parent) return;
              while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
              parent.removeChild(mark);
              parent.normalize();
            });
          };
          const normalizedWhitespace = value => String(value || '').replace(/\\s+/g, ' ');
          window.rssApplySpeechHighlight = text => {
            removeSpeechMarks();
            const normalizedNeedle = normalizedWhitespace(text).trim();
            if (!normalizedNeedle) return;

            const root = document.getElementById('rss-article-body') || document.body;
            const characters = [];
            const positions = [];
            let previousBlock = null;
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (!node.nodeValue || node.parentElement?.closest('script,style,noscript')) {
                continue;
              }
              const currentBlock = node.parentElement?.closest(speechBlockSelector) || null;
              if (
                previousBlock &&
                currentBlock &&
                previousBlock !== currentBlock &&
                characters.length > 0 &&
                characters[characters.length - 1] !== ' '
              ) {
                characters.push(' ');
                positions.push({ node, offset: 0 });
              }
              for (let offset = 0; offset < node.nodeValue.length; offset += 1) {
                const character = node.nodeValue[offset];
                if (/\\s/.test(character)) {
                  if (characters.length > 0 && characters[characters.length - 1] !== ' ') {
                    characters.push(' ');
                    positions.push({ node, offset });
                  }
                } else {
                  characters.push(character);
                  positions.push({ node, offset });
                }
              }
              previousBlock = currentBlock;
            }
            while (characters[0] === ' ') {
              characters.shift();
              positions.shift();
            }
            while (characters[characters.length - 1] === ' ') {
              characters.pop();
              positions.pop();
            }

            const normalizedText = characters.join('');
            const matchStart = normalizedText.indexOf(normalizedNeedle);
            if (matchStart < 0) return;
            const startPosition = positions[matchStart];
            const endPosition = positions[matchStart + normalizedNeedle.length - 1];
            if (!startPosition || !endPosition) return;

            const range = document.createRange();
            range.setStart(startPosition.node, startPosition.offset);
            range.setEnd(endPosition.node, endPosition.offset + 1);
            const mark = document.createElement('mark');
            mark.className = 'rss-speech-highlight';
            mark.appendChild(range.extractContents());
            range.insertNode(mark);
            const viewportHeight = window.innerHeight || document.documentElement.clientHeight;
            const markRect = mark.getBoundingClientRect();
            if (markRect.top < 0 || markRect.bottom > viewportHeight) {
              mark.scrollIntoView({ behavior: 'auto', block: 'center', inline: 'nearest' });
            }
          };
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeReadingPreferencesScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          window.rssApplyReadingPreferences = (
            fontSize,
            lineSpacing,
            paragraphSpacing,
            fontFamily,
            textAlignment,
            codeHighlightTheme,
            readingTheme,
            background,
            foreground,
            secondaryForeground,
            link,
            colorScheme
          ) => {
            const root = document.documentElement;
            const normalizedFontSize = Math.min(24, Math.max(13, Number(fontSize) || 17));
            const normalizedLineSpacing = Math.min(2.10, Math.max(1.35, Number(lineSpacing) || 1.65));
            const normalizedParagraphSpacing = Math.min(1.40, Math.max(0.45, Number(paragraphSpacing) || 0.82));
            root.style.setProperty('--rss-font-size', String(normalizedFontSize) + 'px');
            root.style.setProperty('--rss-line-spacing', String(normalizedLineSpacing));
            root.style.setProperty('--rss-paragraph-spacing', String(normalizedParagraphSpacing) + 'em');
            root.style.setProperty('--rss-font-family', String(fontFamily || '-apple-system, sans-serif'));
            root.style.setProperty('--rss-text-align', textAlignment === 'justify' ? 'justify' : 'start');
            root.style.setProperty('--rss-background', String(background || 'transparent'));
            root.style.setProperty('--rss-foreground', String(foreground || '-apple-system-label'));
            root.style.setProperty('--rss-secondary-foreground', String(secondaryForeground || '-apple-system-secondary-label'));
            root.style.setProperty('--rss-link', String(link || '-apple-system-link'));
            root.style.colorScheme = String(colorScheme || 'light dark');
            root.dataset.codeTheme = String(codeHighlightTheme || 'adaptive');
            root.dataset.readingTheme = String(readingTheme || 'system');
          };
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeCodeHighlightScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          const escapeHTML = value => String(value)
            .replaceAll('&', '&amp;')
            .replaceAll('<', '&lt;')
            .replaceAll('>', '&gt;');
          const commonKeywords = new Set(`as async await break case catch class const continue default defer do else enum export extends false final for from func function guard if import in init interface internal let nil null override private protocol public repeat return self static struct super switch throws true try typealias var where while`.split(' '));
          const languageKeywords = {
            python: new Set(`and def del elif except finally global is lambda nonlocal not or pass raise with yield`.split(' ')),
            ruby: new Set(`alias begin defined elsif end ensure module next redo rescue retry then undef unless until when`.split(' ')),
            sql: new Set(`alter create delete distinct drop group having insert join limit order select table union update values`.split(' '))
          };
          const hashCommentLanguages = new Set(['python', 'py', 'ruby', 'rb', 'shell', 'sh', 'bash', 'yaml', 'yml']);
          const dashCommentLanguages = new Set(['sql', 'lua', 'haskell', 'hs']);
          const span = (kind, value) => `<span class="rss-code-${kind}">${escapeHTML(value)}</span>`;

          const highlight = (source, rawLanguage) => {
            const language = String(rawLanguage || '').toLowerCase();
            const extraKeywords = languageKeywords[language] || new Set();
            let output = '';
            let index = 0;
            while (index < source.length) {
              const character = source[index];
              const next = source[index + 1];
              if (character === '/' && next === '/') {
                const end = source.indexOf('\\n', index + 2);
                const boundary = end < 0 ? source.length : end;
                output += span('comment', source.slice(index, boundary));
                index = boundary;
                continue;
              }
              if (character === '/' && next === '*') {
                const close = source.indexOf('*/', index + 2);
                const boundary = close < 0 ? source.length : close + 2;
                output += span('comment', source.slice(index, boundary));
                index = boundary;
                continue;
              }
              if ((hashCommentLanguages.has(language) && character === '#') ||
                  (dashCommentLanguages.has(language) && character === '-' && next === '-')) {
                const end = source.indexOf('\\n', index + 1);
                const boundary = end < 0 ? source.length : end;
                output += span('comment', source.slice(index, boundary));
                index = boundary;
                continue;
              }
              if (character === '"' || character === "'" || character === '`') {
                const quote = character;
                let boundary = index + 1;
                let escaped = false;
                while (boundary < source.length) {
                  const current = source[boundary++];
                  if (escaped) escaped = false;
                  else if (current === '\\\\') escaped = true;
                  else if (current === quote) break;
                }
                output += span('string', source.slice(index, boundary));
                index = boundary;
                continue;
              }
              if (/[0-9]/.test(character)) {
                let boundary = index + 1;
                while (boundary < source.length && /[0-9.xXabcdefABCDEF_]/.test(source[boundary])) boundary++;
                output += span('number', source.slice(index, boundary));
                index = boundary;
                continue;
              }
              if (/[A-Za-z_$]/.test(character)) {
                let boundary = index + 1;
                while (boundary < source.length && /[A-Za-z0-9_$]/.test(source[boundary])) boundary++;
                const value = source.slice(index, boundary);
                const normalized = value.toLowerCase();
                if (commonKeywords.has(normalized) || extraKeywords.has(normalized)) {
                  output += span('keyword', value);
                } else if (/^[A-Z]/.test(value)) {
                  output += span('type', value);
                } else {
                  output += escapeHTML(value);
                }
                index = boundary;
                continue;
              }
              output += escapeHTML(character);
              index++;
            }
            return output;
          };

          let highlightedUnits = 0;
          document.querySelectorAll('pre > code').forEach(code => {
            const source = code.textContent || '';
            if (!source || source.length > 200000 || highlightedUnits + source.length > 400000) return;
            highlightedUnits += source.length;
            code.innerHTML = highlight(source, code.dataset.language);
            code.dataset.rssHighlighted = 'true';
          });
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeProgressScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          const report = () => {
            const documentHeight = Math.max(document.documentElement.scrollHeight, document.body?.scrollHeight || 0);
            const maximum = Math.max(0, documentHeight - window.innerHeight);
            const progress = maximum > 0 ? window.scrollY / maximum : 0;
            window.webkit.messageHandlers.rssProgress.postMessage(progress);
          };
          window.rssApplyReadingProgress = (value) => {
            const documentHeight = Math.max(document.documentElement.scrollHeight, document.body?.scrollHeight || 0);
            const maximum = Math.max(0, documentHeight - window.innerHeight);
            window.scrollTo(0, maximum * Math.min(1, Math.max(0, Number(value) || 0)));
            report();
          };
          window.addEventListener('scroll', report, { passive: true });
          window.addEventListener('resize', report);
          report();
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeImageLightboxScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          const openImage = target => {
            if (!target) return;
            const src = target.dataset.rssImageSrc || target.getAttribute('src') || '';
            if (!src) return;
            const alt = target.getAttribute('alt') || '';
            window.webkit?.messageHandlers?.rssImageTap?.postMessage({ src, alt });
          };
          document.querySelectorAll('img.rss-cached-image').forEach(img => {
            if (!img.closest('a, button')) {
              if (!img.hasAttribute('tabindex')) img.setAttribute('tabindex', '0');
              if (!img.hasAttribute('role')) img.setAttribute('role', 'button');
            }
          });
          document.addEventListener('click', event => {
            const target = event.target?.closest?.('img.rss-cached-image');
            openImage(target);
          });
          document.addEventListener('keydown', event => {
            if (event.key !== 'Enter' && event.key !== ' ') return;
            const target = event.target?.closest?.('img.rss-cached-image');
            if (!target || target.closest('a, button')) return;
            event.preventDefault();
            openImage(target);
          });
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeFindInPageScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          let activeIndex = -1;
          const postStatus = (total, current) => {
            window.webkit?.messageHandlers?.rssFind?.postMessage({ total, current });
          };
          const removeFindMarks = () => {
            document.querySelectorAll('mark.rss-find-match').forEach(mark => {
              const parent = mark.parentNode;
              if (!parent) return;
              while (mark.firstChild) parent.insertBefore(mark.firstChild, mark);
              parent.removeChild(mark);
              parent.normalize();
            });
            activeIndex = -1;
          };
          const activateMatch = (index) => {
            const matches = [...document.querySelectorAll('mark.rss-find-match')];
            matches.forEach(m => m.classList.remove('rss-find-active'));
            if (matches.length === 0) {
              activeIndex = -1;
              postStatus(0, 0);
              return;
            }
            const bounded = ((index % matches.length) + matches.length) % matches.length;
            activeIndex = bounded;
            const target = matches[bounded];
            target.classList.add('rss-find-active');
            target.scrollIntoView({ behavior: 'auto', block: 'center', inline: 'nearest' });
            postStatus(matches.length, bounded + 1);
          };
          window.rssFindInPage = (rawQuery) => {
            removeFindMarks();
            const query = String(rawQuery || '').trim();
            if (!query) {
              postStatus(0, 0);
              return;
            }
            const needle = query.toLowerCase();
            const root = document.getElementById('rss-article-body') || document.body;
            const nodes = [];
            const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (!node.nodeValue || node.parentElement?.closest('mark.rss-find-match,script,style,noscript')) {
                continue;
              }
              nodes.push(node);
            }
            let totalCreated = 0;
            for (const node of nodes) {
              if (totalCreated >= 500) break;
              let currentNode = node;
              while (currentNode && totalCreated < 500) {
                const raw = currentNode.nodeValue;
                const hay = raw.toLowerCase();
                let pos = hay.indexOf(needle);
                if (pos < 0) break;
                const starts = [];
                const ends = [];
                let origIdx = 0;
                while (origIdx < raw.length) {
                  const cp = raw.codePointAt(origIdx);
                  const step = cp > 0xFFFF ? 2 : 1;
                  const folded = String.fromCodePoint(cp).toLowerCase();
                  for (let i = 0; i < folded.length; i += 1) {
                    starts.push(origIdx);
                    ends.push(origIdx + step);
                  }
                  origIdx += step;
                }
                while (pos >= 0) {
                  const endFold = pos + needle.length;
                  const splitsFold =
                    (pos > 0 && starts[pos] === starts[pos - 1]) ||
                    (endFold < ends.length && ends[endFold - 1] === ends[endFold]);
                  if (!splitsFold) break;
                  pos = hay.indexOf(needle, pos + 1);
                }
                if (pos < 0) break;
                const startOrig = starts[pos];
                const endOrig = ends[pos + needle.length - 1];
                const afterNode = currentNode.splitText(endOrig);
                const matchNode = currentNode.splitText(startOrig);
                const mark = document.createElement('mark');
                mark.className = 'rss-find-match';
                mark.textContent = matchNode.nodeValue;
                matchNode.parentNode.replaceChild(mark, matchNode);
                totalCreated += 1;
                currentNode = afterNode;
              }
            }
            activateMatch(0);
          };
          window.rssStepFindMatch = (delta) => {
            const count = document.querySelectorAll('mark.rss-find-match').length;
            if (count === 0) {
              postStatus(0, 0);
              return;
            }
            const next = activeIndex < 0 ? 0 : activeIndex + Number(delta || 0);
            activateMatch(next);
          };
          window.rssClearFindMatches = () => {
            removeFindMarks();
            postStatus(0, 0);
          };
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }

  static func makeTOCNavigationScript() -> WKUserScript {
    WKUserScript(
      source: """
        (() => {
          window.rssScrollToHeading = (index) => {
            const root = document.getElementById('rss-article-body') || document.body;
            const headings = root.querySelectorAll('h1, h2, h3, h4, h5, h6');
            const target = headings[Number(index)];
            if (target) {
              target.scrollIntoView({ behavior: 'auto', block: 'start', inline: 'nearest' });
            }
          };
        })();
        """,
      injectionTime: .atDocumentEnd,
      forMainFrameOnly: true,
      in: contentWorld
    )
  }
}
