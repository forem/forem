const UPLOADING_IMAGE_PLACEHOLDER = '![Uploading image](...)';
let nextUploadId = 0;

export function startMarkdownImageUpload(
  textarea,
  { trailingNewline = false } = {},
) {
  if (!textarea?.isConnected) return null;

  // Every request owns a distinct marker, even when the same editor starts
  // an upload before an earlier request has finished.
  let marker;
  do {
    marker = `${UPLOADING_IMAGE_PLACEHOLDER}<!--forem-image-upload:${++nextUploadId}-->`;
  } while (textarea.value.includes(marker));
  const insertion = `\n${marker}${trailingNewline ? '\n' : ''}`;
  const { value, selectionStart, selectionEnd } = textarea;
  textarea.value =
    value.slice(0, selectionStart) + insertion + value.slice(selectionEnd);
  const cursor = selectionStart + marker.length + 1;
  textarea.setSelectionRange(cursor, cursor);

  return { textarea, marker, insertion };
}

export function finishMarkdownImageUpload(upload, markdown = '') {
  const textarea = upload?.textarea;
  if (!textarea?.isConnected) return;

  const { value, selectionStart, selectionEnd, selectionDirection } = textarea;
  const { marker, insertion } = upload;
  // On failure, remove the complete inserted block when it is intact.
  const placeholder =
    !markdown && value.includes(insertion) ? insertion : marker;
  const index = value.indexOf(placeholder);
  if (index === -1) return;

  const end = index + placeholder.length;
  const shift = markdown.length - placeholder.length;
  const adjustPosition = (position) => {
    if (position <= index) return position;
    if (position >= end) return position + shift;
    return index + markdown.length;
  };

  textarea.value = value.slice(0, index) + markdown + value.slice(end);
  textarea.dispatchEvent(new Event('input'));
  textarea.setSelectionRange(
    adjustPosition(selectionStart),
    adjustPosition(selectionEnd),
    selectionDirection,
  );
}
