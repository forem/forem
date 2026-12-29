import { h, Component } from 'preact';
import PropTypes from 'prop-types';
import linkState from 'linkstate';
import { parseArticleDate, formatHHmm, formatYYYYMMDD } from './dateHelpers';
import { KeyboardShortcuts } from '../shared/components/useKeyboardShortcuts';
import { embedGists, loadPostScribe } from '../utilities/gist';
import { initializePageEmbedFullscreen } from '../utilities/pageEmbedFullscreen';
import {
  submitArticle,
  previewArticle,
  acceptedCoAuthorInvitees,
} from './actions';
import { EditorActions, Form, Header, Help, Preview } from './components';
import { createDraftStorage } from './draftStorage';
import { Button, Modal } from '@crayons';
import { locale } from '@utilities/locale';
import {
  noDefaultAltTextRule,
  noEmptyAltTextRule,
  noLevelOneHeadingsRule,
  headingIncrement,
} from '@utilities/markdown/markdownLintCustomRules';
import { getOSKeyboardModifierKeyString } from '@utilities/runtime';

/*
  Although the state fields: id, description, canonicalUrl, publishedAtDate, publishedAtTime, series, allSeries and
  editing are not used in this file, they are important to the
  editor.
*/

/**
 * Settings for the markdownlint library we use to identify potential accessibility failings in posts
 */
const LINT_OPTIONS = {
  customRules: [
    noDefaultAltTextRule,
    noLevelOneHeadingsRule,
    headingIncrement,
    noEmptyAltTextRule,
  ],
  config: {
    default: false, // disable all default rules
    [noDefaultAltTextRule.names[0]]: true,
    [noLevelOneHeadingsRule.names[0]]: true,
    [headingIncrement.names[0]]: true,
    [noEmptyAltTextRule.names[0]]: true,
  },
};

const LOCAL_STORAGE_SAVE_DEBOUNCE_MS = 350;

export class ArticleForm extends Component {
  // Scripts inserted via innerHTML won't execute, so we use this handler to
  // make the Asciinema player work in previews.
  static async handleAsciinemaPreview() {
    const els = Array.from(document.getElementsByClassName('ltag_asciinema'));
    if (els.length === 0) {
      return;
    }
    const postscribe = await loadPostScribe();
    for (let i = 0; i < els.length; i += 1) {
      const el = els[i];
      if (!el.firstElementChild) {
        continue;
      }
      const script = el.removeChild(el.firstElementChild);
      postscribe(el, script.outerHTML);
    }
  }

  static handleAgentSessionPreview() {
    document.querySelectorAll('.ltag-agent-session').forEach(function (embed) {
      if (embed.dataset.bound) return;
      embed.dataset.bound = '1';

      // Tool call expand/collapse
      embed
        .querySelectorAll('.agent-session-tool-toggle')
        .forEach(function (toggle) {
          toggle.addEventListener('click', function () {
            var detail = this.nextElementSibling;
            var isExpanded = this.getAttribute('aria-expanded') === 'true';
            detail.style.display = isExpanded ? 'none' : 'block';
            this.setAttribute('aria-expanded', !isExpanded);
            this.querySelector('.agent-session-chevron').textContent =
              isExpanded ? '\u25B8' : '\u25BE';
          });
        });

      // Collapsible long text
      embed.querySelectorAll('[data-collapsible]').forEach(function (wrapper) {
        var textEl = wrapper.querySelector('.agent-session-text-collapse');
        var btn = wrapper.querySelector('.agent-session-expand-btn');
        if (!textEl || !btn) return;
        if (textEl.scrollHeight <= textEl.clientHeight + 2) {
          btn.style.display = 'none';
          textEl.classList.remove('agent-session-text-collapse');
          return;
        }
        btn.addEventListener('click', function () {
          var expanded = textEl.classList.toggle('expanded');
          btn.textContent = expanded ? 'Show less' : 'Show more';
        });
      });

      // In-transcript fragment links (e.g. an agent's table of contents):
      // expand the collapsed text holding the heading and scroll the embed, not the page
      embed.addEventListener('click', function (event) {
        var link = event.target.closest('a[href^="#agent-session-"]');
        if (!link) return;
        var target = embed.querySelector(
          '[id="' + CSS.escape(link.getAttribute('href').slice(1)) + '"]',
        );
        if (!target) return;
        event.preventDefault();
        var collapsed = target.closest('.agent-session-text-collapse');
        if (collapsed && !collapsed.classList.contains('expanded')) {
          collapsed.classList.add('expanded');
          var expandBtn = collapsed.parentNode.querySelector(
            '.agent-session-expand-btn',
          );
          if (expandBtn) expandBtn.textContent = 'Show less';
        }
        var scroller = embed.querySelector('.agent-session-scroll');
        if (scroller) {
          scroller.scrollTop +=
            target.getBoundingClientRect().top -
            scroller.getBoundingClientRect().top;
        }
      });
    });
  }

