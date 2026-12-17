import {
  orderedRange,
  calendarPath,
  dayFromElement,
  initCalendarDragSelect,
} from '../rangeSelect';

describe('orderedRange', () => {
  it('returns the two dates in ascending order', () => {
    expect(orderedRange('2026-03-12', '2026-03-05')).toEqual([
      '2026-03-05',
      '2026-03-12',
    ]);
  });

  it('keeps an already-ordered pair', () => {
    expect(orderedRange('2026-03-05', '2026-03-12')).toEqual([
      '2026-03-05',
      '2026-03-12',
    ]);
  });
});

describe('calendarPath', () => {
  it('builds a calendar URL with start and end', () => {
    expect(calendarPath('2026-03-05', '2026-03-12', '')).toBe(
      '/calendar?start=2026-03-05&end=2026-03-12',
    );
  });

  it('includes type_of when present', () => {
    expect(calendarPath('2026-03-05', '2026-03-12', 'live_stream')).toBe(
      '/calendar?start=2026-03-05&end=2026-03-12&type_of=live_stream',
    );
  });
});

describe('dayFromElement', () => {
  let grid;

  beforeEach(() => {
    document.body.innerHTML = `
      <div data-calendar-grid>
        <a data-calendar-day="2026-03-05"><span>5</span></a>
      </div>
      <a data-calendar-day="2026-04-01">outside</a>
    `;
    grid = document.querySelector('[data-calendar-grid]');
  });

  it('returns the day for an element inside a grid day cell', () => {
    const inner = grid.querySelector('span');
    expect(dayFromElement(inner, grid)).toBe('2026-03-05');
  });

  it('returns null for a null element', () => {
    expect(dayFromElement(null, grid)).toBeNull();
  });

  it('returns null for a day cell outside the grid', () => {
    const outside = document.querySelector('[data-calendar-day="2026-04-01"]');
    expect(dayFromElement(outside, grid)).toBeNull();
  });
});

describe('initCalendarDragSelect', () => {
  let grid;
  let first;
  let last;

  function press({ pointerType = 'mouse', ...options } = {}) {
    const event = new MouseEvent('pointerdown', {
      bubbles: true,
      cancelable: true,
      ...options,
    });
    Object.assign(event, { pointerType, isPrimary: true, pointerId: 5 });
    last.dispatchEvent(event);
    return event;
  }

  beforeEach(() => {
    document.body.innerHTML = `
      <div data-calendar-grid data-selected-label="Selected" data-has-events-label="Has events">
        <a data-calendar-day="2026-03-05" class="calendar__day--today calendar__day--has-event">5</a>
        <a data-calendar-day="2026-03-06" class="calendar__day--selected">6</a>
      </div>`;
    grid = document.querySelector('[data-calendar-grid]');
    [first, last] = grid.children;
    grid.setPointerCapture = jest.fn();
    initCalendarDragSelect(grid);
  });

  it('labels dates and announces their states without changing the day number', () => {
    expect(first.getAttribute('aria-current')).toBe('date');
    expect(first.getAttribute('aria-label')).toMatch(
      /March 5, 2026, Has events/,
    );
    expect(last.getAttribute('aria-label')).toMatch(/March 6, 2026, Selected/);
    expect(last.textContent).toBe('6');
  });

  it('captures drags only once and clears the preview if capture is lost', () => {
    initCalendarDragSelect(grid);
    expect(press().defaultPrevented).toBe(true);
    expect(grid.setPointerCapture).toHaveBeenCalledTimes(1);
    expect(grid.setPointerCapture).toHaveBeenCalledWith(5);
    expect(last.classList.contains('calendar__day--in-range')).toBe(true);
    grid.dispatchEvent(new Event('lostpointercapture'));
    expect(last.classList.contains('calendar__day--in-range')).toBe(false);
    expect(last.classList.contains('calendar__day--selected')).toBe(true);
  });

  it.each([
    { pointerType: 'touch' },
    { button: 1 },
    { metaKey: true },
    { ctrlKey: true },
  ])('preserves native link behavior for %o', (options) => {
    expect(press(options).defaultPrevented).toBe(false);
    expect(grid.setPointerCapture).not.toHaveBeenCalled();
  });
});
