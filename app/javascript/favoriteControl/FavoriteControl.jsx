import { h, Fragment } from 'preact';
import { useRef, useState } from 'preact/hooks';
import { Icon, Modal, ButtonNew as Button } from '@crayons';
import FavoriteSVG from '@images/favorite.svg';
import FavoriteFilledSVG from '@images/favorite-filled.svg';
import FavoriteCheckedSVG from '@images/favorite-checked.svg';
import SmallFavoriteSVG from '@images/small-favorite.svg';
import SmallFavoriteFilledSVG from '@images/small-favorite-filled.svg';
import SmallFavoriteCheckedSVG from '@images/small-favorite-checked.svg';
import { makeFavorite } from './favoriteService';

// The article bar gets the full-size icon, comments and dropdowns the compact one.
const ICONS = {
  article: {
    outline: FavoriteSVG,
    filled: FavoriteFilledSVG,
    checked: FavoriteCheckedSVG,
  },
  comment: {
    outline: SmallFavoriteSVG,
    filled: SmallFavoriteFilledSVG,
    checked: SmallFavoriteCheckedSVG,
  },
  dropdown: {
    outline: SmallFavoriteSVG,
    filled: SmallFavoriteFilledSVG,
    checked: SmallFavoriteCheckedSVG,
  },
};

const iconFor = (variant, filled, checked) => {
  const set = ICONS[variant] || ICONS.article;
  if (!filled) {
    return set.outline;
  }
  return checked ? set.checked : set.filled;
};

const VARIANT_CLASS = {
  article: 'favorite-reaction',
  comment: 'crayons-btn crayons-btn--ghost crayons-btn--s crayons-btn--icon',
  dropdown: 'flex justify-between crayons-link crayons-link--block w-100 bg-transparent border-0',
};

const controlClass = (variant, favorited) =>
  [
    VARIANT_CLASS[variant] || VARIANT_CLASS.article,
    'favorite-control',
    favorited && 'favorite-control--favorited',
    variant !== 'dropdown' && 'crayons-tooltip__activator relative',
  ]
    .filter(Boolean)
    .join(' ');

const FavoriteIcon = ({ variant, filled = false, checked = false }) => {
  const gem = (
    <Icon
      src={iconFor(variant, filled, checked)}
      native
      aria-hidden="true"
      focusable="false"
      class={variant === 'dropdown' ? 'mx-2 shrink-0' : undefined}
    />
  );
  if (variant === 'comment' || variant === 'dropdown') {
    return gem;
  }
  return (
    <span class="crayons-reaction__icon crayons-reaction__icon--borderless">
      {gem}
    </span>
  );
};

const Tooltip = ({ label }) => (
  <span data-testid="tooltip" class="crayons-tooltip__content">
    {label}
  </span>
);

/**
 * Control for marking content as favorite (a "gem").
 *
 * Clicking the control opens a confirmation dialog first. The gem is only
 * awarded, through the existing favorite request, once the user confirms.
 *
 * The `label*` and `modal*` props, not listed below, are translated copy for
 * the control and its result dialogs.
 *
 * @param {object} props
 * @param {object|null} props.currentUser The signed-in user, or null for visitors.
 * @param {'article'|'comment'|'dropdown'} [props.variant] Where the control is rendered.
 * @param {'Article'|'Comment'} props.favoritableType The kind of content being favorited.
 * @param {number|string} props.favoritableId The id of the content being favorited.
 * @param {number|string} props.favoritableUserId The id of the content's author.
 * @param {boolean|string} props.favorited Whether the content is already a favorite.
 * @param {number|string} props.favoritedByUserId The id of the user who favorited it.
 * @param {string} [props.confirmTitle] Title of the confirmation dialog. Defaults
 *   to wording for a post or a comment, depending on `favoritableType`.
 * @param {string} [props.confirmBody] Description shown in the confirmation dialog.
 * @param {string} [props.confirmSubmit] Label of the button that awards the gem.
 * @param {string} [props.confirmCancel] Label of the button that closes the dialog.
 */
