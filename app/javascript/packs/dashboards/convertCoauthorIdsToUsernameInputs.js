import { h, render } from 'preact';
import { createLoader } from '../../dashboard/loader';
import { listenUntilAbort, mountDashboard } from '../../dashboard/mount';
import { UsernameInput } from '@components/UsernameInput';
import { UserStore } from '@components/UserStore';

function members(url, cache, signal) {
  if (!cache.has(url)) {
    const request = (signal ? fetch(url, { signal }) : fetch(url))
      .then((response) => {
        if (!response.ok || response.redirected) throw new Error();
        return response.json();
      })
      .then((data) => new UserStore(data))
      .catch((error) => {
        cache.delete(url);
        throw error;
      });
    cache.set(url, request);
  }
  return cache.get(url);
}

export async function convertCoauthorIdsToUsernameInputs(
  scope = document,
  cache = new Map(),
  signal,
) {
  const fields = scope.querySelectorAll('.article_org_co_author_ids_list');
  await Promise.all(
    Array.from(fields, async (field) => {
      const users = await members(field.dataset.fetchUsers, cache, signal);
      if (signal?.aborted || !field.isConnected) return;
      field.type = 'hidden';
      const author = field.form.elements.namedItem('article[user_id]');
      const label = field.dataset.label || 'Add up to 4';
      render(
        <UsernameInput
          labelText={label}
          placeholder={`${label}...`}
          maxSelections={4}
          inputId={`auto${field.id}`}
          defaultValue={users.matchingIds(
            field.value.split(',').map((id) => id.trim()),
          )}
          fetchSuggestions={(term) =>
            users.search(term, { except: author.value })
          }
          handleSelectionsChanged={(ids) => {
            field.value = ids;
          }}
        />,
        field.parentElement,
      );
    }),
  );
}

function initializeBylines(root, lifetime) {
  if (!root.querySelector('#dashboard-authors')) return;
  const cache = new Map();
  const loaders = new WeakMap();

  function load(form) {
    if (
      !form ||
      form.dataset.initialized ||
      form.getAttribute('aria-busy') === 'true'
    )
      return;
    const loading = form.querySelector('[data-coauthors-loading]');
    if (!loading) return;
    const error = form.querySelector('[data-coauthors-error]');
    const submit = form.querySelector('[type="submit"]');

    if (!loaders.has(form)) {
      loaders.set(
        form,
        createLoader(lifetime, {
          setLoading(pending) {
            form.setAttribute('aria-busy', pending);
            loading.hidden = !pending;
            if (pending) error.hidden = true;
          },
          onError() {
            error.hidden = false;
          },
          async load(signal) {
            await convertCoauthorIdsToUsernameInputs(form, cache, signal);
            if (signal.aborted || !form.isConnected) return;
            form.dataset.initialized = 'true';
            submit.disabled = false;
          },
        }),
      );
    }
    loaders.get(form)();
  }

  listenUntilAbort(lifetime, root, 'click', ({ target }) => {
    const menu = target.closest('.js-ellipsis-menu');
    if (
      menu &&
      target.closest('.js-ellipsis-menu > button, [data-coauthors-retry]')
    ) {
      load(menu.querySelector('.dashboard-byline'));
    }
  });
  // The author menu may already be open if the Preact runtime loaded late.
  root
    .querySelectorAll('.js-ellipsis-menu > [aria-expanded="true"]')
    .forEach((trigger) => {
      load(trigger.parentElement.querySelector('.dashboard-byline'));
    });
}

mountDashboard('.dashboard-posts', initializeBylines);
