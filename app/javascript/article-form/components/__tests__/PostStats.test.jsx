import { h } from 'preact';
import { act, render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { PostStats } from '../Help/PostStats';
import { EditorLabels } from '../../EditorLabels';

const stats = (bodyMarkdown, version = 'v2') => (
  <EditorLabels.Provider
    value={{ words: 'Mots', read_time: 'Lecture estimée', minutes: 'min' }}
  >
    <PostStats version={version} bodyMarkdown={bodyMarkdown} />
  </EditorLabels.Provider>
);

describe('PostStats', () => {
  beforeEach(() => jest.useFakeTimers());
  afterEach(() => jest.useRealTimers());

  it('counts words after typing pauses and rounds up at the reading time boundary', () => {
    const { getAllByRole, getByText, rerender } = render(stats(''));
    const [words, duration] = getAllByRole('definition');
    expect(getByText('Mots')).toBeInTheDocument();
    expect(words).toHaveTextContent(/^0$/);
    expect(duration).toHaveTextContent('0 min');

    rerender(stats('word '.repeat(275)));
    act(() => jest.advanceTimersByTime(300));
    expect(words).toHaveTextContent(/^275$/);
    expect(duration).toHaveTextContent('1 min');

    rerender(stats('word '.repeat(276)));
    act(() => jest.advanceTimersByTime(200));
    rerender(stats('word '.repeat(277)));
    act(() => jest.advanceTimersByTime(200));
    expect(words).toHaveTextContent(/^275$/);
    act(() => jest.advanceTimersByTime(100));
    expect(words).toHaveTextContent(/^277$/);
    expect(duration).toHaveTextContent('2 min');
  });

  it.each([
    ['v1', '---\r\ntitle: Classic post\r\n---\r\n## João aime **l’été**', 3],
    ['v1', 'Before\n---\nMiddle\n---\nAfter', 3],
    ['v1', '---\ntitle: Unfinished', 2],
    ['v2', '---\ntitle: Classic post\n---\nBody', 4],
    ['v2', '## **Olá** 🌍\n東京 déjà-vu', 3],
    ['v2', '\n  ', 0],
  ])('counts %s body text in %j', (version, body, expected) => {
    const { getAllByRole } = render(stats(body, version));
    act(() => jest.advanceTimersByTime(300));
    expect(getAllByRole('definition')[0].textContent).toBe(String(expected));
  });
});
