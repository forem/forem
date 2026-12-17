import { locale } from '../utilities/locale';

function setupSidebar(form) {
  const sidebar = form.querySelector('#sidebar');
  const toggle = form.querySelector('#toggle-pages');
  const narrow = matchMedia('(max-width: 960px)');
  const filter = form.querySelector('#filter');
  const files = [...form.querySelectorAll('#files a')];

  function show(visible) {
    sidebar.hidden = !visible;
    toggle.setAttribute('aria-expanded', visible);
    if (visible)
      sidebar
        .querySelector('[aria-current]')
        .scrollIntoView({ block: 'nearest' });
  }
  show(!narrow.matches || form.dataset.invalid === 'true');
  narrow.addEventListener('change', () => show(!narrow.matches));
  toggle.addEventListener('click', () => show(sidebar.hidden));
  sidebar.addEventListener('invalid', () => show(true), true);
  form.addEventListener('click', (event) => {
    if (
      narrow.matches &&
      !sidebar.contains(event.target) &&
      !toggle.contains(event.target) &&
      !event.target.closest('.actions')
    ) {
      show(false);
    }
  });
  sidebar.addEventListener('keydown', (event) => {
    if (event.key === 'Escape') {
      show(false);
      toggle.focus();
    }
  });
  filter?.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') {
      event.preventDefault();
      files.find((file) => !file.hidden)?.focus();
    }
  });
  filter?.addEventListener('input', () => {
    const query = filter.value.trim().toLowerCase();
    files.forEach((file) => {
      file.hidden = !`${file.textContent} ${file.title}`
        .toLowerCase()
        .includes(query);
    });
    form.querySelector('#no-matches').hidden = files.some(
      (file) => !file.hidden,
    );
  });

  const copy = form.querySelector('#copy-tag');
  const tag = form.querySelector('#embed-tag code');
  let reset;
  copy.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(tag.textContent);
      copy.querySelector('span').textContent = locale('editor.copied');
      clearTimeout(reset);
      reset = setTimeout(() => {
        copy.querySelector('span').textContent = locale('editor.copy');
      }, 1600);
    } catch {
      show(true);
      tag.scrollIntoView({ block: 'nearest' });
      window.getSelection().selectAllChildren(tag);
      form.querySelector('#save-error').textContent =
        locale('editor.copy_failed');
      form.querySelector('#save-error').hidden = false;
    }
  });
}

export function setupPages(form, input) {
  setupSidebar(form);
  const title = form.querySelector('#page_title');
  const slug = form.querySelector('#page_slug_suffix');
  const description = form.querySelector('#page_description');
  const save = form.querySelector('#save-page');
  const status = form.querySelector('#save-status');
  const error = form.querySelector('#save-error');
  const current = form.querySelector('[aria-current="page"]');
  const tag = form.querySelector('#embed-tag');
  let creating = tag.hidden;
  let saving = false;
  let manualSlug = !creating || !!slug.value;
  const fields = { title, slug_suffix: slug, description, body_html: input };
  function snapshot() {
    return Object.fromEntries(
      Object.entries(fields).map(([key, field]) => [key, field.value]),
    );
  }
  let saved = form.dataset.invalid === 'true' ? null : snapshot();

  function changed() {
    return (
      !saved ||
      Object.keys(fields).some((key) => fields[key].value !== saved[key])
    );
  }

  function update() {
    const dirty = changed();
    const label = title.value.trim() || locale('editor.untitled');
    current.querySelector('span').textContent = label;
    form.querySelector('.filename span').textContent =
      `${slug.value || 'index'}.html`;
    form.querySelector('#slug-prefix strong').textContent = slug.value;
    form.dataset.dirty = dirty;
    save.disabled = saving || (!dirty && !creating);
    status.textContent = saving
      ? locale('editor.saving')
      : dirty
        ? locale('editor.unsaved')
        : creating
          ? ''
          : locale('editor.saved');
    form.querySelector('#copy-tag').disabled =
      creating || saving || slug.value !== saved?.slug_suffix;
  }

  title.addEventListener('input', () => {
    if (manualSlug) return;
    slug.value = title.value
      .normalize('NFKD')
      .replace(/[\u0300-\u036f]/g, '')
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-|-$/g, '');
  });
  slug.addEventListener('input', () => {
    manualSlug = true;
  });
  Object.values(fields).forEach((field) =>
    field.addEventListener('input', update),
  );
  window.addEventListener('beforeunload', (event) => {
    if (!changed() && !saving) return;
    event.preventDefault();
    event.returnValue = '';
  });
  document.addEventListener('keydown', (event) => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 's') {
      event.preventDefault();
      if (!save.disabled) form.requestSubmit();
    }
  });
  // Keep saves explicit. Edits remain local until the author submits the form.
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (save.disabled) return;
    const submitted = snapshot();
    saving = true;
    error.hidden = true;
    update();
    try {
      const response = await fetch(form.action, {
        method: creating ? 'POST' : 'PATCH',
        credentials: 'same-origin',
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'X-CSRF-Token':
            document.querySelector('meta[name="csrf-token"]')?.content || '',
        },
        body: JSON.stringify({
          page: {
            ...submitted,
            template: form.elements['page[template]'].value,
          },
        }),
      });
      const result = await response.json();
      if (!response.ok || !result?.update_path) {
        error.textContent =
          result?.errors?.join(' ') ||
          result?.error ||
          locale('editor.save_failed');
        error.hidden = false;
        return;
      }

      // A slow save must not mark subsequent edits as saved or overwrite them.
      saved = { ...submitted };
      ['title', 'slug_suffix', 'description'].forEach((key) => {
        if (fields[key].value === submitted[key])
          fields[key].value = result[key];
        saved[key] = result[key];
      });
      form.querySelector('#clear-starter').hidden = true;
      creating = false;
      manualSlug = true;
      form.action = result.update_path;
      current.href = result.edit_path;
      current.title = result.embed_url;
      tag.querySelector('code').textContent = `{% embed ${result.embed_url} %}`;
      tag.hidden = false;
      document.title = `${result.title} · ${locale('editor.heading')}`;
      history.replaceState(null, '', result.edit_path);
    } catch {
      error.textContent = locale('editor.save_failed');
      error.hidden = false;
    } finally {
      saving = false;
      update();
    }
  });
  update();
}
