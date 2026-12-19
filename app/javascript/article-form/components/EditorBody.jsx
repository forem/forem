import { h } from 'preact';
import PropTypes from 'prop-types';
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks';
import { locale } from '@utilities/locale';
import { Toolbar } from './Toolbar';
import { handleImagePasted } from './pasteImageHelpers';
import {
  enableLinkPasteOverSelection,
  handleURLPasted,
  URL_REGEX,
} from './pasteURLHelpers';
import {
  handleImageUploadSuccess,
  handleImageUploading,
  handleImageUploadFailure,
} from './imageUploadHelpers';
import { handleImageDrop, onDragOver, onDragExit } from './dragAndDropHelpers';
import { usePasteImage } from '@utilities/pasteImage';
import { useDragAndDrop } from '@utilities/dragAndDrop';
import { fetchSearch } from '@utilities/search';
import { AutocompleteTriggerTextArea } from '@crayons/AutocompleteTriggerTextArea';
import { gatherPriorityUserIds } from '../../shared/helpers/contextUsers';

export const EditorBody = ({
  onChange,
  defaultValue,
  switchHelpContext,
  version,
  textAreaId = 'article_body_markdown',
  textAreaName = 'body_markdown',
  placeholder,
  ariaLabel = 'Post Content',
  className = 'crayons-textfield crayons-textfield--ghost crayons-article-form__body__field ff-monospace fs-l h-100',
}) => {
  const textAreaRef = useRef(null);
  // Tracks whether the current input event originated from a paste. Used to
  // suppress mention-suggestion lookups when a paste happens to end on an
  // @handle (e.g. "Hey @john"), without altering the pasted markdown.
  const isPastingRef = useRef(false);

  const { setElement } = useDragAndDrop({
    onDrop: handleImageDrop(
      handleImageUploading(textAreaRef),
      handleImageUploadSuccess(textAreaRef),
      handleImageUploadFailure(textAreaRef),
    ),
    onDragOver,
    onDragExit,
  });

  const setPasteElement = usePasteImage({
    onPaste: handleImagePasted(
      handleImageUploading(textAreaRef),
      handleImageUploadSuccess(textAreaRef),
      handleImageUploadFailure(textAreaRef),
    ),
  });

  useLayoutEffect(() => {
    if (textAreaRef.current) {
      setElement(textAreaRef.current);
      setPasteElement(textAreaRef.current);
    }
  }, [setElement, setPasteElement]);

  // If it's a URL, offer to embed it. Otherwise let the browser paste the text
  // normally so body_markdown is saved exactly as the author wrote it. Mentions
  // are handled server-side by Html::Parser#wrap_mentions_with_links, which
  // already skips <code>, so pasted @handles in code are never linked/notified.
  useEffect(() => {
    // Make sure we are in the editor
    const textarea = textAreaRef.current;
    if (!textarea) return;

    const urlHandler = handleURLPasted(textAreaRef);
    // Registered before onPaste so a URL pasted over selected text becomes a
    // Markdown link instead of offering an embed.
    const disableLinkPaste = enableLinkPasteOverSelection(textarea);

    // Handle text that was pasted into the editor
    const onPaste = (e) => {
      // Already turned into a Markdown link by enableLinkPasteOverSelection
      if (e.defaultPrevented) return;

      // If files are present in the clipboard, let the image paste handler deal with it
      const types = e.clipboardData?.types;
      if (types && (types.includes?.('Files') || types.contains?.('Files'))) {
        return;
      }

      // Get the clipboard data
      const dt = e.clipboardData || window.clipboardData;
      const pastedText = dt?.getData?.('text/plain') ?? '';

      if (!pastedText) return; // If no text, do not proceed

      const trimmed = pastedText.trim();

      // If it's a URL, treat it as a URL
      const isProbablyURL = URL_REGEX.test(trimmed);
      if (isProbablyURL) {
        urlHandler(e);
        return;
      }

      // For plain text, let the browser handle the paste normally. This keeps
      // the native undo stack intact and leaves the saved markdown untouched.
      //
      // Flag that the upcoming input event came from a paste so the mention
      // autocomplete can skip its /search/usernames lookup. A paste that ends
      // on an @handle would otherwise leave the caret right after it and open
      // the suggestion dropdown. Reset on the next tick in case the paste is
      // cancelled and no input event fires.
      isPastingRef.current = true;
      setTimeout(() => {
        isPastingRef.current = false;
        // Exit combobox mode if the paste-triggered input opened it. Clicking
        // the textarea runs AutocompleteTriggerTextArea's handleTextAreaClicked,
        // which dispatches exitComboboxMode.
        textarea.click();
      }, 0);
    };

    textarea.addEventListener('paste', onPaste);
    return () => {
      disableLinkPaste();
      textarea.removeEventListener('paste', onPaste);
    };
  }, []);

  return (
    <div
      data-testid="article-form__body"
      className="crayons-article-form__body drop-area text-padding"
    >
      <Toolbar version={version} textAreaId={textAreaId} />
      <AutocompleteTriggerTextArea
        triggerCharacter="@"
        maxSuggestions={6}
        searchInstructionsMessage="Type to search for a user"
        ref={textAreaRef}
        fetchSuggestions={(username) => {
          // Don't look up mentions for a token that only appeared because of a
          // paste. The pasted markdown is kept verbatim; we just avoid opening
          // the suggestion dropdown and hitting /search/usernames.
          if (isPastingRef.current) {
            return Promise.resolve([]);
          }

          const priorityUserIds = gatherPriorityUserIds(textAreaRef.current);
          const params = { username };

          if (priorityUserIds.length) {
            params.priority_user_ids = priorityUserIds;
          }

          return fetchSearch('usernames', params).then(({ result }) =>
            result.map((user) => ({ ...user, value: user.username })),
          );
        }}
        autoResize
        onChange={onChange}
        onFocus={switchHelpContext}
        aria-label={ariaLabel}
        name={textAreaName}
        id={textAreaId}
        defaultValue={defaultValue}
        placeholder={placeholder || locale('core.editor_body_placeholder')}
        className={className}
      />
    </div>
  );
};

EditorBody.propTypes = {
  onChange: PropTypes.func.isRequired,
  defaultValue: PropTypes.string.isRequired,
  switchHelpContext: PropTypes.func,
  version: PropTypes.string,
  textAreaId: PropTypes.string,
  textAreaName: PropTypes.string,
  placeholder: PropTypes.string,
  ariaLabel: PropTypes.string,
  className: PropTypes.string,
};

EditorBody.displayName = 'EditorBody';