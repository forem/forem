// A display layer only. All author text stays in text nodes, including malformed tags.
const pattern =
  /<!--[\s\S]*?-->|\/\*[\s\S]*?\*\/|\/\/[^\n]*|<\/?[\w:-]+|<!DOCTYPE|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|#[\da-f]{3,8}\b|[\w$-]+|[<>]/gi;
const keywords = new Set(
  'let const var if else return function for while do break class new true false null document window async await of in'.split(
    ' ',
  ),
);

function color(word, inTag, next) {
  if (/^(<!--|\/[*/])/.test(word)) return 'comment';
  if (/^["']/.test(word)) return 'string';
  if (/^[<>]/.test(word)) return 'tag';
  if (inTag || next === ':') return 'attribute';
  if (/^[0-9#]/.test(word)) return 'number';
  if (keywords.has(word)) return 'keyword';
  if (next === '(') return 'function';
  return null;
}

export function highlight(layer, text) {
  const fragment = document.createDocumentFragment();
  let end = 0;
  let inTag = false;
  // Bound DOM work for large pastes and generated/minified documents.
  if (text.length < 65536) {
    for (const match of text.matchAll(pattern)) {
      const [word] = match;
      const next = match.index + word.length;
      const type = color(word, inTag, text[next]);
      if (!type) continue;
      // A standalone less-than sign can be a JavaScript comparison.
      if (type === 'tag') inTag = word.length > 1;
      if (match.index > end) fragment.append(text.slice(end, match.index));
      const span = document.createElement('span');
      span.className = type;
      span.textContent = word;
      fragment.append(span);
      end = next;
      if (fragment.childNodes.length > 5000) break;
    }
  }
  // Keep the last empty line scrollable just like a textarea.
  fragment.append(text.slice(end) + '\n');
  layer.replaceChildren(fragment);
}