  static propTypes = {
    viewerId: PropTypes.string,
    version: PropTypes.string.isRequired,
    article: PropTypes.string.isRequired,
    organizations: PropTypes.string,
    siteLogo: PropTypes.string.isRequired,
    schedulingEnabled: PropTypes.bool, // Kept for backward compatibility but always true now
    coverImageHeight: PropTypes.string.isRequired,
    coverImageCrop: PropTypes.string.isRequired,
    aiAvailable: PropTypes.bool.isRequired,
    aiDisclosureEnabled: PropTypes.bool,
    coAuthorInvitationsEnabled: PropTypes.bool,
    coAuthorInvitations: PropTypes.string,
    coAuthorInvitationsMax: PropTypes.string,
  };

  static defaultProps = {
    viewerId: null,
    organizations: '[]',
    aiDisclosureEnabled: false,
    coAuthorInvitationsEnabled: false,
    coAuthorInvitations: '[]',
    coAuthorInvitationsMax: '4',
  };

  // Everyone invited or credited through an invitation, as the co-author picker's selection.
  static activeCoAuthorInvitees(invitations) {
    return invitations
      .filter(({ status }) => status !== 'declined')
      .map(({ user }) => user);
  }

  constructor(props) {
    super(props);
    const {
      viewerId,
      article,
      version,
      siteLogo,
      schedulingEnabled,
      coverImageHeight,
      coverImageCrop,
      aiAvailable,
      aiDisclosureEnabled,
      coAuthorInvitationsEnabled,
      coAuthorInvitations,
      coAuthorInvitationsMax,
    } = this.props;
    let { organizations } = this.props;
    this.article = JSON.parse(article);
    this.coAuthorInvitations = JSON.parse(coAuthorInvitations || '[]');
    organizations = organizations ? JSON.parse(organizations) : null;
    this.draftStorage = createDraftStorage(
      version,
      viewerId,
      window.location.href,
    );
    this.localStoreTimeout = null;

    const previousContent = this.draftStorage.read();
    const isLocalstorageNewer =
      new Date(previousContent.updatedAt) > new Date(this.article.updated_at);

    const previousContentState =
      previousContent && isLocalstorageNewer
        ? {
            title: previousContent.title || '',
            tagList: previousContent.tagList || '',
            mainImage: previousContent.mainImage || null,
            bodyMarkdown: previousContent.bodyMarkdown || '',
            videoSourceUrl: previousContent.videoSourceUrl || null,
            edited: true,
          }
        : {};

    this.publishedAtTime = '';
    this.publishedAtDate = '';
    this.publishedAtWas = '';

    if (this.article.published_at) {
      this.publishedAtWas = parseArticleDate(this.article.published_at);
      this.publishedAtTime = formatHHmm(this.publishedAtWas);
      this.publishedAtDate = formatYYYYMMDD(this.publishedAtWas);
    }

    this.state = {
      formKey: new Date().toISOString(),
      id: this.article.id || null, // eslint-disable-line react/no-unused-state
      title: this.article.title || '',
      tagList: this.article.cached_tag_list || '',
      description: '', // eslint-disable-line react/no-unused-state
      canonicalUrl: this.article.canonical_url || '', // eslint-disable-line react/no-unused-state
      publishedAtTime: this.publishedAtTime,
      publishedAtDate: this.publishedAtDate,
      publishedAtWas: this.publishedAtWas,
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone || '', // eslint-disable-line react/no-unused-state
      series: this.article.series || '', // eslint-disable-line react/no-unused-state
      allSeries: this.article.all_series || [], // eslint-disable-line react/no-unused-state
      bodyMarkdown: this.article.body_markdown || '',
      published: this.article.published || false,
      schedulingEnabled,
      previewShowing: false,
      previewLoading: false,
      previewResponse: { processed_html: '' },
      submitting: false,
      editing: this.article.id !== null, // eslint-disable-line react/no-unused-state
      mainImage: this.article.main_image || null,
      videoSourceUrl: this.article.video_source_url || null,
      organizations,
      organizationId: this.article.organization_id,
      authorId: this.article.user_id,
      coAuthorIdsList: this.article.co_author_ids_list || '',
      coAuthorsData: this.article.co_authors_data || [],
      coAuthorInvitationsEnabled,
      coAuthorInvitationsMax: parseInt(coAuthorInvitationsMax, 10),
      coAuthorInvitations: this.coAuthorInvitations,
      coAuthorInvitees: ArticleForm.activeCoAuthorInvitees(
        this.coAuthorInvitations,
      ),
      aiDisclosureLevel: this.article.ai_disclosure_level || 'not_disclosed',
      errors: null,
      edited: false,
      updatedAt: this.article.updated_at,
      version,
      siteLogo,
      coverImageHeight,
      coverImageCrop,
      aiAvailable,
      aiDisclosureEnabled:
        aiDisclosureEnabled === true || aiDisclosureEnabled === 'true',
      helpFor: null,
      isModalOpen: false,
      markdownLintErrors: [],
      ...previousContentState,
    };
  }

