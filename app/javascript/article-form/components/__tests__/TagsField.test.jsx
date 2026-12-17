import { h } from 'preact';
import { act, fireEvent, render } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { TagsField } from '../TagsField';
import { fetchSearch } from '@utilities/search';

jest.mock('@utilities/search', () => ({ fetchSearch: jest.fn() }));

describe('Saved article tags', () => {
  const originalAlgolia = document.body.dataset.algoliaId;
  const originalFetch = window.fetch;
  beforeEach(() => {
    document.body.dataset.algoliaId = '';
    window.fetch = jest.fn().mockResolvedValue({ json: async () => [] });
  });

  afterEach(() => {
    window.fetch = originalFetch;
    if (originalAlgolia === undefined) delete document.body.dataset.algoliaId;
    else document.body.dataset.algoliaId = originalAlgolia;
  });

  it('shows saved names immediately and keeps removals made before the color lookup finishes', async () => {
    let complete;
    const metadata = new Promise((resolve) => {
      complete = resolve;
    });
    fetchSearch.mockReturnValueOnce(metadata);
    const onInput = jest.fn();
    const { getByRole, queryByRole } = render(
      <TagsField defaultValue="css" onInput={onInput} />,
    );
    fireEvent.click(getByRole('button', { name: 'Remove css' }));
    expect(onInput).toHaveBeenCalledWith('');
    await act(async () => {
      complete({ result: [{ name: 'css', bg_color_hex: '#123456' }] });
      await metadata;
    });
    expect(queryByRole('button', { name: 'Remove css' })).toBeNull();
  });
});
