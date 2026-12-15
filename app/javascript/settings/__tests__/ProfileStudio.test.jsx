import { h } from 'preact';
import { fireEvent, render, within } from '@testing-library/preact';
import { ProfileStudio } from '../ProfileStudio';

const props = {
  labels: {
    scrapbook: 'Scrapbook',
    terminal: 'Terminal',
    theme: 'Theme',
    first: 'My firsts',
    article: 'Featured post',
    lid: 'Laptop lid',
    preview: 'Preview',
    up: 'Move up',
    down: 'Move down',
    code: 'Code',
    story: 'Story',
    reset: 'Undo',
    missing: 'Missing selection',
  },
  limit: 1,
  sections: ['lid', 'first', 'article'],
  decorations: ['code'],
  badges: [['badge-9', 'First post', '/badge.png']],
  themes: ['scrapbook', 'terminal'],
  articles: [[42, 'My robot']],
  draft: {
    theme: 'scrapbook',
    sections: ['lid', 'first', 'article'],
    stickers: ['code'],
    story: 'A new build',
    article_id: 42,
  },
};

function setup(draft = props.draft) {
  const ui = render(
    <form>
      <ProfileStudio {...props} draft={draft} />
    </form>,
  );
  const form = () => new FormData(ui.container.querySelector('form'));
  const preview = within(ui.getByRole('region', { name: 'Preview' }));
  const click = (name) => fireEvent.click(ui.getByRole('button', { name }));
  return { ...ui, preview, click, form };
}

describe('Profile studio', () => {
  it('opens a complete suggestion and changes its style without changing the writing', () => {
    const { container, getByText, getByRole, queryByRole } = render(
      <form>
        <ProfileStudio
          {...props}
          fresh
          community="DEV"
          username="jo"
          covers={['city', 'hills']}
          labels={{
            ...props.labels,
            shuffle: 'Surprise me',
            pass: 'Member pass',
          }}
          starter={{
            ...props.draft,
            cover: 'city',
            intro: 'Building a synthesizer',
            milestone: 'Joined DEV',
            story: 'April 17, 2026',
          }}
        />
      </form>,
    );
    expect(queryByRole('textbox')).toBeNull();
    expect(getByText('Member pass')).toBeTruthy();
    fireEvent.click(getByRole('button', { name: /Surprise me/ }));
    const form = new FormData(container.querySelector('form'));
    expect(form.get('profile_draft[theme]')).toBe('terminal');
    expect(form.get('profile_draft[cover]')).toBe('hills');
    expect(form.get('profile_draft[intro]')).toBe('Building a synthesizer');
    expect(form.get('profile_draft[article_id]')).toBe('42');
    expect(getByText('April 17, 2026')).toBeTruthy();
  });

  it('shows the earned badge description only when its sticker is selected', () => {
    const { getByRole, queryByText } = render(
      <ProfileStudio
        {...props}
        badges={[
          ['badge-9', 'First post', '/badge.png', 'Published a tutorial.'],
        ]}
        draft={{ ...props.draft, stickers: ['badge-9'] }}
      />,
    );
    const sticker = getByRole('button', { name: 'Laptop lid: First post' });
    expect(queryByText(/Published a tutorial/)).toBeNull();
    fireEvent.click(sticker);
    expect(queryByText(/Published a tutorial/)).toBeTruthy();
    fireEvent.click(sticker);
    expect(queryByText(/Published a tutorial/)).toBeNull();
  });

  it('keeps the scrollable preview in the keyboard tab order', () => {
    const { getByRole } = setup();
    expect(getByRole('region', { name: 'Preview' }).tabIndex).toBe(0);
  });

  it('submits the visible section order and keeps hidden content editable', () => {
    const { click, form, preview, getByRole } = setup();
    click('Move up: Featured post');
    expect(form().getAll('profile_draft[sections][]')).toEqual([
      '',
      'lid',
      'article',
      'first',
    ]);
    const checkbox = getByRole('checkbox', { name: 'My firsts' });
    fireEvent.click(checkbox);
    expect(preview.queryByText('A new build')).toBeNull();
    expect(form().get('profile_draft[story]')).toBe('A new build');
    fireEvent.click(checkbox);
    expect(preview.getByText('A new build')).toBeTruthy();
  });

  it('edits the live preview and restores the saved draft', () => {
    const { getByRole, form, preview, click } = setup();
    fireEvent.click(getByRole('radio', { name: 'Terminal' }));
    fireEvent.input(getByRole('textbox', { name: 'Story' }), {
      target: { value: 'First demo' },
    });
    expect(preview.getByText('First demo')).toBeTruthy();
    expect(form().get('profile_draft[theme]')).toBe('terminal');
    expect(getByRole('button', { name: 'First post' }).disabled).toBe(true);
    click('Code');
    click('First post');
    expect(form().getAll('profile_draft[stickers][]')).toEqual(['', 'badge-9']);
    click('Undo');
    expect(form().get('profile_draft[theme]')).toBe('scrapbook');
    expect(form().getAll('profile_draft[stickers][]')).toEqual(['', 'code']);
    expect(preview.getByText('A new build')).toBeTruthy();
  });

  it('drops an unavailable article and badge with a warning', () => {
    const { getByRole, form, preview } = setup({
      ...props.draft,
      article_id: 77,
      stickers: ['badge-55'],
    });
    expect(getByRole('status').textContent).toBe('Missing selection');
    expect(form().get('profile_draft[article_id]')).toBe('');
    expect(form().getAll('profile_draft[stickers][]')).toEqual(['']);
    expect(preview.queryByText('My robot')).toBeNull();
  });
});
