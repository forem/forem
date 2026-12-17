import {
  mountDashboard as mountPage,
  listenUntilAbort,
} from '../dashboard/mount';

mountPage('#user-profile-form', (form, signal) => {
  function count(field) {
    const id = field.dataset.characterSpanId;
    const counter = id && document.getElementById(id);
    if (counter) counter.textContent = [...field.value].length;
  }

  form.querySelectorAll('[data-character-span-id]').forEach(count);
  listenUntilAbort(signal, form, 'input', (event) => count(event.target));

  const input = form.querySelector('[id="user[profile_image]"]');
  const preview = form.querySelector('#user-profile-image-preview');
  if (!input || !preview) return;
  const reader = new FileReader();
  listenUntilAbort(signal, reader, 'load', () => {
    preview.src = reader.result;
  });
  listenUntilAbort(signal, input, 'change', () => {
    reader.abort();
    if (input.files[0]) reader.readAsDataURL(input.files[0]);
  });
});
