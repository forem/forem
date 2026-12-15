import { h } from 'preact';
import { useRef, useState } from 'preact/hooks';

const designs = {
  flower: (
    <g fill="#fffdf1">
      {[0, 60, 120, 180, 240, 300].map((angle) => (
        <ellipse
          key={angle}
          cx="50"
          cy="25"
          rx="15"
          ry="19"
          transform={`rotate(${angle} 50 50)`}
        />
      ))}
      <circle fill="#ffcf3d" cx="50" cy="50" r="23" />
      <path d="M42 42v6m16-6v6M41 56q9 11 18 0" fill="none" />
    </g>
  ),
  planet: (
    <g transform="rotate(-28 50 50)">
      <circle cx="50" cy="50" r="35" fill="#aea3ff" />
      <path d="M22 35q15 10 56 0M27 72q20-6 46 0" fill="none" />
      <path d="M16 43Q-27 64 50 64T84 43L85 50Q50 59 15 50Z" fill="#ffcc5f" />
    </g>
  ),
  code: (
    <g>
      <rect x="5" y="17" width="90" height="66" rx="22" fill="#9ee6a5" />
      <path
        d="M34 36 19 50l15 14m32-28 15 14-15 14M57 30 43 70"
        fill="none"
        strokeWidth="7"
      />
    </g>
  ),
  lightning: <path d="M52 7H84L60 40H84L26 94 40 57H15Z" fill="#ffcb3f" />,
};

function Sticker({ id, title, image }) {
  if (designs[id]) {
    return (
      <svg
        viewBox="0 0 100 100"
        role="img"
        aria-label={title}
        stroke="#232035"
        strokeWidth="4"
        strokeLinecap="round"
        strokeLinejoin="round"
      >
        {designs[id]}
      </svg>
    );
  }
  return image ? <img src={image} alt={title} /> : <span>{title}</span>;
}

function ArrayFields({ name, values }) {
  return ['', ...values].map((value) => (
    <input
      type="hidden"
      key={value}
      name={`profile_draft[${name}][]`}
      value={value}
    />
  ));
}

function Preview({
  name,
  username,
  avatar,
  summary,
  labels,
  theme,
  sections,
  stickers,
  milestone,
  story,
  post,
}) {
  const blocks = {
    lid: stickers.length > 0 && (
      <div className="studio-lid">
        {stickers.map((sticker) => (
          <div key={sticker.id} title={sticker.title}>
            <Sticker {...sticker} />
          </div>
        ))}
      </div>
    ),
    first: (milestone || story) && (
      <div className="studio-note">
        {milestone && <h4>{milestone}</h4>}
        <p>{story}</p>
      </div>
    ),
    article: post && <h4>{post[1]}</h4>,
  };
  return (
    <div className={`studio-preview studio-${theme}`}>
      <div className="studio-byline">
        {avatar && <img src={avatar} alt="" />}
        <div>
          <h2>{name}</h2>
          <span>@{username}</span>
        </div>
      </div>
      {summary && <p>{summary}</p>}
      {sections.map(
        (key) =>
          blocks[key] && (
            <section key={key}>
              <h3>{labels[key]}</h3>
              {blocks[key]}
            </section>
          ),
      )}
    </div>
  );
}

