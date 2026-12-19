import { Controller } from '@hotwired/stimulus';

export default class EventTimeController extends Controller {
  static targets = ['source', 'local'];

  connect() {
    this.update();
  }

  update() {
    const source = this.sourceTarget;
    // The event editor accepts UTC in a datetime-local input with no offset.
    const time = new Date(source.dateTime || `${source.value}Z`);
    if (Number.isNaN(time.getTime())) {
      this.localTarget.textContent = '';
      return;
    }

    const locale = this.element.lang || undefined;
    const local = time.toLocaleString(locale, {
      month: 'short',
      day: 'numeric',
      year: 'numeric',
      hour: 'numeric',
      minute: '2-digit',
      timeZoneName: 'short',
    });
    const hours = (time - Date.now()) / 3600000;
    const relative = new Intl.RelativeTimeFormat(locale, {
      numeric: 'auto',
      style: 'short',
    });
    const duration =
      Math.abs(hours) < 24
        ? relative.format(Math.round(hours * 10) / 10, 'hour')
        : relative.format(Math.round(hours / 24), 'day');
    this.localTarget.textContent = `${local} · ${duration}`;
  }
}
