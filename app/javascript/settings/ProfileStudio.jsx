import { h } from 'preact';
import { useRef, useState } from 'preact/hooks';
import { ProfileCover } from './ProfileCover';

const designs = {
  duck: (
    <g>
      <path
        fill="#ffd849"
        d="M19 46a23 23 0 1 1 38-1q23 9 32-3C98 76 73 89 49 89Q4 87 19 46Z"
      />
      <path fill="#ff8b4a" d="M23 37 5 41q7 16 24 6Z" />
      <circle cx="32" cy="29" r="3" />
      <path d="M39 55q12 10 34 2-12 29-34 9" fill="#ffb639" />
    </g>
  ),
  disk: (
    <g>
      <path fill="#fd9ac8" d="M10 11h65l15 14v64H10Z" />
      <path fill="#fffafa" d="M25 89V55h50v34Z" />
      <path fill="#b6e0ff" d="M26 11h42v29H26Z" />
      <path d="M56 21v9M35 68h28m-28 9h16" />
    </g>
  ),
  sprout: (
    <g>
      <path d="M50 64V42" strokeWidth="5" />
      <path
        fill="#9dea73"
        d="M50 46Q4 50 9 14q35-5 41 32Zm0-6Q54 5 92 9q3 35-42 31Z"
      />
      <path fill="#ff9367" d="M22 57h56L68 92H32Z" />
      <path d="M17 55h66v10H17Z" fill="#ffbf82" />
      <path d="M41 74v3m18-3v3m-12 3q3 4 6 0" fill="none" />
    </g>
  ),
  mug: (
    <g>
      <path d="M31 27q-8-8 1-17m17 17q-8-8 1-17m16 17q-8-8 1-17" fill="none" />
      <path d="M68 45h12c20 0 18 27-8 27h-5" strokeWidth="9" fill="none" />
      <path fill="#a3e0ff" d="M9 39h63v29q0 21-30 21T9 68Z" />
      <path
        fill="#fb6582"
        d="M40 73Q19 60 31 54q6-2 9 4 4-6 10-4 11 7-10 19Z"
      />
    </g>
  ),
  cherry: (
    <g>
      <path d="M21 63Q47 44 53 15q4 28 24 43" fill="none" strokeWidth="6" />
      <path d="M52 16Q72 2 88 25 69 35 52 16Z" fill="#9be271" />
      <circle cx="24" cy="68" r="20" fill="#ff788d" />
      <circle cx="73" cy="66" r="21" fill="#f74959" />
      <path
        d="M14 66q0-7 8-8m39 9q0-8 7-10"
        fill="none"
        stroke="white"
        strokeWidth="6"
      />
    </g>
  ),
  ghost: (
    <g>
      <path
        d="M14 81V43a36 36 0 1172 0v38l-13-9-11 16-12-14-12 14-11-16z"
        fill="#fff"
      />
      <path d="M33 37v8m32-8v8m-22 5q6 7 12 0" fill="none" strokeWidth="6" />
      <path d="M24 53h9m32 0h9" stroke="#fe95ae" strokeWidth="7" />
    </g>
  ),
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

function WorkLink({ url, children }) {
  return /^(https?:\/\/|\/[^/])/i.test(url || '') ? (
    <a href={url} target="_blank" rel="noopener noreferrer">
      {children} <span aria-hidden="true">↗</span>
    </a>
  ) : (
    children
  );
}

function Laptop({ stickers, labels }) {
  const [selected, setSelected] = useState(null);
  const current = stickers.find((item) => item.id === selected);
  return (
    <div>
      <div className="studio-lid">
        {stickers.map((sticker) => (
          <button
            type="button"
            key={sticker.id}
            title={sticker.title}
            aria-label={`${labels.lid}: ${sticker.title}`}
            aria-pressed={sticker.id === selected}
            onClick={() =>
              setSelected(selected === sticker.id ? null : sticker.id)
            }
          >
            <Sticker {...sticker} />
          </button>
        ))}
      </div>
      <div className="studio-caption" aria-live="polite">
        {current && (
          <div>
            <strong>{current.title}</strong> ·{' '}
            {current.description ||
              (current.id.startsWith('badge-') ? labels.earned : labels.art)}
          </div>
        )}
      </div>
    </div>
  );
}

function MemberPass({ username, community, labels }) {
  const codes = Array.from(username || community, (c) => c.codePointAt(0));
  return (
    <div className="studio-pass">
      <div>
        <strong>{community}</strong> <span>{labels.pass}</span>
      </div>
      <div className="studio-bars" aria-hidden="true">
        {Array.from({ length: 52 }, (_, i) => (
          <span
            key={i}
            style={{ flex: 1 + ((codes[i % codes.length] >> (i % 5)) % 5) }}
          />
        ))}
      </div>
      <small>@{username}</small>
    </div>
  );
}

function Preview({
  name,
  username,
  avatar,
  summary,
  labels,
  theme,
  cover,
  intro,
  invitation,
  projects = [],
  about = [],
  starter,
  memberYear,
  community,
  articles,
  details,
  sections,
  stickers,
  milestone,
  story,
  post,
}) {
  const info = details[post?.[0]];
  const recent = articles
    .filter(([id]) => !sections.includes('article') || id !== post?.[0])
    .slice(0, 3);
  const blocks = {
    lid: stickers.length > 0 && <Laptop stickers={stickers} labels={labels} />,
    first: (milestone || story) && (
      <div className="studio-note">
        {milestone && <h4>{milestone}</h4>}
        <p>{story}</p>
        {starter &&
          milestone === starter.milestone &&
          story === starter.story && (
            <MemberPass
              username={username}
              community={community}
              labels={labels}
            />
          )}
      </div>
    ),
    article: post && (
      <div className="studio-lead">
        <h4>
          <WorkLink url={info?.path}>{post[1]}</WorkLink>
        </h4>
        {info?.description && <p>{info.description}</p>}
        {info && (
          <div className="studio-tags">
            {info.tags.map((tag) => (
              <span key={tag}>#{tag}</span>
            ))}
            {info.minutes > 0 && (
              <small>
                {info.minutes} {labels.min}
              </small>
            )}
          </div>
        )}
      </div>
    ),
    projects: projects.length > 0 && (
      <div>
        {projects.map((repo) => (
          <div className="studio-project" key={repo.url}>
            <h4>
              <WorkLink url={repo.url}>{repo.name}</WorkLink>
            </h4>
            {repo.description && <p>{repo.description}</p>}
            {repo.language && <span>{repo.language}</span>}
          </div>
        ))}
      </div>
    ),
    writing: recent.length > 0 && (
      <div>
        {recent.map(([id, title]) => (
          <div className="studio-story" key={id}>
            <WorkLink url={details[id]?.path}>{title}</WorkLink>
          </div>
        ))}
      </div>
    ),
    invite: invitation?.trim() && <p>{invitation}</p>,
    about: about.length > 0 && (
      <dl>
        {about.map(([label, value]) => (
          <div key={label}>
            <dt>{label}</dt>
            <dd>{value}</dd>
          </div>
        ))}
      </dl>
    ),
  };
  const visible = sections.filter((key) => blocks[key]);
  return (
    <div className={`studio-preview studio-${theme}`}>
      <ProfileCover name={cover} username={username || ''} />
      <div className="studio-byline">
        {avatar ? (
          <img src={avatar} alt="" />
        ) : (
          <b className="studio-monogram">{name?.slice(0, 1)}</b>
        )}
        <div>
          <h2>{name}</h2>
          <span>@{username}</span>
        </div>
        {memberYear && (
          <span className="studio-year">
            {labels.member} {memberYear}
          </span>
        )}
      </div>
      {(intro ?? summary) && <p className="studio-intro">{intro ?? summary}</p>}
      <div className="studio-grid">
        {visible.map((key) => (
          <section className={`studio-block studio-block-${key}`} key={key}>
            <h3>{labels[key]}</h3>
            {blocks[key]}
          </section>
        ))}
      </div>
      <div className="studio-colophon">
        {community} <span>✳</span> @{username}
      </div>
    </div>
  );
}

export function ProfileStudio({
  draft,
  fresh,
  starter,
  covers = [],
  details = {},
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
    ...badges.map(([id, title, image, description]) => ({
      id,
      title,
      image,
      description,
    })),
  ];
  const source = fresh && starter ? starter : draft;
  const available = [...new Set(source.stickers)]
    .filter((id) => choices.some((item) => item.id === id))
    .slice(0, limit);
  const selected = articles.find(([id]) => id === source.article_id);
  const initial = {
    ...source,
    intro: source.intro ?? profile.summary?.slice(0, 200) ?? '',
    cover: covers.includes(source.cover) ? source.cover : covers[0],
    article_id: selected ? String(selected[0]) : '',
    theme: themes.includes(source.theme) ? source.theme : themes[0],
    stickers: available,
    sections: [...new Set(source.sections)].filter((key) =>
      sections.includes(key),
    ),
  };
  const [page, setPage] = useState(initial);
  const [full, setFull] = useState(
    () => Boolean(fresh) || window.matchMedia?.('(max-width: 760px)').matches,
  );
  const changed = Object.keys(initial).some(
    (key) => JSON.stringify(initial[key]) !== JSON.stringify(page[key]),
  );
  const controls = useRef();
  const preview = useRef();
  const jump = (ref) => {
    ref.current.focus({ preventScroll: true });
    ref.current.scrollIntoView({ block: 'start' });
  };
  const update = (change) => setPage({ ...page, ...change });
  const shuffle = () => {
    const next = (options, current) => {
      const others = options.filter((option) => option !== current);
      return others[Math.floor(Math.random() * others.length)] || current;
    };
    update({
      cover: next(covers, page.cover),
      theme: next(themes, page.theme),
    });
  };
  const toggle = (values, key) =>
    values.includes(key) ? values.filter((v) => v !== key) : [...values, key];
  const ordered = [
    ...page.sections,
    ...sections.filter((key) => !page.sections.includes(key)),
  ];
  const move = (index, delta, field = 'sections') => {
    const next = [...page[field]];
    next.splice(index + delta, 0, ...next.splice(index, 1));
    update({ [field]: next });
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
    <div className={`studio-layout${full ? ' studio-wide' : ''}`}>
      <div
        className="studio-controls"
        ref={controls}
        tabIndex={-1}
        hidden={full}
      >
        {(available.length !== source.stickers.length ||
          (source.article_id && !selected)) && (
          <p role="status">{labels.missing}</p>
        )}
        <div className="studio-toolbar">
          <strong>{labels.appearance}</strong>
          {covers.length > 1 && (
            <button type="button" onClick={shuffle}>
              ✦ {labels.shuffle}
            </button>
          )}
        </div>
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
        {covers.length > 0 && (
          <fieldset>
            <legend>{labels.cover}</legend>
            <div className="studio-themes studio-art">
              {covers.map((cover) => (
                <label key={cover}>
                  <input
                    type="radio"
                    name="profile_draft[cover]"
                    value={cover}
                    checked={cover === page.cover}
                    onChange={() => update({ cover })}
                  />
                  <span>
                    <ProfileCover name={cover} username={profile.username} />
                    {labels[cover]}
                  </span>
                </label>
              ))}
            </div>
          </fieldset>
        )}
        <fieldset>
          <legend>
            <label htmlFor="studio-bio">{labels.intro}</label>
          </legend>
          <textarea
            id="studio-bio"
            name="profile_draft[intro]"
            maxLength={200}
            placeholder={labels.writeIntro}
            rows={2}
            value={page.intro}
            onInput={(e) => update({ intro: e.target.value })}
          />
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
            {page.stickers.length > 1 && (
              <details>
                <summary>{labels.selected}</summary>
                {page.stickers.map((id, index) => {
                  const { title } = choices.find((item) => item.id === id);
                  return (
                    <div className="studio-row" key={id}>
                      <span>{title}</span>
                      <button
                        type="button"
                        disabled={!index}
                        aria-label={`${labels.left}: ${title}`}
                        onClick={() => move(index, -1, 'stickers')}
                      >
                        ←
                      </button>
                      <button
                        type="button"
                        disabled={index === page.stickers.length - 1}
                        aria-label={`${labels.right}: ${title}`}
                        onClick={() => move(index, 1, 'stickers')}
                      >
                        →
                      </button>
                    </div>
                  );
                })}
              </details>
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
        {sections.includes('invite') && (
          <fieldset hidden={!page.sections.includes('invite')}>
            <legend>{labels.invite}</legend>
            <label>
              {labels.invitation}
              <textarea
                maxLength={160}
                name="profile_draft[invitation]"
                rows={2}
                placeholder={labels.exampleAsk}
                value={page.invitation || ''}
                onInput={(e) => update({ invitation: e.target.value })}
              />
            </label>
          </fieldset>
        )}
        {page.sections.includes('projects') && !profile.projects?.length && (
          <p>{labels.noProjects}</p>
        )}
        {page.sections.includes('about') && !profile.about?.length && (
          <p>{labels.noAbout}</p>
        )}
        {page.sections.includes('writing') &&
          articles.length <=
            (page.sections.includes('article') && page.article_id ? 1 : 0) && (
            <p>{labels.noWriting}</p>
          )}
        {starter && (
          <button
            className="studio-restore"
            type="button"
            onClick={() =>
              setPage({
                ...starter,
                article_id: starter.article_id
                  ? String(starter.article_id)
                  : '',
              })
            }
          >
            {labels.starter}
          </button>
        )}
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
        tabIndex={full ? -1 : 0}
      >
        <div className="studio-row studio-preview-bar">
          <span>
            {changed ? labels.changes : fresh ? labels.personal : labels.draft}
          </span>
          {full && fresh && covers.length > 1 && (
            <button type="button" className="studio-shuffle" onClick={shuffle}>
              ✦ {labels.shuffle}
            </button>
          )}
          {full && (fresh || changed) && (
            <button type="submit">{labels.save}</button>
          )}
          <button
            type="button"
            className="studio-customize"
            onClick={() => {
              setFull(!full);
              requestAnimationFrame(() => jump(full ? controls : preview));
            }}
          >
            {full ? labels.edit : labels.previewOnly}
          </button>
          <button
            hidden={full}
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
          articles={articles}
          starter={starter}
          details={details}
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