  componentDidMount() {
    this.lastDraft = this.draftFields();
    window.addEventListener('beforeunload', this.localStoreContent);
    window.addEventListener('pagehide', this.flushPendingLocalStoreContent);
    window.addEventListener('pageshow', this.checkRestoredSession);
    document.addEventListener('visibilitychange', this.handleVisibilityChange);
    this.syncEditorStateForAssistant();
  }

  componentWillUnmount() {
    this.cancelScheduledLocalStore();
    window.removeEventListener('beforeunload', this.localStoreContent);
    window.removeEventListener('pagehide', this.flushPendingLocalStoreContent);
    window.removeEventListener('pageshow', this.checkRestoredSession);
    document.removeEventListener(
      'visibilitychange',
      this.handleVisibilityChange,
    );
    delete window.__foremEditorState;
  }

  componentDidUpdate() {
    this.syncEditorStateForAssistant();
    const { previewResponse } = this.state;

    if (previewResponse?.processed_html) {
      embedGists(this.formElement);
      this.constructor.handleAsciinemaPreview();
      this.constructor.handleAgentSessionPreview();
      initializePageEmbedFullscreen(this.formElement);
    }
  }

  syncEditorStateForAssistant = () => {
    const currentState = { ...this.state };
    window.__foremEditorState = {
      id: currentState.id,
      version: currentState.version,
      title: currentState.title,
      tags: currentState.tagList,
      body: currentState.bodyMarkdown,
      published: currentState.published,
      published_at_date: currentState.publishedAtDate,
      published_at_time: currentState.publishedAtTime,
      canonical_url: currentState.canonicalUrl,
      series: currentState.series,
      main_image: currentState.mainImage,
      video_source_url: currentState.videoSourceUrl,
      organization_id: currentState.organizationId,
      ai_disclosure_level: currentState.aiDisclosureLevel,
      preview_showing: currentState.previewShowing,
      errors: currentState.errors,
      markdown_lint_errors: currentState.markdownLintErrors,
    };
  };

  cancelScheduledLocalStore = () => {
    if (this.localStoreTimeout !== null) {
      clearTimeout(this.localStoreTimeout);
      this.localStoreTimeout = null;
    }
  };

  scheduleLocalStoreContent = () => {
    this.cancelScheduledLocalStore();
    this.localStoreTimeout = setTimeout(() => {
      this.localStoreTimeout = null;
      this.localStoreContent();
    }, LOCAL_STORAGE_SAVE_DEBOUNCE_MS);
  };

  flushPendingLocalStoreContent = () => {
    if (this.localStoreTimeout !== null) {
      this.localStoreContent();
    }
  };

  handleVisibilityChange = () => {
    if (document.visibilityState === 'hidden') {
      this.flushPendingLocalStoreContent();
    }
  };

