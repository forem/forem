import { h } from 'preact';
import { act, fireEvent, render, waitFor } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { AutocompleteTriggerTextArea } from '../AutocompleteTriggerTextArea';

const deferred = () => {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
};
const option = (username) => ({ name: username, username, value: username });
const input = (textarea, value) =>
  fireEvent.change(textarea, {
    target: { value, selectionStart: value.length, selectionEnd: value.length },
  });

describe('mention autocomplete request state', () => {
  beforeEach(() => {
    window.matchMedia = jest.fn((query) => ({
      matches: false,
      media: query,
      addListener: jest.fn(),
      removeListener: jest.fn(),
    }));
  });

  function renderEditor(fetchSuggestions) {
    return render(
      <AutocompleteTriggerTextArea
        id="mentions"
        aria-label="Message"
        triggerCharacter="@"
        searchInstructionsMessage="Type to search"
        fetchSuggestions={fetchSuggestions}
      />,
    );
  }

  it('keeps newer mention suggestions when the previous request resolves late', async () => {
    const older = deferred();
    const newer = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockReturnValueOnce(older.promise)
      .mockReturnValueOnce(newer.promise);
    const { getByLabelText, getByRole, queryByRole } =
      renderEditor(fetchSuggestions);
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    input(textarea, '@ab');
    expect(fetchSuggestions).toHaveBeenNthCalledWith(1, 'a');
    expect(fetchSuggestions).toHaveBeenNthCalledWith(2, 'ab');
    await act(async () => newer.resolve([option('abby')]));
    expect(getByRole('option', { name: /abby/ })).toBeInTheDocument();
    await act(async () => older.resolve([option('alice')]));
    expect(getByRole('option', { name: /abby/ })).toBeInTheDocument();
    expect(queryByRole('option', { name: /alice/ })).not.toBeInTheDocument();
  });

  it('clears outdated suggestions when the query returns to the trigger', async () => {
    const { getByLabelText, findByRole, queryByRole } = renderEditor(
      jest.fn().mockResolvedValue([option('alice')]),
    );
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    await findByRole('option');
    input(textarea, '@');
    await waitFor(() => expect(queryByRole('option')).not.toBeInTheDocument());
  });

  it.each(['ArrowUp', 'ArrowDown'])(
    'prevents %s from moving the caret while mention suggestions are pending',
    async (key) => {
      const pending = deferred();
      const { getByLabelText } = renderEditor(
        jest.fn().mockReturnValue(pending.promise),
      );
      const textarea = getByLabelText('Message');
      input(textarea, '@a');

      expect(fireEvent.keyDown(textarea, { key })).toBe(false);
      await act(async () => pending.resolve([option('alice')]));
      expect(textarea).not.toHaveAttribute('aria-activedescendant');
    },
  );

  it('does not leave a stale active option after changing the search', async () => {
    const pending = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([option('alice'), option('amy')])
      .mockReturnValueOnce(pending.promise);
    const { getByLabelText, findAllByRole, queryByRole } =
      renderEditor(fetchSuggestions);
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    await findAllByRole('option');
    fireEvent.keyDown(textarea, { key: 'ArrowDown' });
    fireEvent.keyDown(textarea, { key: 'ArrowDown' });
    input(textarea, '@ab');
    expect(textarea).not.toHaveAttribute('aria-activedescendant');
    expect(queryByRole('option')).not.toBeInTheDocument();
    await act(async () => pending.resolve([option('abby')]));
    expect(textarea).not.toHaveAttribute('aria-activedescendant');
  });

  it('handles the rejected current request without retaining prior suggestions', async () => {
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([option('alice')])
      .mockRejectedValueOnce(new Error('Network error'));
    const { getByLabelText, findByRole, queryByRole, findByText } =
      renderEditor(fetchSuggestions);
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    await findByRole('option');
    input(textarea, '@ab');
    await findByText('No results found');
    expect(queryByRole('option')).not.toBeInTheDocument();
  });

  it('ignores late results after clicking away from the current mention', async () => {
    const pending = deferred();
    const { getByLabelText, queryByRole } = renderEditor(
      jest.fn().mockReturnValue(pending.promise),
    );
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    fireEvent.click(textarea);
    await act(async () => pending.resolve([option('alice')]));
    expect(queryByRole('option')).not.toBeInTheDocument();
    input(textarea, '@');
    expect(queryByRole('option')).not.toBeInTheDocument();
  });
  it('shows neutral search instructions while a replacement query is pending', async () => {
    const pending = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([option('alice')])
      .mockReturnValueOnce(pending.promise);
    const { getByLabelText, findByRole, queryByRole, queryByText, findByText } =
      renderEditor(fetchSuggestions);
    const textarea = getByLabelText('Message');
    input(textarea, '@a');
    await findByRole('option');

    input(textarea, '@ab');
    expect(queryByRole('option')).not.toBeInTheDocument();
    expect(queryByText('No results found')).not.toBeInTheDocument();
    await act(async () => pending.resolve([]));
    await findByText('No results found');
  });
});
