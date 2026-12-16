import { h } from 'preact';
import { fireEvent, render, within } from '@testing-library/preact';
import '@testing-library/jest-dom';
import { axe } from 'jest-axe';
import { Help } from '../Help';
import { EditorLabels } from '../../EditorLabels';

const labels = {
  title_tips: {
    heading: 'Choosing a title',
    points: ['Describe the problem.', 'Name the tool.'],
  },
  tag_tips: { heading: 'Choosing tags', points: ['Use up to four tags.'] },
  publishing_tips: {
    heading: 'Before you publish',
    points: ['Check your links.'],
  },
  reference: 'Quick reference',
  guide: 'Editor guide',
  liquid: 'Liquid tags',
  words: 'Words',
  read_time: 'Est. read time',
  minutes: 'min',
};

const renderHelp = (help) =>
  render(
    <EditorLabels.Provider value={labels}>
      {help}
      <div id="editor-guide-sidecar" hidden />
    </EditorLabels.Provider>,
  );

describe('<Help />', () => {
  it('should have no a11y violations', async () => {
    const { container } = renderHelp(
      <Help previewShowing={false} helpFor={null} version="v1" />,
    );
    const results = await axe(container);

    expect(results).toHaveNoViolations();
  });

  it('keeps publishing tips and references in preview instead of field help', () => {
    const { queryByTestId } = renderHelp(
      <Help previewShowing helpFor={null} version="v1" />,
    );
    expect(queryByTestId('article-form__help-section')).not.toBeInTheDocument();
    expect(queryByTestId('article-publishing-tips')).toHaveTextContent(
      'Check your links.',
    );
  });

  it('shows help for the given section when in edit mode', () => {
    const { getByTestId, getByRole } = renderHelp(
      <Help previewShowing={false} helpFor="article-form-title" version="v1" />,
    );
    const articleTitle = within(getByTestId('title-help'));

    expect(getByTestId('article-form__help-section')).toBeInTheDocument();
    expect(
      getByRole('heading', { name: /choosing a title/i }),
    ).toBeInTheDocument();

    expect(
      articleTitle.getAllByRole('listitem').map((item) => item.textContent),
    ).toEqual(labels.title_tips.points);
  });

  it('shows the correct help for v1', () => {
    const { queryByTestId, getByTestId } = renderHelp(
      <Help previewShowing={false} helpFor={null} version="v1" />,
    );

    expect(getByTestId('article-form__help-section')).toBeInTheDocument();
    expect(getByTestId('basic-editor-help')).toBeInTheDocument();
    expect(getByTestId('format-help')).toBeInTheDocument();
    expect(getByTestId('article-publishing-tips')).toBeInTheDocument();

    expect(queryByTestId('title-help')).not.toBeInTheDocument();
    expect(queryByTestId('basic-tag-input-help')).not.toBeInTheDocument();
  });

  describe('with the appropriate v2 help sections', () => {
    it('shows the article-form-title', () => {
      const { queryByTestId, getByTestId } = renderHelp(
        <Help
          previewShowing={false}
          helpFor="article-form-title"
          version="v2"
        />,
      );

      expect(getByTestId('article-form__help-section')).toBeInTheDocument();
      expect(getByTestId('title-help')).toBeInTheDocument();

      expect(queryByTestId('basic-editor-help')).not.toBeInTheDocument();
      expect(queryByTestId('format-help')).not.toBeInTheDocument();
      expect(queryByTestId('basic-tag-input-help')).not.toBeInTheDocument();
    });

    it('shows the article_body_markdown', () => {
      const { queryByTestId, getByTestId } = renderHelp(
        <Help
          previewShowing={false}
          helpFor="article_body_markdown"
          version="v2"
        />,
      );

      expect(getByTestId('article-form__help-section')).toBeInTheDocument();
      expect(getByTestId('format-help')).toBeInTheDocument();

      expect(queryByTestId('basic-editor-help')).not.toBeInTheDocument();
      expect(queryByTestId('title-help')).not.toBeInTheDocument();
      expect(queryByTestId('basic-tag-input-help')).not.toBeInTheDocument();
    });

    it('shows the tag-input', () => {
      const { queryByTestId, getByTestId } = renderHelp(
        <Help previewShowing={false} helpFor="tag-input" version="v2" />,
      );

      expect(queryByTestId('article-form__help-section')).toBeInTheDocument();
      expect(getByTestId('basic-tag-input-help')).toBeInTheDocument();

      expect(queryByTestId('basic-editor-help')).not.toBeInTheDocument();
      expect(queryByTestId('format-help')).not.toBeInTheDocument();
      expect(queryByTestId('title-help')).not.toBeInTheDocument();
    });
  });

  it('opens the guide without submitting the form', () => {
    const onGuide = jest.fn();
    document.addEventListener('toggle-editor-guide', onGuide, { once: true });
    const { getByRole } = renderHelp(
      <Help previewShowing={false} version="v2" />,
    );
    const guide = getByRole('button', { name: 'Editor guide' });
    expect(guide).toHaveAttribute('type', 'button');
    fireEvent.click(guide);
    expect(onGuide).toHaveBeenCalledTimes(1);
  });

  it('can open the Markdown reference while previewing', () => {
    const { getByRole } = renderHelp(<Help previewShowing version="v2" />);
    fireEvent.click(getByRole('button', { name: 'Markdown' }));
    expect(getByRole('dialog', { name: 'Markdown' })).toBeInTheDocument();
  });
});