  // A browser history snapshot can resume without a document request. Check
  // the session on that path only, retaining the live draft for the same user.
  checkRestoredSession = async ({ persisted }) => {
    const { viewerId } = this.props;
    if (!persisted || !viewerId || !this.formElement?.isConnected) return;

    try {
      const response = await fetch('/async_info/base_data', {
        cache: 'no-store',
      });
      if (!response.ok) return;
      const { user } = await response.json();
      const viewer = user && JSON.parse(user);
      if (this.formElement?.isConnected && String(viewer?.id) !== viewerId) {
        window.location.reload();
      }
    } catch {
      // Stay editable offline. A network failure does not mean a sign-out.
    }
  };

  draftFields() {
    const { title, tagList, mainImage, bodyMarkdown, videoSourceUrl } =
      this.state;
    return { title, tagList, mainImage, bodyMarkdown, videoSourceUrl };
  }

  localStoreContent = () => {
    this.cancelScheduledLocalStore();
    const draft = this.draftFields();
    // Leaving an unchanged tab must not overwrite a newer tab's draft or
    // resurrect a draft that was already published elsewhere.
    if (Object.keys(draft).every((key) => draft[key] === this.lastDraft[key])) {
      return;
    }
    if (this.draftStorage.write({ ...draft, updatedAt: new Date() })) {
      this.lastDraft = draft;
    }
  };

  setCommonProps = ({
    previewShowing = false,
    previewLoading = false,
    helpFor = null,
  }) => {
    return {
      previewShowing,
      previewLoading,
      helpFor,
    };
  };

  fetchPreview = (e) => {
    const { previewShowing, bodyMarkdown } = this.state;
    e.preventDefault();
    if (previewShowing) {
      this.setState({
        ...this.setCommonProps({}),
      });
    } else {
      this.showLoadingPreview();
      previewArticle(bodyMarkdown, this.showPreview, this.failedPreview);
    }
  };

  lintMarkdown = () => {
    const options = {
      ...LINT_OPTIONS,
      strings: {
        content: this.state.bodyMarkdown,
      },
    };
    const { content: markdownLintErrors } = window.markdownlint.sync(options);
    this.setState({ markdownLintErrors });
  };

  fetchMarkdownLint = async () => {
    if (!window.markdownlint) {
      const pathDataElement = document.getElementById('markdown-lint-js-path');
      if (!pathDataElement) {
        return;
      }

      // Retrieve the correct fingerprinted URL for the scripts
      const { markdownItJsPath, markdownLintJsPath } = pathDataElement.dataset;

      const markdownItScript = document.createElement('script');
      markdownItScript.setAttribute('src', markdownItJsPath);
      document.body.appendChild(markdownItScript);

      // The markdownlint script needs the first script to have finished loading first
      markdownItScript.addEventListener('load', () => {
        const markdownLintScript = document.createElement('script');
        markdownLintScript.setAttribute('src', markdownLintJsPath);
        document.body.appendChild(markdownLintScript);

        markdownLintScript.addEventListener('load', this.lintMarkdown);
      });
    } else {
      this.lintMarkdown();
    }
  };

  showLoadingPreview = () => {
    this.setState({
      ...this.setCommonProps({
        previewShowing: true,
        previewLoading: true,
      }),
    });
  };

  showPreview = (response) => {
    this.fetchMarkdownLint();
    this.setState({
      ...this.setCommonProps({
        previewShowing: true,
        previewLoading: false,
      }),
      previewResponse: response,
      errors: null,
    });
  };

  handleOrgIdChange = (e) => {
    const nextOrganizationId = e.target.selectedOptions[0].value;
    this.setState((currentState) => {
      if (
        String(currentState.organizationId || '') ===
        String(nextOrganizationId || '')
      ) {
        return { organizationId: nextOrganizationId };
      }

      const acceptedInvitees = acceptedCoAuthorInvitees(
        currentState.coAuthorInvitations,
        currentState.coAuthorInvitees,
      );
      return {
        organizationId: nextOrganizationId,
        coAuthorIdsList: acceptedInvitees.map(({ id }) => id).join(', '),
        coAuthorsData: acceptedInvitees,
      };
    });
  };

  failedPreview = (response) => {
    this.setState({
      ...this.setCommonProps({ previewLoading: false }),
      errors: response,
      submitting: false,
    });
  };

