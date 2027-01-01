export const jsonToForm = (data) => {
  const form = new FormData();
  data.forEach((item) => form.append(item.key, item.value));
  return form;
};

export const getContentOfToken = (token) =>
  document.querySelector(`meta[name='${token}']`).content;

export const updateOnboarding = (lastPage) => {
  const csrfToken = getContentOfToken('csrf-token');
  fetch('/onboarding', {
    method: 'PATCH',
    headers: {
      'X-CSRF-Token': csrfToken,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ user: { last_onboarding_page: lastPage } }),
    credentials: 'same-origin',
  });
};

/**
 * A util function to fetch the user's data from off of the document's body.
 *
 *
 * @returns {Object|null} A JSON object with the parsed user data, or null if unavailable.
 */
export const userData = () => {
  const { user = null } = document.body.dataset;
  if (!user) {
    return null;
  }
  try {
    return JSON.parse(user);
  } catch (error) {
    console.error('Error parsing user data:', error);
    return null;
  }
};

export async function sendFollowStepRequest(path, method, payload) {
  const response = await fetch(path, {
    method,
    headers: {
      'X-CSRF-Token': getContentOfToken('csrf-token'),
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(payload),
    credentials: 'same-origin',
  });

  if (!response.ok) throw new Error(response.statusText);
}

export async function saveSelectedFollows(selected, followableType, savedIds) {
  const pending = selected.filter(({ id }) => !savedIds.has(id));
  const results = await Promise.allSettled(
    pending.map(async ({ id }) => {
      await sendFollowStepRequest('/follows', 'POST', {
        followable_type: followableType,
        followable_id: id,
        verb: 'follow',
      });
      savedIds.add(id);
    }),
  );

  // Wait for every request so a retry cannot duplicate still-pending writes.
  if (results.some(({ status }) => status === 'rejected')) {
    throw new Error('Unable to save follows');
  }
}

export async function submitFollowStep(step, save) {
  if (step.followSubmissionInFlight) return;

  step.followSubmissionInFlight = true;
  step.setState({ saving: true, saveError: false });
  let succeeded = false;
  try {
    await save();
    succeeded = true;
  } catch {
    return;
  } finally {
    step.followSubmissionInFlight = false;
    step.setState({ saving: false, saveError: !succeeded });
  }
  step.props.next();
}
