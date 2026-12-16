import { h } from 'preact';
import { useContext } from 'preact/hooks';
import PropTypes from 'prop-types';
import { EditorLabels } from '../EditorLabels';
import { Close } from './Close';
import { Tabs } from './Tabs';
import { PageTitle } from './PageTitle';

export const Header = ({
  onPreview,
  previewLoading,
  previewShowing,
  organizations,
  organizationId,
  onToggle,
  siteLogo,
  displayModal,
}) => {
  const labels = useContext(EditorLabels);
  return (
    <div className="crayons-article-form__header">
      <span
        className="crayons-article-form__logo"
        // eslint-disable-next-line react/no-danger
        dangerouslySetInnerHTML={{ __html: siteLogo }}
      />
      <PageTitle
        labels={labels}
        organizations={organizations}
        organizationId={organizationId}
        onToggle={onToggle}
        previewLoading={previewLoading}
      />
      <Tabs
        labels={labels}
        onPreview={onPreview}
        previewShowing={previewShowing}
      />
      <Close displayModal={displayModal} />
    </div>
  );
};

Header.propTypes = {
  displayModal: PropTypes.func.isRequired,
  onPreview: PropTypes.func.isRequired,
  previewLoading: PropTypes.bool.isRequired,
  previewShowing: PropTypes.bool.isRequired,
  organizations: PropTypes.arrayOf(PropTypes.object).isRequired,
  organizationId: PropTypes.string,
  onToggle: PropTypes.func.isRequired,
  siteLogo: PropTypes.string.isRequired,
};

Header.displayName = 'Header';