  handleConfigChange = (e) => {
    if (e && typeof e.preventDefault === 'function') {
      e.preventDefault();
    }
    const name = e?.target?.name || e?.name;
    const value = e?.target !== undefined ? e.target.value : e?.value;
    if (name) {
      this.setState((currentState) => {
        if (name === 'coAuthorInvitees' && !currentState.organizationId) {
          const acceptedInvitees = acceptedCoAuthorInvitees(
            currentState.coAuthorInvitations,
            value,
          );
          return {
            coAuthorInvitees: value,
            coAuthorIdsList: acceptedInvitees.map(({ id }) => id).join(', '),
            coAuthorsData: acceptedInvitees,
            edited: true,
          };
        }

        return { [name]: value, edited: true };
      });
    }
  };

  handleMainImageUrlChange = (payload) => {
    const newImage = payload.links[0];
    this.setState({
      mainImage: newImage,
      // Clear video when image is set
      videoSourceUrl: newImage ? null : this.state.videoSourceUrl,
    });
  };

  handleVideoUrlChange = (url) => {
    this.setState({
      videoSourceUrl: url,
      // Clear image when video is set
      mainImage: url ? null : this.state.mainImage,
    });
  };

  removeLocalStorage = () => {
    this.cancelScheduledLocalStore();
    this.draftStorage.remove();
    window.removeEventListener('beforeunload', this.localStoreContent);
    window.removeEventListener('pagehide', this.flushPendingLocalStoreContent);
    window.removeEventListener('pageshow', this.checkRestoredSession);
    document.removeEventListener(
      'visibilitychange',
      this.handleVisibilityChange,
    );
  };

  onPublish = (e) => {
    e.preventDefault();
    this.setState({ submitting: true });
    const payload = {
      ...this.state,
      published: true,
    };

    submitArticle({
      payload,
      onSuccess: () => {
        this.removeLocalStorage();
        this.setState({ published: true, submitting: false });
      },
      onError: this.handleArticleError,
    });
  };

  onSaveDraft = (e) => {
    e.preventDefault();
    this.setState({ submitting: true });
    const payload = {
      ...this.state,
      published: false,
    };

    submitArticle({
      payload,
      onSuccess: () => {
        this.removeLocalStorage();
        this.setState({ published: false, submitting: false });
      },
      onError: this.handleArticleError,
    });
  };

  onClearChanges = (e) => {
    e.preventDefault();
    // eslint-disable-next-line no-alert
    const revert = window.confirm(
      'Are you sure you want to revert to the previous save?',
    );
    if (!revert && navigator.userAgent !== 'DEV-Native-ios') return;

    this.cancelScheduledLocalStore();

    this.setState({
      // When the formKey prop changes, it causes the <Form /> component to recreate the DOM nodes that it manages.
      // This permits us to reset the defaultValue for the MentionAutocompleteTextArea component without having to change
      // MentionAutocompleteTextArea component's implementation.
      formKey: new Date().toISOString(),
      title: this.article.title || '',
      tagList: this.article.cached_tag_list || '',
      description: '', // eslint-disable-line react/no-unused-state
      canonicalUrl: this.article.canonical_url || '', // eslint-disable-line react/no-unused-state
      publishedAtTime: this.publishedAtTime,
      publishedAtDate: this.publishedAtDate,
      publishedAtWas: this.publishedAtWas,
      series: this.article.series || '', // eslint-disable-line react/no-unused-state
      allSeries: this.article.all_series || [], // eslint-disable-line react/no-unused-state
      aiDisclosureLevel: this.article.ai_disclosure_level || 'not_disclosed', // eslint-disable-line react/no-unused-state
      bodyMarkdown: this.article.body_markdown || '',
      published: this.article.published || false,
      previewShowing: false,
      previewLoading: false,
      previewResponse: '',
      submitting: false,
      editing: this.article.id !== null, // eslint-disable-line react/no-unused-state
      mainImage: this.article.main_image || null,
      organizationId: this.article.organization_id,
      coAuthorIdsList: this.article.co_author_ids_list || '',
      coAuthorsData: this.article.co_authors_data || [],
      coAuthorInvitees: ArticleForm.activeCoAuthorInvitees(
        this.coAuthorInvitations,
      ),
      errors: null,
      edited: false,
      helpFor: null,
      isModalOpen: false,
    });
  };

  handleArticleError = (response) => {
    window.scrollTo(0, 0);
    this.setState({
      errors: response,
      submitting: false,
    });
  };

  toggleEdit = () => {
    this.scheduleLocalStoreContent();
    const { edited } = this.state;
    if (edited) return;
    this.setState({
      edited: true,
    });
  };

