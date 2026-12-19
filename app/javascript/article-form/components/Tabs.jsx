import { h } from 'preact';
import PropTypes from 'prop-types';
import { Icon } from '@crayons/Icons';
import PencilIcon from '@images/pencil.svg';
import EyeIcon from '@images/eye.svg';

export const Tabs = ({ onPreview, previewShowing, labels }) => {
  return (
    <nav
      className="crayons-article-form__tabs crayons-tabs ml-auto"
      aria-label={labels?.modes || 'View post modes'}
    >
      <ul className="crayons-tabs__list">
        <li>
          <button
            data-text="Edit"
            className={`crayons-tabs__item ${
              previewShowing ? '' : 'crayons-tabs__item--current'
            }`}
            onClick={(e) => {
              previewShowing && onPreview(e);
            }}
            type="button"
            aria-current={previewShowing ? null : 'page'}
          >
            {labels && <Icon src={PencilIcon} aria-hidden="true" />}
            {labels?.edit || 'Edit'}
          </button>
        </li>
        <li>
          <button
            data-text="Preview"
            className={`crayons-tabs__item ${
              previewShowing ? 'crayons-tabs__item--current' : ''
            }`}
            onClick={(e) => {
              !previewShowing && onPreview(e);
            }}
            type="button"
            aria-current={previewShowing ? 'page' : null}
          >
            {labels && <Icon src={EyeIcon} aria-hidden="true" />}
            {labels?.preview || 'Preview'}
          </button>
        </li>
      </ul>
    </nav>
  );
};

Tabs.propTypes = {
  labels: PropTypes.object,
  previewShowing: PropTypes.bool.isRequired,
  onPreview: PropTypes.func.isRequired,
};

Tabs.displayName = 'Tabs';
