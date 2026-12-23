import { h } from 'preact';
import { render, within } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';
import '@testing-library/jest-dom';
import { ArticleForm } from '../articleForm';
import { submitArticle } from '../actions';

jest.mock('linkstate', () => jest.fn());

jest.mock('../../utilities/gist');

jest.mock('../actions', () => ({
  submitArticle: jest.fn(),
  previewArticle: jest.fn(),
  acceptedCoAuthorInvitees: jest.fn(() => []),
}));

jest.mock('../components', () => ({
  EditorActions: jest.requireActual('../components/EditorActions')
    .EditorActions,
  Form: () => null,
  Header: () => null,
  Help: () => null,
  Preview: () => null,
}));

describe('<ArticleForm /> AI disclosure', () => {
  const publish = /article_form_publish/;

  beforeEach(() => {
    localStorage.clear();
    submitArticle.mockReset();
    jest.spyOn(window, 'confirm').mockReturnValue(true);
  });

  afterEach(() => {
    window.confirm.mockRestore();
  });

  it.each(['Not disclosed', 'Some AI (AI-assisted)'])(
    'asks again after reverting the choice %s',
    async (choice) => {
      const { getByRole } = render(
        <ArticleForm
          version="v2"
          article={JSON.stringify({
            id: 1,
            title: 'A title',
            body_markdown: '',
          })}
          organizations="[]"
          siteLogo="/logo.png"
          schedulingEnabled
          coverImageHeight="420"
          coverImageCrop="1000x420"
          aiAvailable={false}
          aiDisclosureEnabled
        />,
      );

      await userEvent.click(
        getByRole('button', { name: 'AI Disclosure options' }),
      );
      await userEvent.click(getByRole('radio', { name: choice }));
      await userEvent.click(getByRole('button', { name: 'Done' }));
      await userEvent.click(
        getByRole('button', { name: 'Revert new changes' }),
      );
      await userEvent.click(getByRole('button', { name: publish }));

      const dialog = within(getByRole('dialog'));
      expect(dialog.getByRole('radio', { name: choice })).not.toBeChecked();
      expect(dialog.getByRole('button', { name: publish })).toBeDisabled();
      expect(submitArticle).not.toHaveBeenCalled();
    },
  );
});
