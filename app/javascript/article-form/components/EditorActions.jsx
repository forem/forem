import { h, Fragment } from 'preact';
import { useCallback, useContext, useMemo, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { parseArticleDate, formatScheduleDateTime } from '../dateHelpers';
import { EditorLabels } from '../EditorLabels';
import { findAiEvidence } from '../utilities/aiDisclosureEvidence';
import { Options } from './Options';
import { AiDisclosureModal } from './AiDisclosureModal';
import { ButtonNew as Button, Icon } from '@crayons';
import { locale } from '@utilities/locale';
import RobotIcon from '@images/robot.svg';
import SendIcon from '@images/send.svg';
import CalendarIcon from '@images/calendar.svg';
import CheckIcon from '@images/checkmark.svg';
import LinkIcon from '@images/link.svg';
import StackIcon from '@images/stack-line.svg';

export const EditorActions = ({
  onSaveDraft,
  onPublish,
  onClearChanges,
  published,
  publishedAtDate,
  publishedAtTime,
  schedulingEnabled,
  edited,
  version,
  passedData,
  onConfigChange,
  submitting,
  previewLoading,
  switchHelpContext,
}) => {
  const labels = useContext(EditorLabels);
  const isVersion1 = version === 'v1';
  const isVersion2 = version === 'v2';
  const [optionsModalSignal, setOptionsModalSignal] = useState(0);
  const [isAiModalOpen, setIsAiModalOpen] = useState(false);
  const [isPublishBlocked, setIsPublishBlocked] = useState(false);
  // "Not disclosed" is also the default, so remember whether the author chose it.
  const [choseDisclosure, setChoseDisclosure] = useState(false);
  // A new onClose callback deactivates the modal's focus trap on each edit.
  const closeAiModal = useCallback(() => {
    setIsAiModalOpen(false);
    setIsPublishBlocked(false);
  }, []);
  const aiEvidence = useMemo(
    () => (isAiModalOpen ? findAiEvidence(passedData.bodyMarkdown) : null),
    [isAiModalOpen, passedData.bodyMarkdown],
  );

  if (submitting) {
    return (
      <div className="crayons-article-form__footer flex items-center">
        <Button variant="primary" onClick={onPublish} disabled>
          {published && isVersion2
            ? 'Publishing...'
            : `Saving ${isVersion2 ? 'post' : ''}...`}
        </Button>
      </div>
    );
  }

  const now = new Date();
  const publishedAtObj = publishedAtDate
    ? parseArticleDate(`${publishedAtDate} ${publishedAtTime || '00:00'}`)
    : now;
  const schedule = publishedAtObj > now;
  const wasScheduled =
    Boolean(passedData.publishedAtWas) &&
    parseArticleDate(passedData.publishedAtWas) > now;

  // Extract advanced options for footer display
  const {
    canonicalUrl = '',
    series = '',
    publishedAtDate: scheduleDate = '',
    publishedAtTime: scheduleTime = '',
  } = passedData;
  const hasAdvancedOptions =
    canonicalUrl || series || (scheduleDate && scheduleTime && schedule);

  const reopenOptionsModal = () => {
    setOptionsModalSignal((prev) => prev + 1);
  };

  const aiDisclosureLabels = {
    no_ai: 'No AI',
    some_ai: 'Some AI',
    fully_autonomous: 'Fully Autonomous',
  };
  const currentAiLevel = passedData.aiDisclosureLevel;
  const hasAiDisclosure = currentAiLevel && currentAiLevel !== 'not_disclosed';
  const aiLabel = aiDisclosureLabels[currentAiLevel];
  const showAiDisclosure = isVersion2 && passedData?.aiDisclosureEnabled;
  const disclosureAnswered = Boolean(hasAiDisclosure || choseDisclosure);

  const handlePublish = (event) => {
    // Published posts stay editable without a choice: most predate disclosure.
    // A scheduled post is stored as published, but readers haven't seen it yet.
    const isPublic = published && !wasScheduled;
    if (showAiDisclosure && !isPublic && !disclosureAnswered) {
      event.preventDefault();
      setIsPublishBlocked(true);
      setIsAiModalOpen(true);
      return;
    }
    closeAiModal();
    onPublish(event);
  };

  let saveButtonText;
  let saveButtonIcon = CheckIcon;
  if (isVersion1) {
    saveButtonText = locale('core.article_form_save_changes');
  } else if (schedule) {
    saveButtonText = locale('core.article_form_schedule');
    saveButtonIcon = CalendarIcon;
  } else if (wasScheduled || !published) {
    // if the article was saved as scheduled, and the user clears publishedAt in the post options, the save button text is changed to "Publish"
    // to make it clear that the article is going to be published right away
    saveButtonText = locale('core.article_form_publish');
    saveButtonIcon = SendIcon;
  } else {
    saveButtonText = locale('core.article_form_save_changes');
  }

  return (
    <div
      id="editor-actions"
      className="crayons-article-form__footer flex items-center gap-2"
      onMouseEnter={switchHelpContext}
    >
      <div className="article-editor__actions flex items-center flex-wrap gap-2">
        <Button
          variant="primary"
          icon={saveButtonIcon}
          onClick={handlePublish}
          disabled={previewLoading}
          onFocus={(event) => switchHelpContext(event, 'editor-actions')}
        >
          {saveButtonText}
        </Button>

        {!(published || isVersion1) && (
          <Button
            variant="secondary"
            aria-label={labels.save_draft || 'Save draft'}
            onClick={onSaveDraft}
            disabled={previewLoading}
            onFocus={(event) => switchHelpContext(event, 'editor-actions')}
          >
            <span className="hidden s:inline">
              {labels.save_draft || 'Save draft'}
            </span>
            <span className="s:hidden">{labels.draft || 'Save draft'}</span>
          </Button>
        )}

        {showAiDisclosure && (
          <>
            <Button
              id="post-ai-disclosure-btn"
              icon={RobotIcon}
              title={labels.ai_options || 'AI Disclosure options'}
              aria-label={labels.ai_options || 'AI Disclosure options'}
              disabled={previewLoading}
              onClick={(e) => {
                e.preventDefault();
                setIsAiModalOpen(true);
              }}
            >
              <span className="hidden xl:inline-block ml-1">
                {hasAiDisclosure
                  ? `AI: ${aiLabel}`
                  : labels.disclosure || 'AI Disclosure'}
              </span>
            </Button>

            <AiDisclosureModal
              currentValue={currentAiLevel || 'not_disclosed'}
              isOpen={isAiModalOpen}
              answered={disclosureAnswered}
              evidence={aiEvidence}
              publishLabel={saveButtonText}
              onPublish={isPublishBlocked ? handlePublish : undefined}
              onClose={closeAiModal}
              onChange={(event) => {
                setChoseDisclosure(true);
                onConfigChange(event);
              }}
            />
          </>
        )}

        {isVersion2 && (
          <Options
            passedData={passedData}
            schedulingEnabled={schedulingEnabled}
            onConfigChange={onConfigChange}
            onSaveDraft={onSaveDraft}
            previewLoading={previewLoading}
            externalOpenSignal={optionsModalSignal}
            onFocus={(event) => switchHelpContext(event, 'editor-actions')}
          />
        )}

        {edited && (
          <Button
            onClick={onClearChanges}
            aria-label={labels.revert || 'Revert new changes'}
            title={labels.revert || 'Revert new changes'}
            className="article-editor__revert whitespace-nowrap color-base-60 hover:color-accent-danger fs-xs"
            disabled={previewLoading}
            onFocus={(event) => switchHelpContext(event, 'editor-actions')}
          >
            {labels.revert_short || 'Revert'}
          </Button>
        )}

        {hasAdvancedOptions && isVersion2 && (
          <div className="article-form-footer-pills hidden m:flex items-center gap-2">
            {scheduleDate && scheduleTime && schedule && (
              <button
                type="button"
                className="article-form-footer-pill cursor-pointer"
                title={formatScheduleDateTime(publishedAtObj)}
                onClick={reopenOptionsModal}
              >
                <Icon src={CalendarIcon} aria-hidden="true" />
                {labels.scheduled || 'Scheduled'}
              </button>
            )}
            {canonicalUrl && (
              <button
                type="button"
                className="article-form-footer-pill cursor-pointer"
                title={canonicalUrl}
                onClick={reopenOptionsModal}
              >
                <Icon src={LinkIcon} aria-hidden="true" />
                {labels.canonical || 'Canonical'}
              </button>
            )}
            {series && (
              <button
                type="button"
                className="article-form-footer-pill cursor-pointer"
                title={`Series: ${series}`}
                onClick={reopenOptionsModal}
              >
                <Icon src={StackIcon} aria-hidden="true" />
                <span>{series}</span>
              </button>
            )}
          </div>
        )}
      </div>
    </div>
  );
};

EditorActions.propTypes = {
  onSaveDraft: PropTypes.func.isRequired,
  onPublish: PropTypes.func.isRequired,
  published: PropTypes.bool.isRequired,
  publishedAtTime: PropTypes.string.isRequired,
  publishedAtDate: PropTypes.string.isRequired,
  schedulingEnabled: PropTypes.bool, // Kept for backward compatibility but always true now
  edited: PropTypes.bool.isRequired,
  version: PropTypes.string.isRequired,
  onClearChanges: PropTypes.func.isRequired,
  passedData: PropTypes.object.isRequired,
  onConfigChange: PropTypes.func.isRequired,
  submitting: PropTypes.bool.isRequired,
  previewLoading: PropTypes.bool.isRequired,
};

EditorActions.displayName = 'EditorActions';