export function ProfileStudio({
  draft,
  labels,
  themes,
  decorations,
  badges,
  articles,
  sections,
  limit,
  ...profile
}) {
  const choices = [
    ...decorations.map((id) => ({ id, title: labels[id] })),
    ...badges.map(([id, title, image]) => ({ id, title, image })),
  ];
  const available = [...new Set(draft.stickers)]
    .filter((id) => choices.some((item) => item.id === id))
    .slice(0, limit);
  const selected = articles.find(([id]) => id === draft.article_id);
  const initial = {
    ...draft,
    article_id: selected ? String(selected[0]) : '',
    theme: themes.includes(draft.theme) ? draft.theme : themes[0],
    stickers: available,
    sections: [...new Set(draft.sections)].filter((key) =>
      sections.includes(key),
    ),
  };
  const [page, setPage] = useState(initial);
  const controls = useRef();
  const preview = useRef();
  const jump = (ref) => {
    ref.current.focus({ preventScroll: true });
    ref.current.scrollIntoView({ block: 'start' });
  };
  const update = (change) => setPage({ ...page, ...change });
  const toggle = (values, key) =>
    values.includes(key) ? values.filter((v) => v !== key) : [...values, key];
  const ordered = [
    ...page.sections,
    ...sections.filter((key) => !page.sections.includes(key)),
  ];
  const move = (index, delta) => {
    const next = [...page.sections];
    next.splice(index + delta, 0, ...next.splice(index, 1));
    update({ sections: next });
  };
  const stickerButton = (item) => {
    const active = page.stickers.includes(item.id);
    return (
      <button
        type="button"
        key={item.id}
        aria-label={item.title}
        title={item.title}
        aria-pressed={active}
        disabled={!active && page.stickers.length >= limit}
        onClick={() => update({ stickers: toggle(page.stickers, item.id) })}
      >
        <Sticker {...item} />
      </button>
    );
  };
  return (
    <div className="studio-layout">
      <div className="studio-controls" ref={controls} tabIndex={-1}>
        {(available.length !== draft.stickers.length ||
          (draft.article_id && !selected)) && (
          <p role="status">{labels.missing}</p>
        )}
        <fieldset>
          <legend>{labels.theme}</legend>
          <div className="studio-themes">
            {themes.map((theme) => (
              <label key={theme}>
                <input
                  type="radio"
                  name="profile_draft[theme]"
                  value={theme}
                  checked={theme === page.theme}
                  onChange={() => update({ theme })}
                />
                <span className={`studio-${theme}`}>{labels[theme]}</span>
              </label>
            ))}
          </div>
        </fieldset>
        <fieldset>
          <legend>{labels.content}</legend>
          <ArrayFields name="sections" values={page.sections} />
          {ordered.map((key, index) => (
            <div key={key} className="studio-row">
              <label>
                <input
                  type="checkbox"
                  checked={page.sections.includes(key)}
                  onChange={() =>
                    update({ sections: toggle(page.sections, key) })
                  }
                />
                {labels[key]}
              </label>
              <button
                type="button"
                aria-label={`${labels.up}: ${labels[key]}`}
                disabled={!index || index >= page.sections.length}
                onClick={() => move(index, -1)}
              >
                ↑
              </button>
              <button
                type="button"
                aria-label={`${labels.down}: ${labels[key]}`}
                disabled={index >= page.sections.length - 1}
                onClick={() => move(index, 1)}
              >
                ↓
              </button>
            </div>
          ))}
        </fieldset>
        <ArrayFields name="stickers" values={page.stickers} />
        {page.sections.includes('lid') && (
          <fieldset>
            <legend>
              {labels.decorations} ({page.stickers.length}/{limit})
            </legend>
            <p>{labels.arrange}</p>
            <div className="studio-stickers">
              {choices.slice(0, decorations.length).map(stickerButton)}
            </div>
            {badges.length > 0 && (
              <div>
                <h2>{labels.earned}</h2>
                <div className="studio-stickers">
                  {choices.slice(decorations.length).map(stickerButton)}
                </div>
              </div>
            )}
          </fieldset>
        )}
        <fieldset hidden={!page.sections.includes('first')}>
          <legend>{labels.first}</legend>
          <label>
            {labels.milestone}
            <input
              type="text"
              name="profile_draft[milestone]"
              maxLength={80}
              placeholder={labels.example}
              value={page.milestone || ''}
              onInput={(e) => update({ milestone: e.target.value })}
            />
          </label>
          <label>
            {labels.story}
            <textarea
              name="profile_draft[story]"
              maxLength={280}
              rows={3}
              value={page.story || ''}
              onInput={(e) => update({ story: e.target.value })}
            />
          </label>
        </fieldset>
        <fieldset hidden={!page.sections.includes('article')}>
          <legend>{labels.article}</legend>
          <label>
            {labels.articles}
            <select
              name="profile_draft[article_id]"
              value={page.article_id}
              onChange={(e) => update({ article_id: e.target.value })}
            >
              <option value="">
                {articles.length ? labels.choose : labels.empty}
              </option>
              {articles.map(([id, title]) => (
                <option key={id} value={id}>
                  {title}
                </option>
              ))}
            </select>
          </label>
        </fieldset>
        <div className="studio-actions">
          <button type="button" onClick={() => setPage(initial)}>
            {labels.reset}
          </button>
          <button
            className="studio-jump"
            type="button"
            onClick={() => jump(preview)}
          >
            {labels.preview} ↓
          </button>
          <button type="submit" className="crayons-btn">
            {labels.save}
          </button>
        </div>
      </div>
      <section
        className="studio-canvas"
        aria-label={labels.preview}
        ref={preview}
        tabIndex={0}
      >
        <div className="studio-row">
          {labels.preview}
          <button
            className="studio-jump"
            type="button"
            onClick={() => jump(controls)}
          >
            {labels.content} ↑
          </button>
        </div>
        <Preview
          {...profile}
          {...page}
          labels={labels}
          post={articles.find(([id]) => String(id) === page.article_id)}
          stickers={page.stickers.map((id) =>
            choices.find((item) => item.id === id),
          )}
        />
      </section>
    </div>
  );
}
