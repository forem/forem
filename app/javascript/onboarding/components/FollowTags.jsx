import { h, Component } from 'preact';
import PropTypes from 'prop-types';

import {
  getContentOfToken,
  saveSelectedFollows,
  sendFollowStepRequest,
  submitFollowStep,
} from '../utilities';
import { locale } from '../../utilities/locale';
import { Navigation } from './Navigation';

export class FollowTags extends Component {
  constructor(props) {
    super(props);

    this.handleChange = this.handleChange.bind(this);
    this.handleClick = this.handleClick.bind(this);
    this.handleComplete = this.handleComplete.bind(this);
    this.savedFollows = new Set();

    const emailState =
      document.body.dataset.default_email_optin_allowed === 'true';
    this.state = {
      allTags: [],
      saving: false,
      saveError: false,
      selectedTags: [],
      article: null,
      email_digest_periodic: emailState,
    };
  }

  componentDidMount() {
    fetch('/onboarding/tags')
      .then((response) => response.json())
      .then((data) => {
        const newState = { allTags: data };
        if (localStorage && localStorage.getItem('onboarding_article')) {
          const article = JSON.parse(localStorage.getItem('onboarding_article'));
          newState.article = article;
          newState.selectedTags = data.filter((tag) => article.tags.includes(tag.name));
        }
        this.setState(newState);
      });

    const csrfToken = getContentOfToken('csrf-token');
    fetch('/onboarding', {
      method: 'PATCH',
      headers: {
        'X-CSRF-Token': csrfToken,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        user: { last_onboarding_page: 'v2: follow tags page' },
      }),
      credentials: 'same-origin',
    });
  }

  handleContainerClick = () => {
    if (this.followSubmissionInFlight) return;
    const checkbox = document.getElementById('email_digest_periodic');
    checkbox.checked = !checkbox.checked;

    const event = new Event('change', { bubbles: true });
    checkbox.dispatchEvent(event);

    this.setState({ email_digest_periodic: checkbox.checked });
  };

  handleContainerKeyDown = (event) => {
    if (event.key === 'Enter' || event.key === ' ') {
      this.handleContainerClick();
    }
  };

  handleCheckboxClick = (event) => {
    event.stopPropagation();
  };

  handleChange = (event) => {
    if (this.followSubmissionInFlight) return;
    const { name, checked } = event.target;
    this.setState({ [name]: checked });
  };

  handleClick(tag) {
    if (this.followSubmissionInFlight || this.savedFollows.has(tag.id)) return;
    let { selectedTags } = this.state;
    if (!selectedTags.includes(tag)) {
      this.setState((prevState) => ({
        selectedTags: [...prevState.selectedTags, tag],
      }));
    } else {
      selectedTags = [...selectedTags];
      const indexToRemove = selectedTags.indexOf(tag);
      selectedTags.splice(indexToRemove, 1);
      this.setState({
        selectedTags,
      });
    }
  }

  handleComplete() {
    const { selectedTags, email_digest_periodic } = this.state;
    return submitFollowStep(this, async () => {
      await saveSelectedFollows(selectedTags, 'Tag', this.savedFollows);
      if (email_digest_periodic) {
        await sendFollowStepRequest('/onboarding/notifications', 'PATCH', {
          notifications: { email_digest_periodic },
        });
      }
    });
  }

  renderFollowCount() {
    const { selectedTags } = this.state;
    let followingStatus;
    if (selectedTags.length === 1) {
      followingStatus = `${selectedTags.length} tag selected`;
    } else {
      followingStatus = `${selectedTags.length} tags selected`;
    }

    return <p className="color-base-60 fs-base">{followingStatus}</p>;
  }

  renderArticleContent() {
    const { article } = this.state;
    if (!article) {
      return '';
    }
    if (article) {
      return (
        <div class='py-2 fs-xs color-base-70' style='line-height: 125% !important'>
          <em>
            Tags improve your feed. Please leave reactions to further improve your feed. To get started, a "like" reaction has been added to the post <strong>{article.title}</strong>. Feel free to undo it later.
          </em>
        </div>
      );
    }
  }

  render() {
    const { prev, currentSlideIndex, slidesCount } = this.props;
    const { selectedTags, allTags, email_digest_periodic } = this.state;
    const canSkip = selectedTags.length === 0;
    return (
      <div
        data-testid="onboarding-follow-tags"
        className="onboarding-main crayons-modal crayons-modal--large"
      >
        <div
          className="crayons-modal__box overflow-auto"
          role="dialog"
          aria-labelledby="title"
          aria-describedby="subtitle"
        >
          {this.state.saveError && (
            <p role="alert" className="crayons-notice crayons-notice--danger m-2">
              {locale('core.onboarding_follow_save_failed')}
            </p>
          )}
          <div className="onboarding-content onboarding-content__tags toggle-bottom ">
            <header className="onboarding-content-header">
              <h1 id="title" className="title">
                What are you interested in?
              </h1>
              <h2 id="subtitle" className="subtitle">
                Follow tags to customize your feed
              </h2>
              {this.renderFollowCount()}
            </header>
            <div data-testid="onboarding-tags" className="onboarding-tags">
              {allTags.map((tag) => {
                const selected = selectedTags.includes(tag);
                const saved = this.savedFollows.has(tag.id);
                const disabled = this.state.saving || saved;
                return (
                  <div
                    data-testid={`onboarding-tag-item-${tag.id}`}
                    className={`onboarding-tags__item ${
                      selected ? 'onboarding-tags__item--selected' : ''
                    }`}
                    aria-pressed={selected}
                    aria-disabled={disabled}
                    aria-label={`Follow ${tag.name}`}
                    key={tag.id}
                    onClick={() => this.handleClick(tag)}
                    onKeyDown={(event) => {
                      // Trigger for enter (13) and space (32) keys
                      if (event.keyCode === 13 || event.keyCode === 32) {
                        this.handleClick(tag);
                      }
                    }}
                    tabIndex={0}
                    role="button"
                  >
                    <div className="onboarding-tags__item__inner">
                      <div className="onboarding-tags__item__inner__content">
                        <div className="onboarding-tags__item__inner__content-name">
                          #{tag.name}
                        </div>
                        <div
                          className={
                            saved
                              ? 'fs-s fw-medium color-primary'
                              : 'onboarding-tags__item__inner__content-count'
                          }
                        >
                          {saved
                            ? locale('core.onboarding_follow_saved')
                            : tag.taggings_count === 1
                              ? '1 post'
                              : `${tag.taggings_count} posts`}
                        </div>
                      </div>
                      <input
                        class="crayons-checkbox"
                        type="checkbox"
                        checked={selected}
                        tabindex="-1"
                        disabled={disabled}
                      />
                    </div>
                  </div>
                );
              })}
            </div>
            {this.renderArticleContent()}
          </div>
          <span class="onboarding-content-separator" />
          <div
            class="onboarding-email-digest"
            onClick={this.handleContainerClick}
            onKeyDown={this.handleContainerKeyDown}
            role="button"
            aria-disabled={this.state.saving}
            tabIndex="0"
          >
            <span class="onboarding-email-digest__rectangle" />
            <div class="flex items-start my-4 ml-1 mr-4">
              <form>
                <fieldset>
                  <ul>
                    <li className="checkbox-item">
                      <label htmlFor="email_digest_periodic">
                        <input
                          type="checkbox"
                          id="email_digest_periodic"
                          disabled={this.state.saving}
                          name="email_digest_periodic"
                          checked={email_digest_periodic}
                          onChange={this.handleChange}
                          onClick={this.handleCheckboxClick}
                          tabIndex="-1"
                        />
                      </label>
                    </li>
                  </ul>
                </fieldset>
              </form>
              <div class="flex flex-col items-start">
                <p class="crayons-subtitle-3 fw-medium">
                  Get a Periodic Digest of Top Posts
                </p>
                <p class="fs-s fw-normal lh-base color-secondary">
                  We'll email you with a curated selection of top posts based on
                  the tags you follow.
                </p>
              </div>
            </div>
          </div>
          <Navigation
            prev={prev}
            next={this.handleComplete}
            disabled={this.state.saving}
            canSkip={canSkip}
            slidesCount={slidesCount}
            currentSlideIndex={currentSlideIndex}
          />
        </div>
      </div>
    );
  }
}

FollowTags.propTypes = {
  prev: PropTypes.func.isRequired,
  next: PropTypes.func.isRequired,
  slidesCount: PropTypes.number.isRequired,
  currentSlideIndex: PropTypes.number.isRequired,
};
