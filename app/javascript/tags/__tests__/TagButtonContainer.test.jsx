import '@testing-library/jest-dom';
import { h } from 'preact';
import { fireEvent, render, waitFor } from '@testing-library/preact';
import { Tag } from '../TagButtonContainer';
import { addSnackbarItem } from '../../Snackbar';

jest.mock('../../Snackbar', () => ({ addSnackbarItem: jest.fn() }));

describe('Tag card actions', () => {
  beforeEach(() => {
    global.fetch = jest.fn();
    global.browserStoreCache = jest.fn();
    addSnackbarItem.mockClear();
  });

  afterEach(() => {
    jest.restoreAllMocks();
  });

  it('waits for the current action before sending another action for the same tag', async () => {
    let resolve;
    fetch.mockReturnValue(
      new Promise((settle) => {
        resolve = settle;
      }),
    );

    const { getByRole } = render(
      <Tag id="1" name="ruby" isFollowing isHidden={false} />,
    );
    const following = getByRole('button', { name: 'Following tag: ruby' });
    const hide = getByRole('button', { name: 'Hide tag: ruby' });
    following.focus();
    fireEvent.click(following);
    fireEvent.click(following);
    fireEvent.click(hide);

    expect(fetch).toHaveBeenCalledTimes(1);
    expect(following).toHaveFocus();
    expect(following).toBeEnabled();
    expect(hide).toBeEnabled();
    expect(following).toHaveAttribute('aria-disabled', 'true');
    expect(hide).toHaveAttribute('aria-disabled', 'true');
    resolve({ ok: true });

    await waitFor(() => {
      expect(getByRole('button', { name: 'Follow tag: ruby' })).toHaveFocus();
      expect(following).toHaveAttribute('aria-disabled', 'false');
      expect(hide).toHaveAttribute('aria-disabled', 'false');
    });
    expect(global.browserStoreCache).toHaveBeenCalledTimes(1);
  });

  it('reports a successful action even when clearing the browser cache throws', async () => {
    jest.spyOn(console, 'error').mockImplementation(() => {});
    global.browserStoreCache.mockImplementation(() => {
      throw new DOMException('Storage is unavailable', 'SecurityError');
    });
    fetch.mockResolvedValue({ ok: true });
    const { getByRole } = render(
      <Tag id="1" name="ruby" isFollowing={false} isHidden={false} />,
    );
    const follow = getByRole('button', { name: 'Follow tag: ruby' });
    follow.focus();
    fireEvent.click(follow);

    await waitFor(() => {
      expect(
        getByRole('button', { name: 'Following tag: ruby' }),
      ).toHaveFocus();
      expect(follow).toHaveAttribute('aria-disabled', 'false');
    });
    expect(addSnackbarItem.mock.calls).toEqual([
      [{ message: 'You have followed ruby.', addCloseButton: true }],
    ]);
    expect(global.browserStoreCache).toHaveBeenCalledWith('remove');
    expect(fetch).toHaveBeenCalledTimes(1);
  });

  it('allows another action after an unsuccessful response', async () => {
    fetch
      .mockResolvedValueOnce({ ok: false })
      .mockResolvedValueOnce({ ok: true });
    const { getByRole } = render(
      <Tag id="1" name="ruby" isFollowing={false} isHidden={false} />,
    );
    const follow = getByRole('button', { name: 'Follow tag: ruby' });
    fireEvent.click(follow);

    await waitFor(() =>
      expect(addSnackbarItem).toHaveBeenCalledWith({
        message: 'An error has occurred.',
        addCloseButton: true,
      }),
    );
    expect(follow).toBeEnabled();
    expect(follow).toHaveAttribute('aria-disabled', 'false');
    expect(global.browserStoreCache).not.toHaveBeenCalled();
    fireEvent.click(follow);
    await waitFor(() =>
      expect(
        getByRole('button', { name: 'Following tag: ruby' }),
      ).toBeEnabled(),
    );
    expect(fetch).toHaveBeenCalledTimes(2);
  });

  it('reports a rejected request and leaves the tag available for retry', async () => {
    fetch
      .mockRejectedValueOnce(new Error('Network failure'))
      .mockResolvedValueOnce({ ok: true });
    const { getByRole } = render(
      <Tag id="1" name="ruby" isFollowing={false} isHidden={false} />,
    );
    const hide = getByRole('button', { name: 'Hide tag: ruby' });
    hide.focus();
    fireEvent.click(hide);

    await waitFor(() =>
      expect(addSnackbarItem).toHaveBeenCalledWith({
        message: 'An error has occurred.',
        addCloseButton: true,
      }),
    );
    expect(hide).toHaveFocus();
    expect(hide).toHaveAttribute('aria-disabled', 'false');
    expect(getByRole('button', { name: 'Follow tag: ruby' })).toBeEnabled();
    expect(global.browserStoreCache).not.toHaveBeenCalled();

    fireEvent.click(hide);
    await waitFor(() =>
      expect(getByRole('button', { name: 'Unhide tag: ruby' })).toHaveFocus(),
    );
    expect(JSON.parse(fetch.mock.calls[1][1].body)).toMatchObject({
      verb: 'follow',
      explicit_points: -1,
    });
  });

  it('does not block an action on another tag', async () => {
    let resolve;
    fetch
      .mockReturnValueOnce(
        new Promise((settle) => {
          resolve = settle;
        }),
      )
      .mockResolvedValueOnce({ ok: true });
    const { getByRole } = render(
      <div>
        <Tag id="1" name="ruby" isFollowing={false} isHidden={false} />
        <Tag id="2" name="rails" isFollowing={false} isHidden={false} />
      </div>,
    );

    fireEvent.click(getByRole('button', { name: 'Follow tag: ruby' }));
    expect(getByRole('button', { name: 'Follow tag: rails' })).toBeEnabled();
    fireEvent.click(getByRole('button', { name: 'Follow tag: rails' }));
    expect(fetch).toHaveBeenCalledTimes(2);
    await waitFor(() =>
      expect(
        getByRole('button', { name: 'Following tag: rails' }),
      ).toBeEnabled(),
    );
    resolve({ ok: true });
    await waitFor(() =>
      expect(
        getByRole('button', { name: 'Following tag: ruby' }),
      ).toBeEnabled(),
    );
  });
});
