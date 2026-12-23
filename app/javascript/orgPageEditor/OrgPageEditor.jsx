import { h } from 'preact';
import { useState, useRef, useEffect } from 'preact/hooks';
import { EditorBody } from '../article-form/components/EditorBody';
import { Tabs } from '../article-form/components/Tabs';
import { initializePageEmbedSandboxLoader } from '@utilities/pageEmbedSandboxLoader';

const TEXTAREA_ID = 'org_page_markdown';
const PLACEHOLDER = `Use Markdown and Liquid tags to customize your org page.\n\nExample:\n{% org_team your-org-slug %}\n{% org_team your-org-slug limit=5 %}\n{% org_posts your-org-slug %}\n{% org_posts your-org-slug limit=5 sort=reactions min_reactions=10 since=30d %}`;

const HEADER_HEIGHT = 56;

export const OrgPageEditor = ({
  defaultValue,
  textAreaName,
  previewUrl,
  placeholder,
}) => {
  const [previewShowing, setPreviewShowing] = useState(false);
  const [previewHTML, setPreviewHTML] = useState('');
  const [previewLoading, setPreviewLoading] = useState(false);
  const [previewError, setPreviewError] = useState(null);
  const bodyRef = useRef(defaultValue);
  const containerRef = useRef(null);
  const headerRef = useRef(null);
  const previewContainerRef = useRef(null);
  const previewRequestRef = useRef(null);
  const [fixedStyle, setFixedStyle] = useState(null);

  useEffect(() => () => previewRequestRef.current?.abort(), []);

  useEffect(() => {
    if (!previewShowing || previewLoading || previewError || !previewHTML) return;
    if (previewContainerRef.current) {
      initializePageEmbedSandboxLoader(previewContainerRef.current);
    }
  }, [previewShowing, previewLoading, previewError, previewHTML]);

  useEffect(() => {
    const update = () => {
      const container = containerRef.current;
      if (!container) return;

      const rect = container.getBoundingClientRect();
      const headerEl = headerRef.current;
      const headerH = headerEl ? headerEl.offsetHeight : 40;

      if (rect.top < HEADER_HEIGHT && rect.bottom > HEADER_HEIGHT + headerH) {
        setFixedStyle({
          position: 'fixed',
          top: `${HEADER_HEIGHT}px`,
          left: `${rect.left}px`,
          width: `${rect.width}px`,
        });
      } else {
        setFixedStyle(null);
      }
    };

    window.addEventListener('scroll', update, { passive: true });
    window.addEventListener('resize', update, { passive: true });
    update();
    return () => {
      window.removeEventListener('scroll', update);
      window.removeEventListener('resize', update);
    };
  }, []);

  const handleChange = (e) => {
    bodyRef.current = e.target.value;
  };

  const scrollToEditor = () => {
    const container = containerRef.current;
    if (container) {
      const top = container.getBoundingClientRect().top + window.scrollY - HEADER_HEIGHT - 8;
      window.scrollTo({ top, behavior: 'smooth' });
    }
  };

  const togglePreview = () => {
    previewRequestRef.current?.abort();
    previewRequestRef.current = null;
    if (previewShowing) {
      setPreviewShowing(false);
      scrollToEditor();
      return;
    }

    const textarea = containerRef.current?.querySelector(`#${TEXTAREA_ID}`);
    bodyRef.current = textarea?.value ?? bodyRef.current;
    const controller = new AbortController();
    previewRequestRef.current = controller;

    setPreviewShowing(true);
    setPreviewLoading(true);
    setPreviewError(null);
    scrollToEditor();

    fetch(previewUrl, {
      method: 'POST',
      headers: {
        Accept: 'application/json',
        'Content-Type': 'application/json',
        'X-CSRF-Token': window.csrfToken,
      },
      body: JSON.stringify({ body_markdown: bodyRef.current }),
      credentials: 'same-origin',
      signal: controller.signal,
    })
      .then((res) => res.json())
      .then((data) => {
        if (controller.signal.aborted) return;
        if (data.error) {
          setPreviewError(data.error);
        } else {
          setPreviewHTML(data.processed_html);
        }
        setPreviewLoading(false);
      })
      .catch(() => {
        if (controller.signal.aborted) return;
        setPreviewError('Failed to load preview');
        setPreviewLoading(false);
      });
  };

  return (
    <div className="crayons-article-form__content" ref={containerRef}>
      {fixedStyle && (
        <div className="crayons-article-form__header--placeholder" />
      )}
      <div
        className={`crayons-article-form__header${fixedStyle ? ' crayons-article-form__header--fixed' : ''}`}
        ref={headerRef}
        style={fixedStyle || undefined}
      >
        <Tabs previewShowing={previewShowing} onPreview={togglePreview} />
      </div>
      {previewShowing ? (
        <div className="crayons-article-form__body text-padding">
          {previewLoading && (
            <p className="fs-base color-base-60 p-4">Loading preview...</p>
          )}
          {previewError && (
            <div className="crayons-notice crayons-notice--danger m-4">
              {previewError}
            </div>
          )}
          {!previewLoading && !previewError && (
            <div>
              <p className="fs-s color-base-60 px-4 pt-3 pb-0" style={{ fontStyle: 'italic' }}>
                Preview may differ slightly from the published page.
              </p>
              <div
                ref={previewContainerRef}
                className="crayons-article__body text-styles p-4"
                dangerouslySetInnerHTML={{ __html: previewHTML }}
              />
            </div>
          )}
        </div>
      ) : (
        <EditorBody
          defaultValue={bodyRef.current}
          onChange={handleChange}
          textAreaId={TEXTAREA_ID}
          textAreaName={textAreaName}
          placeholder={placeholder || PLACEHOLDER}
          ariaLabel="Page content"
          version="v2"
        />
      )}
    </div>
  );
};

OrgPageEditor.displayName = 'OrgPageEditor';
