import { h } from 'preact';
import { fireEvent, render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { ReferenceLibrary } from '../Help/ReferenceLibrary';

const library = {
  labels: {
    markdown: 'Markdown',
    search: 'Search examples',
    all: 'All',
    clear: 'Clear',
    empty: 'No matches',
    copy: 'Copy',
    copied: 'Copied',
    select: 'Copy manually',
  },
  groups: [
    {
      title: 'Text',
      markdown: true,
      entries: [
        { title: 'Links', description: 'Link to GitHub', code: '[API](/docs)' },
      ],
    },
    {
      title: 'Structure',
      markdown: true,
      entries: [{ title: 'Citações', code: '> Test' }],
    },
    {
      title: 'Services',
      markdown: false,
      entries: [
        { title: 'GitHub', code: '{% embed https://github.com/forem/forem %}' },
      ],
    },
  ],
};

const setup = () => {
  const onClose = jest.fn();
  const onInput = jest.fn();
  const view = render(
    <form onInput={onInput}>
      <ReferenceLibrary library={library} markdown onClose={onClose} />
    </form>,
  );
  const search = view.getByRole('searchbox');
  return {
    ...view,
    search,
    onClose,
    onInput,
    type: (value) => fireEvent.input(search, { target: { value } }),
  };
};

describe('Composer reference', () => {
  it('prioritizes a service name across guides and keeps search separate from draft edits', () => {
    const { search, type, onInput, getAllByRole } = setup();
    type('GiThUb');
    const results = getAllByRole('heading', { level: 4 });
    expect(results.map(({ textContent }) => textContent)).toEqual([
      'GitHub',
      'Links',
    ]);
    expect(onInput).not.toHaveBeenCalled();
    const enter = new KeyboardEvent('keydown', {
      key: 'Enter',
      bubbles: true,
      cancelable: true,
    });
    fireEvent(search, enter);
    expect(enter.defaultPrevented).toBe(true);
    expect(document.activeElement).toHaveAttribute(
      'aria-label',
      'Copy · GitHub',
    );
  });

  it('supports categories, accent-insensitive queries, literal punctuation and clearing without closing', () => {
    const { search, type, getByText, queryByText, onClose } = setup();
    fireEvent.click(getByText('Structure', { selector: 'button' }));
    expect(queryByText('Links')).toBeNull();
    type('citacoes');
    expect(getByText('Citações')).toBeInTheDocument();
    type('[api]');
    expect(getByText('Links')).toBeInTheDocument();
    type('.*');
    expect(getByText('No matches')).toBeInTheDocument();
    fireEvent.keyDown(search, { key: 'Escape' });
    expect(search.value).toEqual('');
    expect(onClose).not.toHaveBeenCalled();
    fireEvent.keyDown(search, { key: 'Escape' });
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('copies the exact tag and leaves a selectable example when clipboard access fails', async () => {
    const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard');
    const writeText = jest
      .fn()
      .mockResolvedValueOnce()
      .mockRejectedValueOnce(new Error('denied'));
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText },
    });
    try {
      const { type, getByRole, findByText, getByText } = setup();
      type('github forem');
      const button = getByRole('button', { name: 'Copy · GitHub' });
      fireEvent.click(button);
      const { code } = library.groups[2].entries[0];
      expect(writeText).toHaveBeenCalledWith(code);
      expect(
        await findByText('Copied', { selector: 'button' }),
      ).toBeInTheDocument();
      fireEvent.click(button);
      expect(await findByText('Copy manually')).toBeVisible();
      expect(getByText(code)).toBeVisible();
    } finally {
      if (original) Object.defineProperty(navigator, 'clipboard', original);
      else delete navigator.clipboard;
    }
  });
});
