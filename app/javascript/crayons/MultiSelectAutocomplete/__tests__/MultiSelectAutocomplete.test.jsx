import { h } from 'preact';
import { act, fireEvent, render, waitFor } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';

import '@testing-library/jest-dom';

import { debounceAction } from '@utilities/debounceAction';
import { MultiSelectAutocomplete } from '../MultiSelectAutocomplete';

jest.mock('@utilities/debounceAction', () => ({
  debounceAction: jest.fn((fn) => Object.assign(fn, { cancel: jest.fn() })),
}));

const deferred = () => {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
};

describe('<MultiSelectAutocomplete />', () => {
  it('renders default UI', () => {
    const { container } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => {}}
      />,
    );
    expect(container.innerHTML).toMatchSnapshot();
  });

  it('renders with customisation', () => {
    const { container } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        showLabel={false}
        border={false}
        placeholder="Example placeholder"
        inputId="example-input-id"
        fetchSuggestions={() => {}}
      />,
    );
    expect(container.innerHTML).toMatchSnapshot();
  });

  it('namespaces its internal ids by inputId so instances can share a page', () => {
    const { container, getByLabelText } = render(
      <div>
        <MultiSelectAutocomplete labelText="Tags" fetchSuggestions={() => {}} />
        <MultiSelectAutocomplete
          labelText="Co-authors"
          inputId="co-authors"
          fetchSuggestions={() => {}}
        />
      </div>,
    );

    const ids = [...container.querySelectorAll('[id]')].map(({ id }) => id);
    expect(new Set(ids).size).toEqual(ids.length);
    expect(getByLabelText('Co-authors', { selector: 'input' })).toHaveAttribute(
      'id',
      'co-authors',
    );
    expect(container.querySelector('label[for="co-authors"]').control).toBe(
      container.querySelector('#co-authors'),
    );
  });

  it('renders with default values', () => {
    const { container } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        defaultValue={[{ name: 'Default one' }, { name: 'Default two' }]}
        fetchSuggestions={() => {}}
      />,
    );
    expect(container.innerHTML).toMatchSnapshot();
  });

  it('shows static suggestions on focus, if provided', async () => {
    const { getByLabelText, getByText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        staticSuggestions={[{ name: 'one' }, { name: 'two' }]}
        staticSuggestionsHeading="static suggestions heading"
        fetchSuggestions={() => {}}
      />,
    );

    getByLabelText('Example label').focus();

    await waitFor(() =>
      expect(getByText('static suggestions heading')).toBeInTheDocument(),
    );

    expect(getByRole('option', { name: 'one' })).toBeInTheDocument();
    expect(getByRole('option', { name: 'two' })).toBeInTheDocument();
  });

  it('fetches suggestions and displays in dropdown', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByText, getByRole, queryByText } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        staticSuggestions={[{ name: 'one' }, { name: 'two' }]}
        staticSuggestionsHeading="static suggestions heading"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();

    await waitFor(() =>
      expect(getByText('static suggestions heading')).toBeInTheDocument(),
    );

    userEvent.type(input, 'a');

    // Check static suggestions are gone and expected options have appeared
    await waitFor(() =>
      expect(queryByText('static suggestions heading')).toBeNull(),
    );
    expect(getByRole('option', { name: 'option1' })).toBeInTheDocument();
    expect(getByRole('option', { name: 'option2' })).toBeInTheDocument();
  });

  it('ignores suggestions that arrive after switching to preview', async () => {
    let resolveSearch;
    const pending = new Promise((resolve) => {
      resolveSearch = resolve;
    });
    const fetchSuggestions = jest.fn(() => pending);
    const { getByLabelText, unmount } = render(
      <MultiSelectAutocomplete
        labelText="Tags"
        fetchSuggestions={fetchSuggestions}
        allowUserDefinedSelections
      />,
    );

    await userEvent.type(getByLabelText('Tags'), 'a');
    expect(fetchSuggestions).toHaveBeenCalledWith('a');
    unmount();
    const results = [];
    resolveSearch(results);
    await pending;
    expect(results).toEqual([]);
  });

  it('keeps only the latest suggestions when a query changes and returns to an earlier value', async () => {
    const first = deferred();
    const second = deferred();
    const latest = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(second.promise)
      .mockReturnValueOnce(latest.promise);
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Tags"
        fetchSuggestions={fetchSuggestions}
      />,
    );
    const input = getByLabelText('Tags');
    input.focus();
    fireEvent.input(input, { target: { value: 'a' } });
    fireEvent.input(input, { target: { value: 'ab' } });
    fireEvent.input(input, { target: { value: 'a' } });
    expect(fetchSuggestions.mock.calls).toEqual([['a'], ['ab'], ['a']]);

    await act(async () => latest.resolve([{ name: 'latest' }]));
    expect(getByRole('option', { name: 'latest' })).toBeInTheDocument();
    await act(async () => second.resolve([{ name: 'second' }]));
    await act(async () => first.resolve([{ name: 'first' }]));
    expect(getByRole('option', { name: 'latest' })).toBeInTheDocument();
    expect(queryByRole('option', { name: 'first' })).not.toBeInTheDocument();
    expect(queryByRole('option', { name: 'second' })).not.toBeInTheDocument();
  });

  it('ignores a response from before the input blurred even if the same text is entered again', async () => {
    const first = deferred();
    const latest = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockReturnValueOnce(first.promise)
      .mockReturnValueOnce(latest.promise);
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Tags"
        fetchSuggestions={fetchSuggestions}
      />,
    );
    const input = getByLabelText('Tags');
    input.focus();
    fireEvent.input(input, { target: { value: 'a' } });
    input.blur();
    expect(input).toHaveValue('');
    input.focus();
    fireEvent.input(input, { target: { value: 'a' } });

    await act(async () => latest.resolve([{ name: 'current' }]));
    await act(async () => first.resolve([{ name: 'stale' }]));
    expect(getByRole('option', { name: 'current' })).toBeInTheDocument();
    expect(queryByRole('option', { name: 'stale' })).not.toBeInTheDocument();
  });

  it('does not activate or select an option when the suggestions list is empty', () => {
    const onSelectionsChanged = jest.fn();
    const { getByLabelText } = render(
      <MultiSelectAutocomplete
        labelText="Tags"
        fetchSuggestions={() => []}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    const input = getByLabelText('Tags');
    input.focus();
    fireEvent.keyDown(input, { key: 'ArrowDown' });
    fireEvent.keyDown(input, { key: 'Enter' });
    fireEvent.keyDown(input, { key: 'ArrowUp' });
    fireEvent.keyDown(input, { key: 'Enter' });
    expect(input).not.toHaveAttribute('aria-activedescendant');
    expect(onSelectionsChanged).not.toHaveBeenCalled();
  });

  it('cannot select a late suggestion after reaching the selection limit', async () => {
    const pending = deferred();
    const fetchSuggestions = jest.fn(() => pending.promise);
    const onSelectionsChanged = jest.fn();
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Tags"
        maxSelections={1}
        fetchSuggestions={fetchSuggestions}
        onSelectionsChanged={onSelectionsChanged}
        allowUserDefinedSelections
      />,
    );
    const input = getByLabelText('Tags');
    input.focus();
    fireEvent.input(input, { target: { value: 'a' } });
    input.setSelectionRange(1, 1);
    fireEvent.keyDown(input, { key: ',' });
    expect(getByRole('button', { name: 'Edit a' })).toBeInTheDocument();
    fireEvent.input(input, { target: { value: 'b' } });
    await act(async () => pending.resolve([{ name: 'unexpected' }]));

    fireEvent.keyDown(input, { key: 'ArrowDown' });
    expect(input).not.toHaveAttribute('aria-activedescendant');
    fireEvent.keyDown(input, { key: 'Enter' });
    expect(
      queryByRole('button', { name: 'Edit unexpected' }),
    ).not.toBeInTheDocument();
    expect(onSelectionsChanged).toHaveBeenCalledTimes(1);
    expect(fetchSuggestions).toHaveBeenCalledTimes(1);
  });

  it('debounces across rerenders and cancels a queued search on unmount', async () => {
    const mockDebounce = debounceAction.getMockImplementation();
    debounceAction.mockImplementation(
      jest.requireActual('@utilities/debounceAction').debounceAction,
    );
    jest.useFakeTimers();
    const fetchSuggestions = jest.fn(async () => []);
    try {
      const { getByLabelText, rerender, unmount } = render(
        <MultiSelectAutocomplete
          labelText="Tags"
          fetchSuggestions={fetchSuggestions}
        />,
      );
      const input = getByLabelText('Tags');
      input.focus();
      fireEvent.input(input, { target: { value: 'a' } });
      rerender(
        <MultiSelectAutocomplete
          labelText="Tags"
          fetchSuggestions={fetchSuggestions}
        />,
      );
      fireEvent.input(input, { target: { value: 'ab' } });
      expect(fetchSuggestions).not.toHaveBeenCalled();
      await act(async () => jest.advanceTimersByTime(200));
      expect(fetchSuggestions).toHaveBeenCalledTimes(1);
      expect(fetchSuggestions).toHaveBeenCalledWith('ab');

      fireEvent.input(input, { target: { value: 'abc' } });
      unmount();
      await act(async () => jest.advanceTimersByTime(200));
      expect(fetchSuggestions).toHaveBeenCalledTimes(1);
    } finally {
      jest.useRealTimers();
      debounceAction.mockImplementation(mockDebounce);
    }
  });

  it.each(['Tab', ',', ' '])(
    'selects a known exact option with %s before the next debounced search',
    async (key) => {
      const mockDebounce = debounceAction.getMockImplementation();
      debounceAction.mockImplementation(
        jest.requireActual('@utilities/debounceAction').debounceAction,
      );
      jest.useFakeTimers();
      const canada = { name: 'Canada', code: 'CA' };
      const fetchSuggestions = jest.fn(async () => [canada]);
      const onSelectionsChanged = jest.fn();
      try {
        const { getByLabelText, getByRole, queryByRole } = render(
          <MultiSelectAutocomplete
            labelText="Countries"
            fetchSuggestions={fetchSuggestions}
            onSelectionsChanged={onSelectionsChanged}
          />,
        );
        const input = getByLabelText('Countries');
        input.focus();
        fireEvent.input(input, { target: { value: 'Can' } });
        await act(async () => jest.advanceTimersByTime(200));
        expect(getByRole('option', { name: 'Canada' })).toBeInTheDocument();
        fireEvent.keyDown(input, { key: 'ArrowDown' });

        fireEvent.input(input, { target: { value: 'Canada' } });
        expect(queryByRole('option')).not.toBeInTheDocument();
        expect(input).not.toHaveAttribute('aria-activedescendant');
        fireEvent.keyDown(input, { key: 'ArrowDown' });
        fireEvent.keyDown(input, { key: 'Enter' });
        expect(onSelectionsChanged).not.toHaveBeenCalled();

        if (key === 'Tab') {
          const user = userEvent.setup({
            advanceTimers: jest.advanceTimersByTime,
          });
          await user.tab();
        } else {
          input.setSelectionRange(6, 6);
          fireEvent.keyDown(input, { key });
        }
        expect(onSelectionsChanged).toHaveBeenCalledWith([canada]);
        expect(
          getByRole('button', { name: 'Edit Canada' }),
        ).toBeInTheDocument();
        await act(async () => jest.advanceTimersByTime(200));
        expect(fetchSuggestions).toHaveBeenCalledTimes(1);
        expect(fetchSuggestions).toHaveBeenCalledWith('Can');
      } finally {
        jest.useRealTimers();
        debounceAction.mockImplementation(mockDebounce);
      }
    },
  );

  it('does not retain a known exact match across cleared input', async () => {
    const pending = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([{ name: 'Canada', code: 'CA' }])
      .mockReturnValueOnce(pending.promise);
    const onSelectionsChanged = jest.fn();
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Countries"
        fetchSuggestions={fetchSuggestions}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    const input = getByLabelText('Countries');
    input.focus();
    fireEvent.input(input, { target: { value: 'Can' } });
    await waitFor(() => expect(getByRole('option')).toBeInTheDocument());
    fireEvent.keyDown(input, { key: 'Escape' });
    fireEvent.input(input, { target: { value: 'Canada' } });
    input.blur();
    expect(onSelectionsChanged).not.toHaveBeenCalled();
    await act(async () => pending.resolve([{ name: 'Canada', code: 'CA' }]));
    expect(queryByRole('option')).not.toBeInTheDocument();
  });

  it('replaces known options when the current query completes with no results', async () => {
    const pending = deferred();
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([{ name: 'Canada', code: 'CA' }])
      .mockReturnValueOnce(pending.promise);
    const onSelectionsChanged = jest.fn();
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Countries"
        fetchSuggestions={fetchSuggestions}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    const input = getByLabelText('Countries');
    input.focus();
    fireEvent.input(input, { target: { value: 'Can' } });
    await waitFor(() => expect(getByRole('option')).toBeInTheDocument());
    fireEvent.input(input, { target: { value: 'Canada' } });
    expect(fetchSuggestions).toHaveBeenCalledTimes(2);
    expect(fetchSuggestions).toHaveBeenLastCalledWith('Canada');
    await act(async () => pending.resolve([]));
    expect(queryByRole('option')).not.toBeInTheDocument();
    input.blur();
    expect(onSelectionsChanged).not.toHaveBeenCalled();
  });

  it('does not select unreturned text or a known option from a replaced suggestion source', async () => {
    const fetchSuggestions = jest
      .fn()
      .mockResolvedValueOnce([{ name: 'Canada', code: 'CA' }])
      .mockReturnValue(new Promise(() => {}));
    const onSelectionsChanged = jest.fn();
    const { getByLabelText, getByRole, rerender } = render(
      <MultiSelectAutocomplete
        labelText="Countries"
        fetchSuggestions={fetchSuggestions}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    const input = getByLabelText('Countries');
    input.focus();
    fireEvent.input(input, { target: { value: 'Can' } });
    await waitFor(() => expect(getByRole('option')).toBeInTheDocument());
    fireEvent.input(input, { target: { value: 'Canadia' } });
    input.setSelectionRange(7, 7);
    fireEvent.keyDown(input, { key: ',' });
    expect(onSelectionsChanged).not.toHaveBeenCalled();

    rerender(
      <MultiSelectAutocomplete
        labelText="Countries"
        fetchSuggestions={() => new Promise(() => {})}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    fireEvent.input(input, { target: { value: 'Canada' } });
    input.blur();
    expect(onSelectionsChanged).not.toHaveBeenCalled();
  });

  it('retains a known static option for exact text completion while searching', async () => {
    const canada = { name: 'Canada', code: 'CA' };
    const onSelectionsChanged = jest.fn();
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Countries"
        staticSuggestions={[canada]}
        fetchSuggestions={() => new Promise(() => {})}
        onSelectionsChanged={onSelectionsChanged}
      />,
    );
    const input = getByLabelText('Countries');
    input.focus();
    await waitFor(() =>
      expect(getByRole('option', { name: 'Canada' })).toBeInTheDocument(),
    );
    fireEvent.input(input, { target: { value: 'Canada' } });
    expect(queryByRole('option')).not.toBeInTheDocument();
    input.blur();
    expect(onSelectionsChanged).toHaveBeenCalledWith([canada]);
  });

  it('recovers from a failed suggestion request without adding an unconfirmed custom option', async () => {
    const error = new Error('Network error');
    const consoleError = jest
      .spyOn(console, 'error')
      .mockImplementation(() => {});
    const fetchSuggestions = jest
      .fn()
      .mockRejectedValueOnce(error)
      .mockResolvedValueOnce([{ name: 'recovered' }]);
    try {
      const { getByLabelText, queryByRole, getByRole } = render(
        <MultiSelectAutocomplete
          labelText="Tags"
          fetchSuggestions={fetchSuggestions}
          allowUserDefinedSelections
        />,
      );
      const input = getByLabelText('Tags');
      input.focus();
      fireEvent.input(input, { target: { value: 'a' } });
      await waitFor(() =>
        expect(consoleError).toHaveBeenCalledWith(
          'Error fetching autocomplete suggestions:',
          error,
        ),
      );
      expect(queryByRole('option')).not.toBeInTheDocument();
      fireEvent.input(input, { target: { value: 'ab' } });
      await waitFor(() =>
        expect(getByRole('option', { name: 'recovered' })).toBeInTheDocument(),
      );
    } finally {
      consoleError.mockRestore();
    }
  });

  it('displays suggestions in a custom template, if provided', async () => {
    const Suggestion = ({ name }) => <span>custom suggestion: {name}</span>;
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
        SuggestionTemplate={Suggestion}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'a');

    await waitFor(() =>
      expect(
        getByRole('option', { name: 'custom suggestion: option1' }),
      ).toBeInTheDocument(),
    );
    expect(
      getByRole('option', { name: 'custom suggestion: option2' }),
    ).toBeInTheDocument();
  });

  it('when user-generated selections are allowed, displays search term as an option if no suggestions', async () => {
    const mockFetchSuggestions = jest.fn(async () => []);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
        allowUserDefinedSelections={true}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    userEvent.type(input, 'a');

    await waitFor(() =>
      expect(getByRole('option', { name: 'a' })).toBeInTheDocument(),
    );
  });

  it('selects an option by clicking', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    userEvent.type(input, 'a');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    userEvent.click(getByRole('option', { name: 'option1' }));

    // It should now be added to the list of selected items
    await waitFor(() =>
      expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument(),
    );
    expect(getByRole('button', { name: 'Remove option1' })).toBeInTheDocument();
  });

  it('selects an option by keyboard enter press', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    userEvent.type(input, 'a');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    userEvent.type(input, '{arrowdown}');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toHaveAttribute(
        'aria-selected',
        'true',
      ),
    );
    userEvent.type(input, '{enter}');

    // It should now be added to the list of selected items
    await waitFor(() =>
      expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument(),
    );
    expect(getByRole('button', { name: 'Remove option1' })).toBeInTheDocument();
  });

  it('sets aria-activedescendant to the active option id when navigating suggestions', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    userEvent.type(input, 'a');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    userEvent.type(input, '{arrowdown}');

    await waitFor(() =>
      expect(input).toHaveAttribute('aria-activedescendant', 'option1'),
    );
  });

  it('should select current text on spacebar press, when it matches a suggestion', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'option1 ');

    // It should now be added to the list of selected items
    await waitFor(() =>
      expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument(),
    );
    expect(getByRole('button', { name: 'Remove option1' })).toBeInTheDocument();
  });

  it('should select current text on comma press, when it matches a suggestion', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    userEvent.type(input, 'option1,');

    // It should now be added to the list of selected items
    await waitFor(() =>
      expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument(),
    );
    expect(getByRole('button', { name: 'Remove option1' })).toBeInTheDocument();
  });

  it('should select current text, when it does not match a suggestion, but user generated selections are allowed', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
        allowUserDefinedSelections={true}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'example ');

    // It should now be added to the list of selected items
    await waitFor(() =>
      expect(getByRole('button', { name: 'Edit example' })).toBeInTheDocument(),
    );
    expect(getByRole('button', { name: 'Remove example' })).toBeInTheDocument();
  });

  it("doesn't select manual text entry if already selected", async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole, getAllByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        defaultValue={[{ name: 'option1' }]}
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    // Item should already be selected, as passed as a default value
    expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument();

    const input = getByLabelText('Example label');
    input.focus();
    // Try to select the same value by manually typing
    await userEvent.type(input, 'option1,');

    // Verify there is still only one selected 'option1', and text field has not been cleared
    expect(input).toHaveValue('option1');
    expect(getAllByRole('button', { name: 'Edit option1' })).toHaveLength(1);
  });

  it('displays selections in a custom template, if provided', async () => {
    const Selection = ({ name }) => <button>Selected: {name}</button>;

    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
        SelectionTemplate={Selection}
      />,
    );

    const input = getByLabelText('Example label');

    await userEvent.type(input, 'option1,');

    // It should now be added to the list of selected items using the custom template
    await waitFor(() =>
      expect(
        getByRole('button', { name: 'Selected: option1' }),
      ).toBeInTheDocument(),
    );
  });

  it('edits a selection', async () => {
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => []}
        defaultValue={[{ name: 'one' }]}
      />,
    );

    getByRole('button', { name: 'Edit one' }).click();

    // Selection disappears
    await waitFor(() =>
      expect(
        queryByRole('button', { name: 'Edit one' }),
      ).not.toBeInTheDocument(),
    );

    // Input is focused and pre-filled with value
    const input = getByLabelText('Example label');
    await waitFor(() => expect(input).toHaveValue('one'));
    expect(input).toHaveFocus();
  });

  it('passes an edit callback to custom selection template', async () => {
    const Selection = ({ name, onEdit }) => (
      <button onClick={onEdit}>Selected: {name}</button>
    );

    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        defaultValue={[{ name: 'one' }]}
        fetchSuggestions={() => []}
        SelectionTemplate={Selection}
      />,
    );

    getByRole('button', { name: 'Selected: one' }).click();

    // Selection disappears
    await waitFor(() =>
      expect(
        queryByRole('button', { name: 'Selected: one' }),
      ).not.toBeInTheDocument(),
    );

    // Input is focused and pre-filled with value
    const input = getByLabelText('Example label');
    await waitFor(() => expect(input).toHaveValue('one'));
    expect(input).toHaveFocus();
  });

  it('deletes a selection', async () => {
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => []}
        defaultValue={[{ name: 'one' }]}
      />,
    );

    getByRole('button', { name: 'Remove one' }).click();

    // Selection disappears
    await waitFor(() =>
      expect(
        queryByRole('button', { name: 'Remove one' }),
      ).not.toBeInTheDocument(),
    );

    // Input is re-focused
    expect(getByLabelText('Example label')).toHaveFocus();
  });

  it('passes a deselect callback to custom selection template', async () => {
    const Selection = ({ name, onDeselect }) => (
      <button onClick={onDeselect}>Selected: {name}</button>
    );

    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        defaultValue={[{ name: 'one' }]}
        fetchSuggestions={() => []}
        SelectionTemplate={Selection}
      />,
    );

    getByRole('button', { name: 'Selected: one' }).click();

    // Selection disappears
    await waitFor(() =>
      expect(
        queryByRole('button', { name: 'Selected: one' }),
      ).not.toBeInTheDocument(),
    );

    // Input is re-focused
    expect(getByLabelText('Example label')).toHaveFocus();
  });

  it('closes dropdown and selects current input value on blur if it matches a suggestion', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'option1');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    input.blur();

    // Dropdown should no longer be visible
    await waitFor(() =>
      expect(queryByRole('option', { name: 'option1' })).toBeNull(),
    );

    // Text value should be selected
    expect(getByRole('button', { name: 'Edit option1' })).toBeInTheDocument();
    expect(getByRole('button', { name: 'Remove option1' })).toBeInTheDocument();
  });

  it('clears input without selecting text on blur if no matching suggestion', async () => {
    const { getByLabelText, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => []}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'example');

    input.blur();

    // Text value should not be selected
    expect(
      queryByRole('button', { name: 'Edit example' }),
    ).not.toBeInTheDocument();
    expect(
      queryByRole('button', { name: 'Remove example' }),
    ).not.toBeInTheDocument();

    // Input should be cleared
    expect(input).toHaveValue('');
  });

  it('closes the open suggestions list on blur when the input matches no suggestion', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'opt');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    input.blur();

    await waitFor(() => {
      expect(input).toHaveValue('');
      expect(
        queryByRole('option', { name: 'option1' }),
      ).not.toBeInTheDocument();
    });
  });

  it('clears input and selects current text on blur if no matching suggestion and user-defined selections are permitted', async () => {
    const { getByLabelText, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => []}
        allowUserDefinedSelections={true}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'example');

    input.blur();

    await waitFor(() => {
      // Text value should be selected
      expect(
        queryByRole('button', { name: 'Edit example' }),
      ).toBeInTheDocument();
      expect(
        queryByRole('button', { name: 'Remove example' }),
      ).toBeInTheDocument();

      // Input should be cleared
      expect(input).toHaveValue('');
    });
  });

  it('clears the input on Escape press', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, 'a');

    await waitFor(() =>
      expect(getByRole('option', { name: 'option1' })).toBeInTheDocument(),
    );

    userEvent.keyboard('{Escape}');

    await waitFor(() =>
      expect(queryByRole('option', { name: 'option1' })).toBeNull(),
    );

    expect(input).toHaveValue('');
  });

  it('Edits previous selection (if exists) on backspace press in empty input', async () => {
    const { getByLabelText, getByRole, queryByRole } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        defaultValue={[{ name: 'example' }]}
        fetchSuggestions={() => []}
      />,
    );

    // Selection should be present as passed as a default value
    expect(getByRole('button', { name: 'Edit example' })).toBeInTheDocument();

    const input = getByLabelText('Example label');
    input.focus();
    await userEvent.type(input, '{backspace}');

    await waitFor(() => expect(input).toHaveValue('example'));
    expect(queryByRole('button', { name: 'Edit example' })).toBeNull();
  });

  it('Prohibits entering special characters', async () => {
    const { getByLabelText } = render(
      <MultiSelectAutocomplete
        labelText="Example label"
        fetchSuggestions={() => []}
      />,
    );

    const input = getByLabelText('Example label');
    await userEvent.type(input, '!@£$%^&*()a1');
    expect(input).toHaveValue('a1');
  });

  it('shows a message and prevents selections when maximum is reached', async () => {
    const mockFetchSuggestions = jest.fn(async () => [
      { name: 'option1' },
      { name: 'option2' },
    ]);

    const {
      getByLabelText,
      getByRole,
      queryByText,
      getByText,
      queryAllByRole,
    } = render(
      <MultiSelectAutocomplete
        maxSelections={2}
        defaultValue={[{ name: 'defaultSelection' }]}
        labelText="Example label"
        fetchSuggestions={mockFetchSuggestions}
      />,
    );

    const input = getByLabelText('Example label');
    input.focus();

    // Max selections not yet reached
    expect(queryByText('Only 2 selections allowed')).toBeNull();
    expect(input).toHaveAttribute('aria-disabled', 'false');

    await userEvent.type(input, 'option1,');

    // Make sure option has been selected
    await waitFor(() => getByRole('button', { name: 'Edit option1' }));

    // Check input is in the max reached state
    expect(input).toHaveAttribute('placeholder', '');
    expect(getByText('Only 2 selections allowed')).toBeInTheDocument();
    expect(input).toHaveAttribute('aria-disabled', 'true');

    // Start typing and make sure further options not shown
    await userEvent.type(input, 'option2');
    expect(queryAllByRole('option')).toHaveLength(0);
    expect(getByText('Only 2 selections allowed')).toBeInTheDocument();

    // Try to select a value by typing a comma
    await userEvent.type(input, ',');
    // Verify the selection wasn't made, and the text is still in the input
    expect(input).toHaveValue('option2');
  });
});