export const FavoriteControl = ({
  currentUser,
  variant = 'article',
  favoritableType,
  favoritableId,
  favoritableUserId,
  favorited: initialFavorited,
  favoritedByUserId: initialFavoritedByUserId,
  labelFavorite = 'Pick as gem',
  labelFavorited = 'Picked as gem',
  labelFavoritedByYou = 'Picked as gem by you',
  confirmTitle = favoritableType === 'Comment'
    ? 'Give this comment a Gem?'
    : 'Give this post a Gem?',
  confirmBody = favoritableType === 'Comment'
    ? 'Are you sure you want to give this comment a Gem?'
    : 'Are you sure you want to give this post a Gem?',
  confirmSubmit = 'Give Gem',
  confirmCancel = 'Cancel',
  modalTitle = 'Gem Picked!',
  modalBody = "You've picked this as a community gem!",
  modalRemainingZero = 'You have no more gems left to give out today.',
  modalRemainingOne = 'You have 1 more gem left to give out today.',
  modalRemainingOther = 'You have %{count} more gems left to give out today.',
  modalRemainingUnlimited = 'You have unlimited gems to give out.',
  modalRemainingEarnedZero = 'You have no gems left to give.',
  modalRemainingEarnedOne = 'You have 1 more gem to give.',
  modalRemainingEarnedOther = 'You have %{count} more gems to give.',
  modalClose = 'Got it',
  modalExhaustedTitle = 'Out of Gems',
  modalExhaustedBody = 'You have no more gems left to give out today. Your allowance will refresh soon!',
  modalExhaustedBodyEarned = 'You have no gems left to give. Each time one of your posts or comments is picked as a gem, you get another one to pass on.',
  modalExhaustedClose = 'Got it',
}) => {
  const [favorited, setFavorited] = useState(
    initialFavorited === 'true' || initialFavorited === true,
  );
  const [favoritedById, setFavoritedById] = useState(
    initialFavoritedByUserId ? Number(initialFavoritedByUserId) : null,
  );
  const [submitting, setSubmitting] = useState(false);
  // State updates are applied asynchronously, so a ref is what actually keeps
  // two rapid confirm clicks from sending two requests.
  const submittingRef = useRef(false);
  const [showConfirmModal, setShowConfirmModal] = useState(false);
  const [showSuccessModal, setShowSuccessModal] = useState(false);
  const [showExhaustedModal, setShowExhaustedModal] = useState(false);
  const [remainingAllowance, setRemainingAllowance] = useState(null);

  const userId = currentUser?.id ?? null;
  const favoritedByCurrentUser =
    favorited && userId != null && favoritedById === userId;

  const renderSuccessModal = () => {
    if (!showSuccessModal) {
      return null;
    }

    // A null allowance means the curator is not metered. Members who aren't
    // community leaders spend earned gems, which never refresh.
    const earned = currentUser?.community_leader !== true;
    let remainingText = modalRemainingUnlimited;
    if (remainingAllowance === 1) {
      remainingText = earned ? modalRemainingEarnedOne : modalRemainingOne;
    } else if (remainingAllowance === 0) {
      remainingText = earned ? modalRemainingEarnedZero : modalRemainingZero;
    } else if (remainingAllowance != null) {
      remainingText = (earned ? modalRemainingEarnedOther : modalRemainingOther).replace(
        '%{count}',
        String(remainingAllowance),
      );
    }

    return (
      <Modal
        title={modalTitle}
        onClose={() => setShowSuccessModal(false)}
        backdropDismissible
        size="small"
      >
        <div class="p-6 text-center grid gap-4" data-testid="gem-modal-content">
          <div
            class="mx-auto flex items-center justify-center"
            style={{
              width: '96px',
              height: '96px',
              color: 'var(--reaction-favorite-color, #7026b8)',
            }}
          >
            <FavoriteCheckedSVG
              aria-hidden="true"
              focusable="false"
              width="96"
              height="96"
              style={{ width: '96px', height: '96px' }}
            />
          </div>
          <p class="fs-l fw-bold m-0">{modalBody}</p>
          <p class="fs-base color-base-70 m-0">{remainingText}</p>
          <div class="mt-2">
            <Button
              variant="primary"
              size="large"
              onClick={() => setShowSuccessModal(false)}
            >
              {modalClose}
            </Button>
          </div>
        </div>
      </Modal>
    );
  };

  const renderExhaustedModal = () => {
    if (!showExhaustedModal) {
      return null;
    }

    return (
      <Modal
        title={modalExhaustedTitle}
        onClose={() => setShowExhaustedModal(false)}
        backdropDismissible
        size="small"
      >
        <div class="p-6 text-center grid gap-4" data-testid="gem-exhausted-modal-content">
          <div
            class="mx-auto flex items-center justify-center"
            style={{
              width: '96px',
              height: '96px',
              color: 'var(--base-60, #717171)',
            }}
          >
            <FavoriteSVG
              aria-hidden="true"
              focusable="false"
              width="96"
              height="96"
              style={{ width: '96px', height: '96px' }}
            />
          </div>
          <p class="fs-base color-base-70 m-0">
            {currentUser?.community_leader === true
              ? modalExhaustedBody
              : modalExhaustedBodyEarned}
          </p>
          <div class="mt-2">
            <Button
              variant="secondary"
              size="large"
              onClick={() => setShowExhaustedModal(false)}
            >
              {modalExhaustedClose}
            </Button>
          </div>
        </div>
      </Modal>
    );
  };

  /**
   * Closes the confirmation dialog without awarding a gem (Cancel, the close
   * button, Escape and, before submitting, a backdrop click).
   *
   * Dismissing is ignored while a request is in flight, otherwise the dialog
   * could disappear while the gem is still being awarded.
   */
  const closeConfirmModal = () => {
    if (submittingRef.current) {
      return;
    }
    setShowConfirmModal(false);
  };

  /**
   * Renders the dialog that asks the user to confirm giving the gem, with a
   * "Give Gem" and a "Cancel" action. Both are disabled while the request is
   * in flight.
   *
   * @returns {import('preact').VNode|null} The dialog, or null while it is closed.
   */
  const renderConfirmModal = () => {
    if (!showConfirmModal) {
      return null;
    }

    // The article page mounts more than one control (variant) for the same
    // article, so the variant is part of the id to keep each dialog's unique.
    const descriptionId = `favorite-confirm-description-${variant}-${favoritableType}-${favoritableId}`;

    return (
      <Modal
        title={confirmTitle}
        describedBy={descriptionId}
        onClose={closeConfirmModal}
        // A click outside deactivates the focus trap, so it can't stay enabled
        // while the dialog refuses to close: focus would escape a visible,
        // aria-modal dialog.
        backdropDismissible={!submitting}
        size="small"
      >
        <div class="text-center grid gap-7" data-testid="gem-confirm-modal-content">
          <p id={descriptionId} class="fs-base fw-bold m-0">
            {confirmBody}
          </p>
          <div class="flex justify-center gap-2">
            <Button
              variant="primary"
              disabled={submitting}
              onClick={submitFavorite}
            >
              {confirmSubmit}
            </Button>
            <Button
              variant="secondary"
              disabled={submitting}
              onClick={closeConfirmModal}
            >
              {confirmCancel}
            </Button>
          </div>
        </div>
      </Modal>
    );
  };

  if (favorited) {
    const label = favoritedByCurrentUser ? labelFavoritedByYou : labelFavorited;
    if (variant === 'dropdown') {
      return (
        <Fragment>
          <span
            class={controlClass(variant, true)}
            role="img"
            aria-label={label}
          >
            <span class="fw-bold">{label}</span>
            <FavoriteIcon
              variant={variant}
              filled
              checked={favoritedByCurrentUser}
            />
          </span>
          {renderSuccessModal()}
          {renderExhaustedModal()}
        </Fragment>
      );
    }

    return (
      <Fragment>
        <span class={controlClass(variant, true)} role="img" aria-label={label}>
          <FavoriteIcon
            variant={variant}
            filled
            checked={favoritedByCurrentUser}
          />
          <Tooltip label={label} />
        </span>
        {renderSuccessModal()}
        {renderExhaustedModal()}
      </Fragment>
    );
  }

  // Community leaders and users with favorite allowance get the control
  const canSeeControl =
    currentUser?.community_leader === true ||
    (currentUser?.favorite_allowance != null && currentUser.favorite_allowance > 0);

  if (!canSeeControl) {
    return null;
  }

  // A user can't favorite their own content
  if (userId != null && Number(favoritableUserId) === userId) {
    return null;
  }

  /**
   * Click handler for the gem button. It only asks for confirmation: nothing
   * is sent, and no allowance is spent, until the user confirms in the dialog.
   * Users with no allowance left see the "Out of Gems" modal instead.
   */
  const onClick = () => {
    if (submittingRef.current) return;

    if (currentUser?.favorite_allowance != null && currentUser.favorite_allowance <= 0) {
      setShowExhaustedModal(true);
      return;
    }

    setShowConfirmModal(true);
  };

  /**
   * Awards the gem through the existing favorite request, once the user has
   * confirmed. Ignores repeated calls while a request is already in flight.
   * Whatever the outcome (success, error or no allowance), the confirmation
   * dialog is closed afterwards.
   *
   * @returns {Promise<void>}
   */
  const submitFavorite = async () => {
    if (submittingRef.current) return;

    submittingRef.current = true;
    setSubmitting(true);
    try {
      const response = await makeFavorite({ favoritableId, favoritableType });
      if (response.ok) {
        const data = await response.json().catch(() => ({}));
        const remaining =
          data.remaining_allowance !== undefined
            ? data.remaining_allowance
            : currentUser?.favorite_allowance != null
              ? Math.max(0, currentUser.favorite_allowance - 1)
              : null;
        setFavorited(true);
        setFavoritedById(userId);
        setRemainingAllowance(remaining);
        setShowSuccessModal(true);
        return;
      }

      const { error, code } = await response.json().catch(() => ({}));

      if (code === 'already_favorited') {
        setFavorited(true);
        setFavoritedById(null);
      } else if (code === 'no_allowance') {
        setShowExhaustedModal(true);
        return;
      }

      if (error && typeof window.top.addSnackbarItem === 'function') {
        window.top.addSnackbarItem({ message: error, addCloseButton: true });
      }
    } finally {
      submittingRef.current = false;
      setSubmitting(false);
      // Whatever the outcome (success, error, exhausted allowance), the
      // confirmation has been answered, so the dialog always closes here.
      setShowConfirmModal(false);
    }
  };

  if (variant === 'dropdown') {
    return (
      <Fragment>
        <button
          type="button"
          class={controlClass(variant, false)}
          aria-label={labelFavorite}
          disabled={submitting}
          onClick={onClick}
        >
          <span class="fw-bold">{labelFavorite}</span>
          <FavoriteIcon variant={variant} />
        </button>
        {renderConfirmModal()}
        {renderSuccessModal()}
        {renderExhaustedModal()}
      </Fragment>
    );
  }

  return (
    <Fragment>
      <button
        type="button"
        class={controlClass(variant, false)}
        aria-label={labelFavorite}
        disabled={submitting}
        onClick={onClick}
      >
        <FavoriteIcon variant={variant} />
        <Tooltip label={labelFavorite} />
      </button>
      {renderConfirmModal()}
      {renderSuccessModal()}
      {renderExhaustedModal()}
    </Fragment>
  );
};
