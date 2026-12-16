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
        <details className="fs-s my-1">
          <summary className="cursor-pointer">
            {labels.syntax || 'Common Markdown syntax'}
          </summary>
          <table className="crayons-card crayons-card--secondary crayons-table crayons-table--compact w-100 mt-2 mb-4 lh-tight">
            <tbody>
              <tr>
                <td className="ff-monospace">
                  # Header
                  <br />
                  ...
                  <br />
                  ###### Header
                </td>
                <td>
                  H1 Header
                  <br />
                  ...
                  <br />
                  H6 Header
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">*italics* or _italics_</td>
                <td>
                  <em>italics</em>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">**bold**</td>
                <td>
                  <strong>bold</strong>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">[Link](https://...)</td>
                <td>
                  <a href="https://forem.com">Link</a>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">
                  * item 1<br />* item 2
                </td>
                <td>
                  <ul class="list-disc ml-5">
                    <li>item 1</li>
                    <li>item 2</li>
                  </ul>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">
                  1. item 1<br />
                  2. item 2
                </td>
                <td>
                  <ul class="list-decimal ml-5">
                    <li>item 1</li>
                    <li>item 2</li>
                  </ul>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">&gt; quoted text</td>
                <td>
                  <span className="pl-2 border-0 border-solid border-l-2 border-base-50">
                    quoted text
                  </span>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">`inline code`</td>
                <td>
                  <code>inline code</code>
                </td>
              </tr>
              <tr>
                <td className="ff-monospace">
                  <span class="fs-xs">```</span>
                  <br />
                  code block
                  <br />
                  <span class="fs-xs">```</span>
                </td>
                <td>
                  <div class="highlight p-2 overflow-hidden">
                    <code>code block</code>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
          <a
            href="#markdown"
            onClick={(event) => openModal('markdownShowing', event)}
          >
            Markdown
          </a>
        </details>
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
