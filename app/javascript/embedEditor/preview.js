import { createEmbedPreview } from '../utilities/embedEditorPreview';
import { locale } from '../utilities/locale';

function setupSplitter(splitter, source, pane) {
  function resize(share) {
    const value = Math.max(35, Math.min(65, Math.round(share)));
    splitter.parentElement.style.setProperty('--source-share', value);
    splitter.setAttribute('aria-valuenow', value);
  }
  splitter.addEventListener('pointerdown', (event) => {
    splitter.setPointerCapture(event.pointerId);
  });
  splitter.addEventListener('pointermove', (event) => {
    if (!splitter.hasPointerCapture(event.pointerId)) return;
    const left = source.getBoundingClientRect().left;
    resize(
      (100 * (event.clientX - left)) / (source.offsetWidth + pane.offsetWidth),
    );
  });
  splitter.addEventListener('dblclick', () => resize(50));
  splitter.addEventListener('keydown', (event) => {
    const value = Number(splitter.getAttribute('aria-valuenow'));
    if (event.key === 'ArrowLeft') resize(value - 5);
    if (event.key === 'ArrowRight') resize(value + 5);
  });
}

export function setupPreview(form, input) {
  const preview = createEmbedPreview(form);
  const pane = form.querySelector('.preview');
  const source = form.querySelector('.source');
  const tabs = form.querySelectorAll('[data-embed-tab]');
  const live = form.querySelector('#live');
  const status = form.querySelector('#preview-status');
  const width = form.querySelector('#width');
  const viewport = pane.querySelector('.ltag__page-viewport');
  const splitter = form.querySelector('#splitter');
  setupSplitter(splitter, source, pane);
  let timer;
  let revision = 0;
  let stale = true;

  function cancel() {
    revision++;
    clearTimeout(timer);
    preview.cancel();
    status.textContent = stale ? locale('editor.stale') : '';
  }

  async function refresh() {
    cancel();
    const current = revision;
    status.textContent = locale('editor.updating');
    await preview.load();
    if (current === revision) {
      stale = !pane.querySelector('[data-embed-preview-error]').hidden;
      status.textContent = '';
    }
  }

  function show(mode) {
    splitter.hidden = mode !== 'split';
    source.hidden = mode === 'preview';
    pane.hidden = mode === 'edit';
    tabs.forEach((tab) => {
      tab.setAttribute('aria-pressed', tab.dataset.embedTab === mode);
    });
    if (pane.hidden) cancel();
    else if (stale) refresh();
  }

  tabs.forEach((tab) => {
    tab.addEventListener('click', () => show(tab.dataset.embedTab));
  });
  input.addEventListener('invalid', () => show('edit'));
  input.addEventListener('input', () => {
    stale = true;
    cancel();
    if (!pane.hidden && live.checked) timer = setTimeout(refresh, 650);
  });
  live.addEventListener('change', () => {
    if (live.checked && stale) refresh();
    else if (!live.checked) cancel();
  });
  form.querySelector('#refresh').addEventListener('click', refresh);
  const frame = viewport.querySelector('iframe');
  const dimensions = form.querySelector('#dimensions');
  function fitPreview() {
    const available = viewport.clientWidth;
    if (!available) return;
    const target = Number(width.value) || available;
    const scale = Math.min(1, available / target);
    const height = Math.round(viewport.clientHeight / scale);
    frame.style.width = `${target}px`;
    frame.style.height = `${height}px`;
    frame.style.transformOrigin = 'top center';
    frame.style.transform = `scale(${scale})`;
    frame.style.marginLeft = `${(available - target) / 2}px`;
    dimensions.textContent =
      `${target} × ${height}` +
      (scale < 1 ? ` · ${Math.round(scale * 100)}%` : '');
  }
  width.addEventListener('change', fitPreview);
  const observer = new ResizeObserver(fitPreview);
  observer.observe(viewport);
  show(matchMedia('(max-width: 760px)').matches ? 'edit' : 'split');
}
