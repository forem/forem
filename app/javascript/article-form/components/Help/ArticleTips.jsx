import { h } from 'preact';
import PropTypes from 'prop-types';
import { Icon } from '@crayons/Icons';
import PencilIcon from '@images/pencil.svg';
import TagIcon from '@images/tag.svg';
import SendIcon from '@images/send.svg';

const sections = {
  title: { icon: PencilIcon, id: 'title-help' },
  tags: { icon: TagIcon, id: 'basic-tag-input-help' },
  publishing: { icon: SendIcon, id: 'article-publishing-tips' },
};

export const ArticleTips = ({ section, tips }) => {
  if (!tips) return null;

  const { icon, id } = sections[section];
  return (
    <section data-testid={id} className="crayons-article-form__help">
      <h2>
        <Icon src={icon} aria-hidden="true" />
        {tips.heading}
      </h2>
      <ul className="list-disc color-base-70">
        {tips.points.map((point) => (
          <li key={point}>{point}</li>
        ))}
      </ul>
    </section>
  );
};

ArticleTips.propTypes = {
  section: PropTypes.oneOf(Object.keys(sections)).isRequired,
  tips: PropTypes.shape({
    heading: PropTypes.string.isRequired,
    points: PropTypes.arrayOf(PropTypes.string).isRequired,
  }),
};