  showModal = (isModalOpen) => {
    if (this.state.edited) {
      this.setState({
        isModalOpen,
      });
    } else {
      // If the user has not edited the body we send them home
      window.location.href = '/';
    }
  };

  switchHelpContext = (event, override = null) => {
    if (!this.state.previewShowing) {
      const id = override || event.target.id;
      this.setState({
        ...this.setCommonProps({
          helpFor: id,
        }),
      });
    }
  };

  render() {
    const {
      title,
      tagList,
      bodyMarkdown,
      published,
      publishedAtTime,
      publishedAtDate,
      publishedAtWas,
      previewShowing,
      previewLoading,
      previewResponse,
      schedulingEnabled,
      submitting,
      organizations,
      organizationId,
      mainImage,
      errors,
      edited,
      version,
      helpFor,
      siteLogo,
      markdownLintErrors,
      formKey,
      coverImageHeight,
      coverImageCrop,
      aiAvailable,
    } = this.state;

    return (
      <form
        ref={(element) => {
          this.formElement = element;
        }}
        id="article-form"
        className="crayons-article-form"
        onSubmit={this.onSubmit}
        onInput={this.toggleEdit}
        coverImageHeight={coverImageHeight}
        coverImageCrop={coverImageCrop}
        aria-label="Edit post"
      >
        <Header
          onPreview={this.fetchPreview}
          previewShowing={previewShowing}
          organizations={organizations}
          organizationId={organizationId}
          onToggle={this.handleOrgIdChange}
          siteLogo={siteLogo}
          displayModal={() => this.showModal(true)}
        />

        <span aria-live="polite" className="screen-reader-only">
          {previewLoading ? locale('core.article_form_loading_preview') : null}
          {previewShowing && !previewLoading
            ? locale('core.article_form_preview_loaded')
            : null}
        </span>

        {previewShowing || previewLoading ? (
          <Preview
            previewLoading={previewLoading}
            previewResponse={previewResponse}
            articleState={this.state}
            errors={errors}
            markdownLintErrors={markdownLintErrors}
          />
        ) : (
          <Form
            key={formKey}
            titleDefaultValue={title}
            titleOnChange={linkState(this, 'title')}
            tagsDefaultValue={tagList}
            tagsOnInput={linkState(this, 'tagList')}
            bodyDefaultValue={bodyMarkdown}
            bodyOnChange={linkState(this, 'bodyMarkdown')}
            bodyHasFocus={false}
            version={version}
            mainImage={mainImage}
            onMainImageUrlChange={this.handleMainImageUrlChange}
            errors={errors}
            switchHelpContext={this.switchHelpContext}
            coverImageHeight={coverImageHeight}
            coverImageCrop={coverImageCrop}
            aiAvailable={aiAvailable}
            videoSourceUrl={this.state.videoSourceUrl}
            onVideoUrlChange={this.handleVideoUrlChange}
            coAuthorsData={this.state.coAuthorsData}
          />
        )}

        <Help
          previewShowing={previewShowing}
          helpFor={helpFor}
          version={version}
        />
        {this.state.isModalOpen && (
          <Modal
            size="s"
            title="You have unsaved changes"
            onClose={() => this.showModal(false)}
          >
            <p>
              You've made changes to your post. Do you want to navigate to leave
              this page?
            </p>
            <div className="pt-4">
              <Button className="mr-2" variant="danger" url="/" tagName="a">
                Yes, leave the page
              </Button>
              <Button variant="secondary" onClick={() => this.showModal(false)}>
                No, keep editing
              </Button>
            </div>
          </Modal>
        )}

        <EditorActions
          key={`actions-${formKey}`}
          published={published}
          publishedAtTime={publishedAtTime}
          publishedAtDate={publishedAtDate}
          publishedAtWas={publishedAtWas}
          schedulingEnabled={schedulingEnabled}
          version={version}
          onPublish={this.onPublish}
          onSaveDraft={this.onSaveDraft}
          onClearChanges={this.onClearChanges}
          edited={edited}
          passedData={this.state}
          onConfigChange={this.handleConfigChange}
          submitting={submitting}
          previewLoading={previewLoading}
          switchHelpContext={this.switchHelpContext}
        />

        <KeyboardShortcuts
          shortcuts={{
            [`${getOSKeyboardModifierKeyString()}+shift+KeyP`]:
              this.fetchPreview,
          }}
        />
      </form>
    );
  }
}
