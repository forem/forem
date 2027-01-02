import { h } from 'preact';
import { useCallback, useEffect, useRef, useState } from 'preact/hooks';

export function CommentCuePopup({ message, closeLabel, onDismiss }) {
  const [leaving, setLeaving] = useState(false);
  const popupRef = useRef(null);

  const beginDismiss = useCallback(() => {
    if (window.matchMedia?.('(prefers-reduced-motion: reduce)').matches) {
      onDismiss();
      return;
    }
    setLeaving(true);
  }, [onDismiss]);

  useEffect(() => {
    if (leaving) return undefined;

    const onKey = (e) => {
      if (e.key === 'Escape') beginDismiss();
    };
    const onClick = (e) => {
      if (popupRef.current && !popupRef.current.contains(e.target)) beginDismiss();
    };

    document.addEventListener('keydown', onKey);
    document.addEventListener('mousedown', onClick);

    return () => {
      document.removeEventListener('keydown', onKey);
      document.removeEventListener('mousedown', onClick);
    };
  }, [leaving, beginDismiss]);

  useEffect(() => {
    if (!leaving) return undefined;

    const popup = popupRef.current;
    const cleanup = () => {
      popup.removeEventListener('animationend', finish);
      popup.removeEventListener('animationcancel', finish);
    };
    const finish = (event) => {
      if (
        event.target !== popup ||
        event.animationName !== 'comment-cue-popup-out'
      ) {
        return;
      }
      cleanup();
      onDismiss();
    };
    popup.addEventListener('animationend', finish);
    popup.addEventListener('animationcancel', finish);

    return cleanup;
  }, [leaving, onDismiss]);

  return (
    <div
      ref={popupRef}
      class={`comment-cue-popup${leaving ? ' comment-cue-popup--leaving' : ''}`}
      role="status"
      aria-live="polite"
    >
      <p class="comment-cue-popup__message">{message}</p>
      <button
        type="button"
        class="comment-cue-popup__close"
        aria-label={closeLabel}
        onClick={beginDismiss}
      >
        ×
      </button>
    </div>
  );
}
