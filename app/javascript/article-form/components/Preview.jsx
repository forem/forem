import { h } from 'preact';
import PropTypes from 'prop-types';
import { useEffect, useMemo, useRef } from 'preact/hooks';
import { ErrorList } from './ErrorList';
import { AccessibilitySuggestions } from './AccessibilitySuggestions';
import { LoadingPreview } from './LoadingPreview';
import { parseVideoUrl } from '../utilities/videoParser';
import { initializeMermaidDiagrams } from '@utilities/mermaidDiagrams';
import { initializePageEmbedSandboxLoader } from '@utilities/pageEmbedSandboxLoader';

function titleArea({
  previewResponse,
  articleState,
  errors,
  markdownLintErrors,
}) {
  const tagArray = previewResponse.tags || articleState.tagList.split(', ');
  let tags = '';
  if (tagArray.length > 0 && tagArray[0].length > 0) {
    tags = tagArray.map((tag) => {
      return (
        tag.length > 0 && (
          <a href={`/t/${tag}`} className="crayons-tag">
            <span key={tag} className="crayons-tag__prefix">
              #
            </span>
            {tag}
          </a>
        )
      );
    });
  }

  // The v2 editor stores its cover image in articleState.mainImage, while the v1 editor
  // stores it as previewResponse.cover_image. When previewing, we handle both by
  // defaulting to setting the cover image to the mainImage on the article (v2),
  //  and only using the cover image from the previewResponse if it exists (v1).
  let coverImage = articleState.mainImage || '';
  if (articleState.previewShowing) {
    // In preview state, use the cover_image from previewResponse.
    if (previewResponse.cover_image && previewResponse.cover_image.length > 0) {
      coverImage = previewResponse.cover_image;
    }
  }

  // Parse video URL for preview
  const videoInfo = useMemo(() => {
    if (!articleState.videoSourceUrl) return null;
    return parseVideoUrl(articleState.videoSourceUrl);
  }, [articleState.videoSourceUrl]);

  const previewTitle = previewResponse.title || articleState.title || '';

  return (
    <header className="crayons-article__header">
      {videoInfo && !coverImage && (
        <div
          className="crayons-article__cover"
          style={{
            width: '100%',
            aspectRatio: '16 / 9',
            position: 'relative',
          }}
          data-testid="article-form__video-cover"
        >
          <iframe
            src={videoInfo.embedUrl}
            style={{
              border: 0,
              position: 'absolute',
              top: 0,
              left: 0,
              width: '100%',
              height: '100%',
            }}
            allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture"
            allowFullScreen
            title={previewTitle || 'Video preview'}
          />
        </div>
      )}
      {coverImage.length > 0 && (
        <div
          data-testid="article-form__cover"
          className="crayons-article__cover"
        >
          <img
            className="crayons-article__cover__image"
            src={coverImage}
            width="1000"
            alt="Post preview cover"
          />
        </div>
      )}
      <div className="crayons-article__header__meta">
        {errors && <ErrorList errors={errors} />}
        {!errors && markdownLintErrors?.length > 0 && (
          <AccessibilitySuggestions markdownLintErrors={markdownLintErrors} />
        )}
        <h1 className="fs-3xl m:fs-4xl l:fs-5xl fw-bold s:fw-heavy lh-tight mb-2 spec-article__title">
          {previewTitle}
        </h1>

        <div className="spec-article__tags color-base-60">{tags}</div>

        {articleState.coAuthorsData?.length > 0 && (
          <div className="spec-article__co_authors color-base-60 mt-2 text-sm">
            Co-authored by: {articleState.coAuthorsData.map((u) => (
              <span key={u.id} className="fw-bold mr-1">
                {u.name} (@{u.username})
              </span>
            ))}
          </div>
        )}
      </div>
    </header>
  );
}

const previewResponsePropTypes = PropTypes.shape({
  processed_html: PropTypes.string.isRequired,
  title: PropTypes.string,
  tags: PropTypes.array,
  cover_image: PropTypes.string,
});

export const Preview = ({
  previewLoading,
  previewResponse,
  articleState,
  errors,
  markdownLintErrors,
}) => {
  const previewBody = useRef(null);
  useEffect(() => {
    // The Markdown renderer emits empty permalink anchors. Name them from
    // their heading in the preview only, leaving the saved HTML untouched.
    previewBody.current
      ?.querySelectorAll(
        'a[name][href^="#"]:not([aria-label]):not([aria-labelledby])',
      )
      .forEach((link) => {
        const heading = link.closest('h1, h2, h3, h4, h5, h6');
        if (
          heading &&
          link.getAttribute('href') === `#${link.name}` &&
          !link.textContent.trim()
        ) {
          link.setAttribute('aria-label', heading.textContent.trim());
        }
      });
    if (previewResponse?.processed_html?.includes('twitter-timeline')) {
      attachTwitterTimelineScript();
    }
    initializeMermaidDiagrams();
    initializePageEmbedSandboxLoader(previewBody.current);
  }, [previewResponse]);

  if (previewLoading) {
    const coverImage = articleState.mainImage;
    const loadingPreview = (
      <LoadingPreview version={coverImage === null ? 'default' : 'cover'} />
    );
    return (
      <div className="crayons-article-form__content crayons-card">
        {loadingPreview}
      </div>
    );
  }

  return (
    <div className="crayons-article-form__content crayons-card">
      <article className="crayons-article">
        {titleArea({
          previewResponse,
          articleState,
          errors,
          markdownLintErrors,
        })}
        <div className="crayons-article__main">
          <div
            ref={previewBody}
            className="crayons-article__body text-styles"
            // eslint-disable-next-line react/no-danger
            dangerouslySetInnerHTML={{ __html: previewResponse.processed_html }}
          />
        </div>
      </article>
    </div>
  );
};

function attachTwitterTimelineScript() {
  const script = document.createElement('script');
  script.src = 'https://platform.twitter.com/widgets.js';
  script.async = true;
  document.body.appendChild(script);
  return () => {
    document.body.removeChild(script);
  };
}

Preview.propTypes = {
  previewLoading: PropTypes.bool,
  previewResponse: previewResponsePropTypes.isRequired,
  errors: PropTypes.object,
  markdownLintErrors: PropTypes.arrayOf(PropTypes.object),
  articleState: PropTypes.shape({
    id: PropTypes.number,
    title: PropTypes.string,
    tagList: PropTypes.string,
    description: PropTypes.string,
    canonicalUrl: PropTypes.string,
    series: PropTypes.string,
    allSeries: PropTypes.arrayOf(PropTypes.string),
    bodyMarkdown: PropTypes.string,
    published: PropTypes.bool,
    previewShowing: PropTypes.bool,
    helpShowing: PropTypes.bool,
    previewResponse: previewResponsePropTypes,
    helpHTML: PropTypes.string,
    submitting: PropTypes.bool,
    editing: PropTypes.bool,
    imageManagementShowing: PropTypes.bool,
    moreConfigShowing: PropTypes.bool,
    mainImage: PropTypes.string,
    videoSourceUrl: PropTypes.string,
    organization: PropTypes.shape({
      name: PropTypes.string.isRequired,
      bg_color_hex: PropTypes.string.isRequired,
      text_color_hex: PropTypes.string.isRequired,
      profile_image_90: PropTypes.string.isRequired,
    }),
    postUnderOrg: PropTypes.bool,
    errors: PropTypes.any,
    edited: PropTypes.bool,
    version: PropTypes.string,
  }).isRequired,
};

Preview.displayName = 'Preview';
