import { h } from 'preact';
import PropTypes from 'prop-types';
import { OrganizationPicker } from '../../organization/OrganizationPicker';
import { Icon } from '@crayons/Icons';
import UserIcon from '@images/user-line.svg';
import OrganizationIcon from '@images/organization.svg';

export const PageTitle = ({
  labels = {},
  organizations,
  organizationId,
  onToggle,
  previewLoading,
}) => {
  return (
    <div className="article-editor__identity">
      <h1>
        {previewLoading
          ? labels.loading || 'Loading preview'
          : labels.heading || 'Create Post'}
      </h1>
      {organizations && organizations.length > 0 && (
        <div className="article-editor__account">
          <Icon
            src={organizationId ? OrganizationIcon : UserIcon}
            aria-hidden="true"
          />
          <OrganizationPicker
            name="article[organization_id]"
            id="article_publish_under_org"
            className="crayons-select mt-0"
            organizations={organizations}
            organizationId={organizationId}
            onToggle={onToggle}
            emptyLabel={labels.personal || 'Personal'}
          />
        </div>
      )}
    </div>
  );
};

PageTitle.propTypes = {
  labels: PropTypes.object,
  organizations: PropTypes.arrayOf(PropTypes.object).isRequired,
  organizationId: PropTypes.oneOfType([PropTypes.number, PropTypes.string]),
  onToggle: PropTypes.func.isRequired,
  previewLoading: PropTypes.bool.isRequired,
};

PageTitle.displayName = 'PageTitle';
