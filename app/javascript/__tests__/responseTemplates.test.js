import {
  buildHTML,
  populateTemplates,
} from '../responseTemplates/responseTemplates';

describe('buildHTML', () => {
  it('escapes HTML characters in personal_comment templates while preserving insertable text', () => {
    const html = buildHTML(
      [
        {
          id: 1,
          title: 'Use <code>& "quotes"</code>',
          content: "Snippet with <tag attr=\"a\" 'b'> & text",
        },
      ],
      'personal_comment',
    );

    const container = document.createElement('div');
    container.innerHTML = html;

    expect(container.querySelector('code')).toBeNull();
    expect(container.querySelector('tag')).toBeNull();
    expect(container.querySelector('h4').textContent).toBe(
      'Use <code>& "quotes"</code>',
    );
    expect(container.querySelector('p').textContent).toBe(
      "Snippet with <tag attr=\"a\" 'b'> & text",
    );
    expect(container.querySelector('.insert-template-button').dataset.content).toBe(
      "Snippet with <tag attr=\"a\" 'b'> & text",
    );
  });

  it('escapes HTML characters in mod_comment templates while preserving insertable text', () => {
    const html = buildHTML(
      [
        {
          id: 42,
          title: '<b>Notice</b> & reminder',
          content: 'Please avoid <img src="x"> & review guidelines',
        },
      ],
      'mod_comment',
    );

    const container = document.createElement('div');
    container.innerHTML = html;

    expect(container.querySelector('b')).toBeNull();
    expect(container.querySelector('img')).toBeNull();
    expect(container.querySelector('h4').textContent).toBe(
      '<b>Notice</b> & reminder',
    );
    expect(container.querySelector('p').textContent).toBe(
      'Please avoid <img src="x"> & review guidelines',
    );
    expect(
      container.querySelector('.moderator-submit-button').dataset
        .responseTemplateId,
    ).toBe('42');
    expect(container.querySelector('.insert-template-button').dataset.content).toBe(
      'Please avoid <img src="x"> & review guidelines',
    );
  });

  it('returns the empty state markup when personal_comment list is empty', () => {
    const html = buildHTML([], 'personal_comment');

    expect(html).toContain('mod-response-wrapper-empty');
  });
});

describe('response template category selection', () => {
  const originalFetch = global.fetch;

  const mountForm = (id) => {
    const form = document.createElement('form');
    form.id = id;
    form.innerHTML = `
      <textarea class="comment-textarea"></textarea>
      <div class="response-templates-container">
        <header>
          <button type="button" class="personal-template-button active" data-target-type="personal">Personal</button>
          <button type="button" class="moderator-template-button hidden" data-target-type="moderator">Trusted User</button>
        </header>
        <div class="personal-responses-container"></div>
        <div class="moderator-responses-container hidden"></div>
      </div>
    `;
    document.body.appendChild(form);
    return form;
  };

  beforeEach(() => {
    document.body.innerHTML = '<div id="response-templates-data"></div>';
    global.fetch = jest.fn().mockResolvedValue({
      json: () =>
        Promise.resolve({
          personal_comment: [{ id: 1, title: 'Personal', content: 'Hello' }],
          mod_comment: [{ id: 2, title: 'Trusted', content: 'Reminder' }],
        }),
    });
  });

  afterEach(() => {
    global.fetch = originalFetch;
    document.body.innerHTML = '';
  });

  it.each(['fetched', 'cached'])(
    'keeps the selected category active for %s templates',
    async (source) => {
      let form = mountForm('first-comment');
      populateTemplates(form, jest.fn());
      await new Promise((resolve) => setTimeout(resolve, 0));

      if (source === 'cached') {
        form = mountForm('second-comment');
        populateTemplates(form, jest.fn());
      }

      const personalButton = form.querySelector('.personal-template-button');
      const moderatorButton = form.querySelector('.moderator-template-button');
      const personal = form.querySelector('.personal-responses-container');
      const moderator = form.querySelector('.moderator-responses-container');

      const expectSelected = (category) => {
        expect(personalButton.classList.contains('active')).toBe(
          category === 'personal',
        );
        expect(moderatorButton.classList.contains('active')).toBe(
          category === 'moderator',
        );
        expect(personal.classList.contains('hidden')).toBe(
          category !== 'personal',
        );
        expect(moderator.classList.contains('hidden')).toBe(
          category !== 'moderator',
        );
      };

      expectSelected('personal');
      personalButton.click();
      expectSelected('personal');
      moderatorButton.click();
      expectSelected('moderator');
      moderatorButton.click();
      expectSelected('moderator');
      personalButton.click();
      expectSelected('personal');
    },
  );
});
