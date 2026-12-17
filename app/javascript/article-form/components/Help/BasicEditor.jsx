import { h } from 'preact';
import PropTypes from 'prop-types';
import { Icon } from '@crayons/Icons';
import PostIcon from '@images/post.svg';

export const BasicEditor = ({ openModal, labels = {} }) => (
  <section
    data-testid="basic-editor-help"
    className="crayons-article-form__help"
  >
    <h2>
      <Icon src={PostIcon} aria-hidden="true" />
      {labels.heading || 'Basic Markdown editor'}
    </h2>
    <p className="color-base-70 mb-2">
      {labels.description || 'Set your title, tags, and publishing status in'}{' '}
      <a
        href="#frontmatter"
        onClick={(event) => openModal('frontmatterShowing', event)}
      >
        Jekyll front matter
      </a>
      .
    </p>
    <a href="/settings/customization">
      {labels.settings || 'Switch editors in settings'}
    </a>
  </section>
);

BasicEditor.propTypes = {
  openModal: PropTypes.func.isRequired,
  labels: PropTypes.object,
};
