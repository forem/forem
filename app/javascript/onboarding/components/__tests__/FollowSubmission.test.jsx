import { h } from 'preact';
import { act, fireEvent, render, waitFor } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { i18nSupport } from '../../../__support__/i18n';
import { FollowUsers } from '../FollowUsers';
import { FollowTags } from '../FollowTags';
import { FollowSubforems } from '../FollowSubforems';

const deferred = () => {
  let resolve;
  const promise = new Promise((done) => {
    resolve = done;
  });
  return { promise, resolve };
};
const response = (data, ok = true) => ({ ok, json: async () => data });
const flush = () => new Promise((resolve) => setTimeout(resolve, 0));
const props = (next) => ({
  next,
  prev: jest.fn(),
  slidesCount: 5,
  currentSlideIndex: 1,
});

describe('onboarding follow submission', () => {
  const originalFetch = global.fetch;
  beforeEach(() => {
    i18nSupport();
    document.head.innerHTML = '<meta name="csrf-token" content="token">';
    document.body.dataset.default_email_optin_allowed = 'false';
    localStorage.clear();
    global.fetch = jest.fn();
  });
  afterEach(() => {
    global.fetch = originalFetch;
  });

  it('waits for the selected users to be saved before advancing', async () => {
    const pending = deferred();
    const next = jest.fn();
    global.fetch.mockImplementation((url) => {
      if (url === '/onboarding/users_and_organizations')
        return Promise.resolve(
          response([{ id: 1, name: 'Alice', type_identifier: 'user' }]),
        );
      if (url === '/api/follows') return pending.promise;
      return Promise.resolve(response({}));
    });
    const { findByText, getByRole } = render(<FollowUsers {...props(next)} />);
    await findByText('Alice');
    const submit = getByRole('button', { name: 'Continue' });
    submit.focus();
    fireEvent.click(submit);
    expect(next).not.toHaveBeenCalled();
    expect(submit).toHaveFocus();
    expect(submit).toBeEnabled();
    expect(submit).toHaveAttribute('aria-disabled', 'true');
    expect(getByRole('button', { name: /back to previous/i })).toBeDisabled();
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    expect(
      global.fetch.mock.calls.filter(([url]) => url === '/api/follows'),
    ).toHaveLength(1);
    await act(async () => pending.resolve(response({})));
    await waitFor(() => expect(next).toHaveBeenCalledTimes(1));
  });

  it('does not advance when saving a selected tag returns an error', async () => {
    const next = jest.fn();
    global.fetch.mockImplementation((url) =>
      Promise.resolve(
        url === '/onboarding/tags'
          ? response([{ id: 1, name: 'ruby', taggings_count: 1 }])
          : url === '/follows'
            ? response({}, false)
            : response({}),
      ),
    );
    const { findByTestId, getByRole, findByRole } = render(
      <FollowTags {...props(next)} />,
    );
    fireEvent.click(await findByTestId('onboarding-tag-item-1'));
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await act(async () => {
      await flush();
    });
    expect(next).not.toHaveBeenCalled();
    expect(await findByRole('alert')).toBeInTheDocument();
    expect(getByRole('button', { name: 'Continue' })).toBeEnabled();
  });

  it('does not clear the original subforem or advance after a rejected follow', async () => {
    localStorage.setItem('signup_subforem_id', '1');
    const next = jest.fn();
    global.fetch.mockImplementation((url) =>
      Promise.resolve(
        url === '/api/subforems'
          ? response([
              { id: 1, name: 'Ruby', domain: 'ruby.test', root: false },
            ])
          : url === '/follows'
            ? response({}, false)
            : response({}),
      ),
    );
    const { findByTestId, getByRole } = render(
      <FollowSubforems {...props(next)} />,
    );
    await findByTestId('onboarding-subforem-item-1');
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await act(async () => {
      await flush();
    });
    expect(next).not.toHaveBeenCalled();
    expect(localStorage.getItem('signup_subforem_id')).toBe('1');
  });

  it('retains successful tag writes and retries only unsuccessful selections', async () => {
    const next = jest.fn();
    const savedIds = [];
    let rejectSecond = true;
    global.fetch.mockImplementation(async (url, options) => {
      if (url === '/onboarding/tags')
        return response([
          { id: 1, name: 'ruby', taggings_count: 1 },
          { id: 2, name: 'rails', taggings_count: 2 },
        ]);
      if (url === '/follows') {
        const { followable_id } = JSON.parse(options.body);
        savedIds.push(followable_id);
        if (followable_id === 2 && rejectSecond) return response({}, false);
      }
      return response({});
    });
    const { findByTestId, getByRole, findByRole, getByText } = render(
      <FollowTags {...props(next)} />,
    );
    fireEvent.click(await findByTestId('onboarding-tag-item-1'));
    fireEvent.click(await findByTestId('onboarding-tag-item-2'));
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await findByRole('alert');
    expect(next).not.toHaveBeenCalled();
    const saved = getByRole('button', { name: 'Follow ruby' });
    expect(saved).toHaveAttribute('aria-disabled', 'true');
    expect(saved).toHaveTextContent('Saved');
    expect(saved.querySelector('input')).toBeDisabled();
    fireEvent.click(saved);
    expect(saved).toHaveAttribute('aria-pressed', 'true');
    fireEvent.keyDown(saved, { keyCode: 32 });
    expect(getByText('2 tags selected')).toBeInTheDocument();
    expect(savedIds).toEqual([1, 2]);
    rejectSecond = false;
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await waitFor(() => expect(next).toHaveBeenCalledTimes(1));
    expect(savedIds).toEqual([1, 2, 2]);
  });

  it('keeps saved communities selected and lets users skip a failed follow', async () => {
    const next = jest.fn();
    const writes = [];
    global.fetch.mockImplementation(async (url, options) => {
      if (url === '/api/subforems')
        return response([
          { id: 1, name: 'Ruby', domain: 'ruby.test' },
          { id: 2, name: 'Rails', domain: 'rails.test' },
        ]);
      if (url === '/follows') {
        const { followable_id, verb } = JSON.parse(options.body);
        writes.push([followable_id, verb]);
        return response({}, followable_id === 1);
      }
      return response({});
    });
    const { findByRole, getByRole } = render(
      <FollowSubforems {...props(next)} />,
    );
    const saved = await findByRole('button', { name: 'Follow Ruby' });
    const failed = getByRole('button', { name: 'Follow Rails' });
    const submit = getByRole('button', { name: 'Continue' });
    fireEvent.click(saved);
    fireEvent.click(failed);
    fireEvent.click(submit);
    await findByRole('alert');
    expect(saved).toHaveAttribute('aria-disabled', 'true');
    expect(saved.querySelector('input')).toBeDisabled();
    expect(saved).toHaveTextContent('Saved');
    fireEvent.keyDown(saved, { keyCode: 13 });
    expect(saved).toHaveAttribute('aria-pressed', 'true');
    fireEvent.click(failed);
    expect(failed).toHaveAttribute('aria-pressed', 'false');
    fireEvent.click(submit);
    await waitFor(() => expect(next).toHaveBeenCalledTimes(1));
    expect(writes).toEqual([
      [1, 'follow'],
      [2, 'follow'],
    ]);
  });

  it('allows retrying a failed users request without advancing prematurely', async () => {
    const next = jest.fn();
    let rejected = true;
    global.fetch.mockImplementation(async (url) => {
      if (url === '/onboarding/users_and_organizations')
        return response([{ id: 1, name: 'Alice', type_identifier: 'user' }]);
      if (url === '/api/follows' && rejected) throw new Error('Offline');
      return response({});
    });
    const { findByText, getByRole, findByRole } = render(
      <FollowUsers {...props(next)} />,
    );
    await findByText('Alice');
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await findByRole('alert');
    expect(next).not.toHaveBeenCalled();
    expect(getByRole('button', { name: 'Continue' })).toBeEnabled();
    rejected = false;
    fireEvent.click(getByRole('button', { name: 'Continue' }));
    await waitFor(() => expect(next).toHaveBeenCalledTimes(1));
  });
});
