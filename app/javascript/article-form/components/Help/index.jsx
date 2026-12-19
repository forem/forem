import { h, Fragment } from 'preact';
import { createPortal } from 'preact/compat';
import { useCallback, useContext, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { EditorLabels } from '../../EditorLabels';
import { BasicEditor } from './BasicEditor';
import { EditorFormattingHelp } from './EditorFormattingHelp';
import { ArticleTips } from './ArticleTips';
import { ReferenceLibrary } from './ReferenceLibrary';
import { Icon, Modal } from '@crayons';
import MarkdownIcon from '@images/markdown.svg';
import CodeIcon from '@images/code.svg';
import BookIcon from '@images/book.svg';
import ChevronIcon from '@images/chevron-right.svg';

const renderModal = (onClose, title, selector) => {
  const helpHtml = document.getElementById(selector)?.innerHTML;

  return (
    <Modal onClose={onClose} title={title}>
      <div
        // eslint-disable-next-line react/no-danger
        dangerouslySetInnerHTML={{ __html: helpHtml }}
      />
    </Modal>
  );
};

/**
 * Renders help component for given section
 * @param {object} props Component properties
 * @param {boolean} props.previewShowing Boolean to decide if to show the preview
 * @param {string} props.helpFor Section for which help is shown
 * @param {string} props.version Version of the editor used for article
 *
 * @returns Help component for the given section
 */
export const Help = ({ previewShowing, helpFor, version }) => {
  const labels = useContext(EditorLabels);
  const [activeHelp, setActiveHelp] = useState(null);
  const openModal = (section, event) => {
    // Leave the draft's URL (and its local storage key) intact.
    event?.preventDefault();
    setActiveHelp(section);
  };
  const closeModal = useCallback(() => setActiveHelp(null), []);
  const guideLinks = document.getElementById('editor-reference-links');
  const referenceLinks = (
    <>
      <button type="button" onClick={() => openModal('markdownShowing')}>
        <Icon src={MarkdownIcon} aria-hidden="true" />
        Markdown
        <Icon src={ChevronIcon} aria-hidden="true" />
      </button>
      <button type="button" onClick={() => openModal('liquidShowing')}>
        <Icon src={CodeIcon} aria-hidden="true" />
        {labels.liquid}
        <Icon src={ChevronIcon} aria-hidden="true" />
      </button>
    </>
  );

  return (
    <>
      <aside className="crayons-article-form__aside">
        {previewShowing ? (
          <ArticleTips section="publishing" tips={labels.publishing_tips} />
        ) : (
          <div
            data-testid="article-form__help-section"
            className="article-editor__tips"
          >
            {version === 'v1' && (
              <BasicEditor openModal={openModal} labels={labels.basic} />
            )}
            {(helpFor === 'article_body_markdown' || version === 'v1') && (
              <EditorFormattingHelp
                openModal={openModal}
                labels={labels.formatting}
              />
            )}
            {(helpFor === 'article-form-title' ||
              (version === 'v2' && !helpFor)) && (
              <ArticleTips section="title" tips={labels.title_tips} />
            )}
            {helpFor === 'tag-input' && (
              <ArticleTips section="tags" tips={labels.tag_tips} />
            )}
            {(helpFor === 'editor-actions' || version === 'v1') && (
              <ArticleTips section="publishing" tips={labels.publishing_tips} />
            )}
          </div>
        )}
        {labels.reference && (
          <section className="article-editor__reference">
            <h2>{labels.reference}</h2>
            {referenceLinks}
            <button
              type="button"
              aria-controls="editor-guide-sidecar"
              onClick={() =>
                document.dispatchEvent(new Event('toggle-editor-guide'))
              }
            >
              <Icon src={BookIcon} aria-hidden="true" />
              {labels.guide}
              <Icon src={ChevronIcon} aria-hidden="true" />
            </button>
          </section>
        )}
      </aside>
      {guideLinks && createPortal(referenceLinks, guideLinks)}
      {(activeHelp === 'liquidShowing' || activeHelp === 'markdownShowing') &&
        (labels.library ? (
          <ReferenceLibrary
            library={labels.library}
            markdown={activeHelp === 'markdownShowing'}
            onClose={closeModal}
          />
        ) : // Pages cached before the searchable guide have the static partials.
        activeHelp === 'liquidShowing' ? (
          renderModal(
            closeModal,
            labels.liquid || '🌊 Liquid Tags',
            'editor-liquid-help',
          )
        ) : (
          renderModal(closeModal, 'Markdown', 'editor-markdown-help')
        ))}
      {activeHelp === 'frontmatterShowing' &&
        renderModal(
          closeModal,
          'Jekyll Front Matter',
          'editor-frontmatter-help',
        )}
    </>
  );
};

Help.defaultProps = {
  helpFor: '',
};

Help.propTypes = {
  previewShowing: PropTypes.bool.isRequired,
  helpFor: PropTypes.string,
  version: PropTypes.string.isRequired,
};

Help.displayName = 'Help';
