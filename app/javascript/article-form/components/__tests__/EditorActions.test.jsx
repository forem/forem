import { h } from 'preact';
import { useState } from 'preact/hooks';
import { render, within } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';
import '@testing-library/jest-dom';
import { EditorActions } from '../EditorActions';

describe('<EditorActions />', () => {
  beforeEach(() => {
    window.I18n = {
      t: jest.fn((key) => key),
    };
  });

  it('renders the scheduled footer pill with a formatted title for a future schedule date', () => {
    const futureYear = new Date().getFullYear() + 2;
    const publishedAtDate = `${futureYear}-11-03`;
    const publishedAtTime = '14:30';

    const { getByRole } = render(
      <EditorActions
        onSaveDraft={jest.fn()}
        onPublish={jest.fn()}
        onClearChanges={jest.fn()}
        published={false}
        publishedAtDate={publishedAtDate}
        publishedAtTime={publishedAtTime}
        schedulingEnabled
        edited={false}
        version="v2"
        passedData={{
          publishedAtDate,
          publishedAtTime,
          canonicalUrl: '',
          series: '',
        }}
        onConfigChange={jest.fn()}
        submitting={false}
        previewLoading={false}
        switchHelpContext={jest.fn()}
      />,
    );

    const scheduledPill = getByRole('button', {
      name: /Scheduled/i,
      hidden: true,
    });
    expect(scheduledPill).toHaveAttribute(
      'title',
      `November 3, ${futureYear} at 2:30 PM`,
    );
  });

  describe('AI disclosure at publish', () => {
    const renderEditor = ({
      onPublish,
      bodyMarkdown = '',
      publishedAtWas,
      ...props
    }) => {
      const Editor = () => {
        const [level, setLevel] = useState('not_disclosed');
        return (
          <EditorActions
            onSaveDraft={jest.fn()}
            onPublish={onPublish}
            onClearChanges={jest.fn()}
            published={false}
            publishedAtDate=""
            publishedAtTime=""
            edited={false}
            version="v2"
            passedData={{
              aiDisclosureEnabled: true,
              aiDisclosureLevel: level,
              bodyMarkdown,
              publishedAtWas,
            }}
            onConfigChange={(event) => setLevel(event.target.value)}
            submitting={false}
            previewLoading={false}
            switchHelpContext={jest.fn()}
            {...props}
          />
        );
      };
      return render(<Editor />);
    };
    const publish = /article_form_publish/;
    const save = /article_form_save_changes/;

    it('asks for a choice first, then publishes from the dialog', async () => {
      const onPublish = jest.fn();
      const { getByRole, queryByRole } = renderEditor({ onPublish });

      await userEvent.click(getByRole('button', { name: publish }));
      expect(onPublish).not.toHaveBeenCalled();
      const dialog = within(getByRole('dialog'));
      expect(dialog.getByRole('button', { name: publish })).toBeDisabled();

      await userEvent.click(
        dialog.getByRole('radio', { name: 'Not disclosed' }),
      );
      await userEvent.click(dialog.getByRole('button', { name: publish }));
      expect(onPublish).toHaveBeenCalledTimes(1);
      expect(queryByRole('dialog')).not.toBeInTheDocument();
    });

    it('suggests a level and quotes the post, without choosing it', async () => {
      const { getByRole } = renderEditor({
        onPublish: jest.fn(),
        bodyMarkdown: 'Hi.\n\n*Drafted with help from Claude.*',
      });

      await userEvent.click(getByRole('button', { name: publish }));
      const dialog = within(getByRole('dialog'));
      expect(dialog.getByText('Drafted with help from Claude')).toBeVisible();
      expect(dialog.getByText('Suggested')).toBeVisible();
      const suggested = dialog.getByRole('radio', {
        name: 'Some AI (AI-assisted)',
      });
      expect(suggested).not.toBeChecked();
      expect(suggested).toHaveAccessibleDescription(/^Suggested /);
      expect(
        dialog.getByRole('radio', { name: 'No AI' }),
      ).not.toHaveAccessibleDescription(/Suggested/);
    });

    it('asks before a scheduled post is published early', async () => {
      const onPublish = jest.fn();
      const { getByRole } = renderEditor({
        onPublish,
        published: true,
        publishedAtWas: `${new Date().getFullYear() + 1}-11-03 14:30`,
      });

      await userEvent.click(getByRole('button', { name: publish }));
      expect(onPublish).not.toHaveBeenCalled();
      expect(getByRole('dialog')).toBeInTheDocument();
    });

    it.each([
      ['a published post', { published: true }],
      ['the basic Markdown editor', { version: 'v1' }],
    ])('does not block %s', async (_name, props) => {
      const onPublish = jest.fn();
      const { getByRole } = renderEditor({ onPublish, ...props });

      await userEvent.click(getByRole('button', { name: save }));
      expect(onPublish).toHaveBeenCalledTimes(1);
    });
  });
});
