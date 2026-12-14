import { highlight } from '../highlight';
import { editIndent } from '../source';

describe('embed source', () => {
  const input = document.createElement('textarea');

  it('shows author markup literally, including closing tags and incomplete source', () => {
    const layer = document.createElement('pre');
    const text =
      '<!-- comment -->\n</textarea><img src=x><script>run()</script>\n<div class="test';
    highlight(layer, text);
    expect(layer.textContent).toBe(text + '\n');
    expect(layer.querySelector('img,script,div')).toBeNull();
    expect(layer.querySelector('.tag').textContent).toBe('</textarea');
  });

  it('keeps JavaScript comparisons out of the HTML attribute state', () => {
    const layer = document.createElement('pre');
    highlight(layer, '<script>if (n < 5) return true;</script>');
    expect(layer.querySelector('.attribute')).toBeNull();
    expect(layer.querySelector('.number').textContent).toBe('5');
  });

  it('preserves a large document without building unbounded token nodes', () => {
    const layer = document.createElement('pre');
    const text = '<p>Hello</p>'.repeat(20000);
    highlight(layer, text);
    expect(layer.textContent).toBe(text + '\n');
    expect(layer.childElementCount).toBe(0);
  });

  it('indents multiple lines and leaves the following line alone', () => {
    input.value = 'one\ntwo\nthree';
    input.setSelectionRange(0, 8);
    editIndent(input, 'Tab', false);
    expect(input.value).toBe('  one\n  two\nthree');
    editIndent(input, 'Tab', true);
    expect(input.value).toBe('one\ntwo\nthree');
    expect(input.selectionEnd).toBe(8);
  });

  it('puts the caret inside paired HTML tags at the next indent level', () => {
    input.value = '  <div></div>';
    input.setSelectionRange(7, 7);
    editIndent(input, 'Enter', false);
    expect(input.value).toBe('  <div>\n    \n  </div>');
    expect(input.selectionStart).toBe(12);
    expect(input.selectionEnd).toBe(12);
  });
});
