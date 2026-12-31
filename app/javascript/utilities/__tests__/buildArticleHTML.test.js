import '@testing-library/jest-dom';
import fs from 'fs';
import path from 'path';
import filterXSS from '../../../assets/javascripts/lib/xss';

const featureFlagsSource = fs.readFileSync(
  path.resolve(
    __dirname,
    '../../../assets/javascripts/utilities/featureFlags.js',
  ),
  'utf8',
);

const buildArticleSource = fs.readFileSync(
  path.resolve(
    __dirname,
    '../../../assets/javascripts/utilities/buildArticleHTML.js',
  ),
  'utf8',
);

function loadBuildArticleHTML() {
  // eslint-disable-next-line no-new-func
  const factory = new Function(
    'timeAgo',
    'filterXSS',
    `${featureFlagsSource}
     ${buildArticleSource}
     return buildArticleHTML;`,
  );
  return factory(() => '(1 day ago)', filterXSS);
}

function sampleArticle(userOverrides = {}) {
  return {
    id: 42,
    class_name: 'Article',
    type_of: 'full_post',
    path: '/ada/hello-world',
    title: 'Hello World',
    user_id: 7,
    reading_time: 3,
    public_reactions_count: 2,
    public_reaction_categories: [],
    comments_count: 1,
    tag_list: ['ruby'],
    published_at_int: 1700000000,
    readable_publish_date: 'Nov 14',
    user: {
      name: 'Ada Lovelace',
      username: 'ada',
      profile_image_90: 'https://media2.dev.to/90/ada.png',
      cached_base_subscriber: false,
      cached_community_leader: false,
      ...userOverrides,
    },
  };
}

describe('buildArticleHTML', () => {
  const buildArticleHTML = loadBuildArticleHTML();

  beforeEach(() => {
    document.body.innerHTML = '';
    document.body.dataset.subscriptionIcon = '/assets/subscription-icon.png';
    document.body.dataset.communityLeaderIcon =
      '/assets/community-leader-icon.svg';
    document.body.dataset.globalFeatureFlagsEnabled = '';
  });

  it('renders the subscriber icon when cached_base_subscriber and subscriber_icon flag are enabled', () => {
    document.body.dataset.globalFeatureFlagsEnabled = 'subscriber_icon';

    document.body.innerHTML = buildArticleHTML(
      sampleArticle({ cached_base_subscriber: true }),
    );

    const icons = document.querySelectorAll('img.subscription-icon');
    expect(icons.length).toBeGreaterThan(0);
    expect(icons[0]).toHaveAttribute('src', '/assets/subscription-icon.png');
  });

  it('omits the subscriber icon when the subscriber_icon feature flag is disabled', () => {
    document.body.dataset.globalFeatureFlagsEnabled = '';

    document.body.innerHTML = buildArticleHTML(
      sampleArticle({ cached_base_subscriber: true }),
    );

    expect(document.querySelector('img.subscription-icon')).toBeNull();
  });

  it('renders the community leader icon when cached_community_leader and community_favorites flag are enabled', () => {
    document.body.dataset.globalFeatureFlagsEnabled = 'community_favorites';

    document.body.innerHTML = buildArticleHTML(
      sampleArticle({ cached_community_leader: true }),
    );

    const icons = document.querySelectorAll('img.community-leader-icon');
    expect(icons.length).toBeGreaterThan(0);
    expect(icons[0]).toHaveAttribute('src', '/assets/community-leader-icon.svg');
  });

  it('keeps follow button data-info name free of badge img HTML and preserves special characters', () => {
    document.body.dataset.globalFeatureFlagsEnabled =
      'subscriber_icon community_favorites';

    const originalName = 'Ada <Dev> O\'Brien "Pro"\n&quot; \\:/';
    document.body.innerHTML = buildArticleHTML(
      sampleArticle({
        name: originalName,
        cached_base_subscriber: true,
        cached_community_leader: true,
      }),
    );

    const followButton = document.querySelector('.follow-action-button');
    const info = JSON.parse(followButton.dataset.info);
    expect(info.name).toBe(originalName);
    expect(info.name).not.toContain('<img');
  });
});
