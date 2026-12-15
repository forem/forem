import { Application } from '@hotwired/stimulus';
import { fireEvent, waitFor } from '@testing-library/dom';
import AdminSurveysController from '../../controllers/admin_surveys_controller';

describe('Survey launch', () => {
  let app;

  afterEach(() => {
    app.stop();
    document.body.innerHTML = '';
  });

  it('confirms the current distribution, including a target with a zero rate', async () => {
    document.body.innerHTML = `
      <form data-controller="admin-surveys" data-action="input->admin-surveys#updateEmailSummary submit->admin-surveys#normalizeCounts">
        <p data-admin-surveys-target="emailSummary" data-off="Off"
           data-rate="Rate __count__" data-auto="Automatic"></p>
        <input type="number" min="0" max="2147483647" name="survey[daily_email_distributions]" value="0">
        <input type="number" min="0" max="2147483647" name="survey[target_response_count]" value="100">
        <input type="datetime-local" name="survey[target_completion_date]">
        <button disabled data-admin-surveys-target="launch" data-message="Launch?"></button>
      </form>`;
    app = Application.start();
    app.register('admin-surveys', AdminSurveysController);
    const button = document.querySelector('button');
    const summary = document.querySelector('p');
    const [rate, target, deadline] = document.querySelectorAll('input');
    await waitFor(() => expect(button.disabled).toBe(false));
    expect(summary.textContent).toBe('Off');

    fireEvent.input(deadline, { target: { value: '2030-01-01T12:00' } });
    expect(summary.textContent).toBe('Automatic');
    expect(button.dataset.confirm).toBe('Launch?\n\nAutomatic');

    fireEvent.input(rate, { target: { value: '200' } });
    expect(summary.textContent).toBe('Rate 200');
    expect(button.dataset.confirm).toBe('Launch?\n\nRate 200');

    fireEvent.input(rate, { target: { value: '1000e-3' } });
    expect(button.dataset.confirm).toBe('Launch?\n\nRate 1');
    fireEvent.submit(button.form);
    expect(new FormData(button.form).get(rate.name)).toBe('1');

    for (const field of [rate, target]) {
      fireEvent.input(field, { target: { value: '1e0' } });
      expect(field.value).toBe('1e0');
      fireEvent.input(field, { target: { value: field.value + '3' } });
    }
    fireEvent.submit(button.form);
    expect(new FormData(button.form).get(rate.name)).toBe('1000');
    expect(new FormData(button.form).get(target.name)).toBe('1000');

    fireEvent.input(rate, { target: { value: '1e16' } });
    expect(button.disabled).toBe(true);
    expect(button.form.checkValidity()).toBe(false);
    fireEvent.input(rate, { target: { value: '100' } });
    expect(button.disabled).toBe(false);
  });
});
