import { h } from 'preact';
import PropTypes from 'prop-types';
import { Icon } from '@crayons/Icons';
import TipIcon from '@images/markdown.svg';

export const EditorFormattingHelp = ({ openModal, labels = {} }) => (
  <div
    data-testid="format-help"
    className="crayons-article-form__help crayons-article-form__help--body"
  >
    <h2>
      <Icon src={TipIcon} aria-hidden="true" />
      {labels.heading || 'Editor Basics'}
    </h2>
    <ul className="list-disc color-base-70">
      <li className="list-none">
        <a
          href="#markdown"
          onClick={(event) => openModal('markdownShowing', event)}
        >
          {labels.syntax || 'Common Markdown syntax'}
        </a>
        <br />
        <code>
          **<strong>Aa</strong>** · *<em>Aa</em>* · `x`
        </code>
      </li>
      <li>
        {labels.drag || 'Paste or drag images into the body of your post.'}
      </li>
      <li>
        <a
          href="#liquid"
          onClick={(event) => openModal('liquidShowing', event)}
        >
          {labels.embeds || 'Supported embeds'}
        </a>
        <br />
        <code>{'{% embed https://... %}'}</code>
      </li>
      <li>
        <a href="/agent_sessions/new" target="_blank" rel="noopener noreferrer">
          {labels.sessions || 'Upload a coding agent session'}
        </a>
        <br />
        {labels.slices || 'Include the whole session or a named slice.'}
        <br />
        <code>{'{% agent_session ID %}'}</code>
        <br />
        <code>{'{% agent_session ID planning %}'}</code>
      </li>
    </ul>
  </div>
);

EditorFormattingHelp.propTypes = {
  openModal: PropTypes.func.isRequired,
  labels: PropTypes.object,
};
