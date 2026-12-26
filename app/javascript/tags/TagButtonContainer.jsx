import { h } from 'preact';
import { useRef, useState } from 'preact/hooks';
import PropTypes from 'prop-types';
import { addSnackbarItem } from '../Snackbar';

/* global browserStoreCache */

/**
 * Renders the updated buttons component for a given tag card
 * @param {number} props.id The id of the tag
 * @param {string} props.name The name of the tag
 * @param {boolean} props.isFollowing Whether the user is following the tag
 * @param {string} props.isHidden Whether the tag is hidden
 *
 * @returns Updates the given Tag buttons (Follow and Hide) with the correct labels, buttons and actions.
 */
export const Tag = ({ id, name, isFollowing, isHidden }) => {
  const [following, setFollowing] = useState(isFollowing);
  const [hidden, setHidden] = useState(isHidden);
  const [pending, setPending] = useState(false);
  const requestPending = useRef(false);

  let followingButton;

  const toggleFollowButton = () => {
    const updatedFollowState = !following;

    submitTagChange(
      { following: updatedFollowState, hidden },
      null,
      `You have ${following ? 'un' : ''}followed ${name}.`,
    );
  };

  const toggleHideButton = () => {
    // if the tag's new state will be hidden (clicked on the hide button) then we we set it to following.
    // if the tags new state is to be unhidden (clicked on the unhide button) then we set it to unfollow.
    const updatedHiddenState = !hidden;
    const updatedFollowState = updatedHiddenState;

    submitTagChange(
      { hidden: updatedHiddenState, following: updatedFollowState },
      updatedHiddenState,
      `You have ${hidden ? 'un' : ''}hidden ${name}.`,
    );
  };

  const submitTagChange = async (changes, updatedHiddenState, message) => {
    if (requestPending.current) return;
    requestPending.current = true;
    setPending(true);

    try {
      const response = await postFollowItem(changes);
      if (!response.ok || response.redirected)
        throw new Error('Unable to update tag');
      updateItem(updatedHiddenState, changes.following, message);
    } catch {
      addSnackbarItem({
        message: `An error has occurred.`,
        addCloseButton: true,
      });
    } finally {
      requestPending.current = false;
      setPending(false);
    }
  };

  const updateItem = (updatedHiddenState, updatedFollowState, message) => {
    if (updatedHiddenState !== null) {
      setHidden(updatedHiddenState);
    }
    setFollowing(updatedFollowState);
    try {
      browserStoreCache('remove');
    } catch (error) {
      console.error(
        'Unable to clear the browser cache after updating a tag.',
        error,
      );
    }
    addSnackbarItem({
      message,
      addCloseButton: true,
    });
    return;
  };

  const postFollowItem = ({ following, hidden }) => {
    return fetch('/follows', {
      method: 'POST',
      headers: {
        Accept: 'application/json',
        'X-CSRF-Token': window.csrfToken,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        followable_type: 'Tag',
        followable_id: id,
        verb: `${following ? '' : 'un'}follow`,
        explicit_points: hidden ? -1 : 1,
      }),
      credentials: 'same-origin',
    });
  };

  const hideButtonLabel = hidden ? 'Unhide' : 'Hide';
  const followButtonLabel = following ? 'Following' : 'Follow';

  if (!hidden) {
    followingButton = (
      <button
        onClick={toggleFollowButton}
        aria-disabled={pending}
        className={`${
          following
            ? 'crayons-btn crayons-btn--outlined'
            : 'c-btn c-btn--primary'
        }`}
        aria-pressed={following}
        aria-label={`${followButtonLabel} tag: ${name}`}
      >
        {followButtonLabel}
      </button>
    );
  }

  return (
    <div className="tag-card__actions flex gap-2">
      {followingButton}
      <button
        onClick={toggleHideButton}
        aria-disabled={pending}
        className={`c-btn ${hidden ? 'c-btn--primary c-btn--destructive' : ''}`}
        aria-label={`${hideButtonLabel} tag: ${name}`}
      >
        {hideButtonLabel}
      </button>
    </div>
  );
};

Tag.propTypes = {
  id: PropTypes.string.isRequired,
  name: PropTypes.string.isRequired,
  following: PropTypes.bool,
  hidden: PropTypes.bool,
};
