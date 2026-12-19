import { locale } from '../utilities/locale';
import { starter } from './starter';
import { highlight } from './highlight';

// Keep the native undo stack when the browser supports insertText.
function replace(input, start, end, text) {
  input.focus();
  input.setSelectionRange(start, end);
  if (!document.execCommand?.('insertText', false, text)) {
    input.setRangeText(text, start, end, 'end');
    input.dispatchEvent(new Event('input', { bubbles: true }));
  }
}

export function editIndent(input, key, outdent) {
  const { value, selectionStart: start, selectionEnd: end } = input;
  const line = value.slice(0, start).lastIndexOf('\n') + 1;
  if (key === 'Enter') {
    const before = value.slice(line, start);
    const indent = before.match(/^[ \t]*/)[0];
    const opens =
      !before.trimEnd().endsWith('/>') &&
      /(?:[({[]|<[a-z][^<>]*>)\s*$/i.test(before);
    const newline = '\n' + indent + (opens ? '  ' : '');
    const paired = opens && /^(?:[)}\]]|<\/)/.test(value.slice(end));
    replace(input, start, end, newline + (paired ? '\n' + indent : ''));
    if (paired) {
      input.setSelectionRange(start + newline.length, start + newline.length);
    }
    return;
  }
  if (!outdent && start === end) {
    replace(input, start, end, '  ');
    return;
  }
  const last = end > start && value[end - 1] === '\n' ? end - 1 : end;
  const block = value.slice(line, last);
  const next = outdent
    ? block.replace(/^(?: {1,2}|\t)/gm, '')
    : block.replace(/^/gm, '  ');
  if (next === block) return;
  replace(input, line, last, next);
  const shift = next.split('\n', 1)[0].length - block.split('\n', 1)[0].length;
  input.setSelectionRange(
    Math.max(line, start + shift),
    end + next.length - block.length,
  );
}

function setupFind(form, input) {
  const bar = form.querySelector('#find-bar');
  const query = bar.querySelector('input');
  const status = bar.querySelector('span');
  let matches = [];
  let index = 0;

  function select(offset) {
    if (!matches.length) {
      status.textContent = query.value ? '0 / 0' : '';
      return;
    }
    index = (index + offset + matches.length) % matches.length;
    const start = matches[index];
    status.textContent = `${index + 1} / ${matches.length}`;
    input.setSelectionRange(start, start + query.value.length);
    const before = input.value.slice(0, start);
    const line = before.split('\n').length - 1;
    const column = start - before.lastIndexOf('\n') - 1;
    input.scrollTop =
      line * parseFloat(getComputedStyle(input).lineHeight) -
      input.clientHeight / 2;
    input.scrollLeft =
      column * parseFloat(getComputedStyle(input).fontSize) * 0.6 -
      input.clientWidth / 2;
    input.focus({ preventScroll: true });
  }

  function search() {
    const text = input.value.toLowerCase();
    const needle = query.value.toLowerCase();
    matches = [];
    if (needle) {
      let pos = text.indexOf(needle);
      while (pos !== -1) {
        matches.push(pos);
        pos = text.indexOf(needle, pos + needle.length);
      }
    }
    index = 0;
    select(0);
    query.focus();
  }

  function open() {
    bar.hidden = false;
    const selected = input.value.slice(
      input.selectionStart,
      input.selectionEnd,
    );
    if (selected && !selected.includes('\n')) query.value = selected;
    search();
    query.select();
  }

  function close() {
    bar.hidden = true;
    input.focus();
  }
  form.querySelector('#find').addEventListener('click', open);
  query.addEventListener('input', search);
  input.addEventListener('input', () => {
    if (!bar.hidden) bar.hidden = true;
  });
  bar.querySelector('#find-next').addEventListener('click', () => select(1));
  bar
    .querySelector('#find-previous')
    .addEventListener('click', () => select(-1));
  bar.querySelector('#find-close').addEventListener('click', close);
  form.addEventListener('keydown', (event) => {
    if (
      (event.metaKey || event.ctrlKey) &&
      event.key.toLowerCase() === 'f' &&
      !form.querySelector('.source').hidden
    ) {
      event.preventDefault();
      open();
    } else if (!bar.hidden && event.key === 'Escape') {
      close();
    } else if (!bar.hidden && event.target === query && event.key === 'Enter') {
      event.preventDefault();
      select(event.shiftKey ? -1 : 1);
      query.focus();
    }
  });
}

export function setupSource(form, input) {
  const gutter = form.querySelector('.gutter');
  const tokens = form.querySelector('.tokens');
  const cursor = form.querySelector('#cursor');
  const size = form.querySelector('#size');
  const clear = form.querySelector('#clear-starter');
  const limit = Number(form.dataset.maxBytes);
  if (form.dataset.starter === 'true' && !input.value) {
    input.value = starter();
    input.setSelectionRange(0, 0);
    clear.hidden = false;
    clear.addEventListener('click', () =>
      replace(input, 0, input.value.length, ''),
    );
  }

  function syncScroll() {
    tokens.scrollTop = gutter.scrollTop = input.scrollTop;
    tokens.scrollLeft = input.scrollLeft;
  }

  function position() {
    const before = input.value.slice(
      0,
      input.selectionDirection === 'backward'
        ? input.selectionStart
        : input.selectionEnd,
    );
    const line = before.split('\n').length;
    const column = before.length - before.lastIndexOf('\n');
    cursor.textContent = locale('editor.cursor', { line, column });
    tokens.style.setProperty('--line', line - 1);
  }

  function render() {
    const text = input.value;
    const lines = text.split('\n').length;
    const bytes = new Blob([text]).size;
    size.textContent = `${(bytes / 1024).toFixed(1)} / ${limit / 1024} KB`;
    size.classList.toggle('over', bytes > limit);
    gutter.textContent = Array.from({ length: lines }, (_, i) => i + 1).join(
      '\n',
    );
    highlight(tokens, text);
    position();
    syncScroll();
  }

  let leave = false;
  input.addEventListener('keydown', (event) => {
    if (event.isComposing || event.altKey || event.metaKey || event.ctrlKey)
      return;
    if (event.key === 'Tab' && leave) {
      leave = false;
      return;
    }
    leave = event.key === 'Escape';
    if (event.key === 'Tab' || event.key === 'Enter') {
      event.preventDefault();
      editIndent(input, event.key, event.shiftKey);
    }
  });
  input.addEventListener('scroll', syncScroll);
  input.addEventListener('input', () => {
    clear.hidden = true;
    render();
  });
  document.addEventListener('selectionchange', () => {
    if (document.activeElement === input) position();
  });
  setupFind(form, input);
  render();
}
