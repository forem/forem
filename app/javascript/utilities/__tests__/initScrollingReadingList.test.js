import fs from 'fs';
import path from 'path';

function loadReadingListHelpers() {
  const source = fs.readFileSync(
    path.resolve(
      __dirname,
      '../../../assets/javascripts/initializers/initializeReadingListIcons.js',
    ),
    'utf8',
  );
  // eslint-disable-next-line no-new-func
  return new Function(
    `${source}\nreturn { initializeReadingListIcons, setReadingListButtonsState, highlightButton, addReadingListCountToHomePage };`,
  )();
}

function loadInsertArticles() {
  const source = fs.readFileSync(
    path.resolve(
      __dirname,
      '../../../assets/javascripts/initializers/initScrolling.js',
    ),
    'utf8',
  );
  // eslint-disable-next-line no-new-func
  return new Function(
    `var nextPage = 1; var fetching = true; var done = false;\n${source}\nreturn insertArticles;`,
  )();
}

describe('initializeReadingListIcons', () => {
  beforeEach(() => {
    document.body.innerHTML = '';
    delete document.body.dataset.user;
  });

  afterEach(() => {
    delete global.userData;
  });

  it('parses userData once across many bookmark buttons and reading list counters', () => {
    const readingListIds = Array.from({ length: 50 }, (_, idx) => idx * 2);
    global.userData = jest.fn(() => ({
      id: 42,
      reading_list_ids: readingListIds,
    }));

    const buttonsHtml = Array.from(
      { length: 40 },
      (_, idx) =>
        `<button class="bookmark-button" data-reactable-id="${idx}"></button>`,
    ).join('');
    document.body.innerHTML = `
      <span class="js-reading-list-count"></span>
      <span class="js-reading-list-count"></span>
      ${buttonsHtml}
    `;

    const { initializeReadingListIcons } = loadReadingListHelpers();
    initializeReadingListIcons();

    expect(global.userData).toHaveBeenCalledTimes(1);

    const buttons = document.querySelectorAll('.bookmark-button');
    buttons.forEach((button, idx) => {
      expect(button.dataset.saveInitialized).toBe('true');
      expect(button.classList.contains('selected')).toBe(idx % 2 === 0);
    });

    document.querySelectorAll('.js-reading-list-count').forEach((counter) => {
      expect(counter.innerHTML).toBe('50');
      expect(counter.dataset.count).toBe('50');
    });
  });

  it('updates selected state on subsequent hydration without duplicating click listeners', () => {
    let savedIds = [10];
    global.userData = jest.fn(() => ({
      id: 42,
      reading_list_ids: savedIds,
    }));

    document.body.innerHTML = `
      <button id="btn-10" class="bookmark-button" data-reactable-id="10"></button>
      <button id="btn-20" class="bookmark-button" data-reactable-id="20"></button>
    `;

    const btn10 = document.getElementById('btn-10');
    const btn20 = document.getElementById('btn-20');
    const addListenerSpy = jest.spyOn(btn10, 'addEventListener');

    const { initializeReadingListIcons } = loadReadingListHelpers();
    initializeReadingListIcons();

    expect(btn10.classList.contains('selected')).toBe(true);
    expect(btn20.classList.contains('selected')).toBe(false);
    expect(addListenerSpy).toHaveBeenCalledTimes(1);

    savedIds = [20];
    initializeReadingListIcons();

    expect(btn10.classList.contains('selected')).toBe(false);
    expect(btn20.classList.contains('selected')).toBe(true);
    expect(addListenerSpy).toHaveBeenCalledTimes(1);
    expect(global.userData).toHaveBeenCalledTimes(2);
  });

  it('parses userData only once when signed out and clears selected classes', () => {
    global.userData = jest.fn(() => null);
    document.body.innerHTML = `
      <button id="btn-1" class="bookmark-button selected" data-reactable-id="1"></button>
      <button id="btn-2" class="bookmark-button selected" data-reactable-id="2"></button>
      <span class="js-reading-list-count"></span>
    `;

    const { initializeReadingListIcons } = loadReadingListHelpers();
    initializeReadingListIcons();

    expect(global.userData).toHaveBeenCalledTimes(1);
    expect(
      document.getElementById('btn-1').classList.contains('selected'),
    ).toBe(false);
    expect(
      document.getElementById('btn-2').classList.contains('selected'),
    ).toBe(false);
  });

  it('supports direct calls to setReadingListButtonsState and highlightButton without arguments', () => {
    global.userData = jest.fn(() => ({
      id: 7,
      reading_list_ids: [99],
    }));

    document.body.innerHTML = `
      <button id="btn-99" class="bookmark-button" data-reactable-id="99"></button>
      <button id="btn-100" class="bookmark-button" data-reactable-id="100"></button>
    `;

    const { setReadingListButtonsState, highlightButton } =
      loadReadingListHelpers();
    setReadingListButtonsState();

    expect(global.userData).toHaveBeenCalledTimes(1);
    expect(
      document.getElementById('btn-99').classList.contains('selected'),
    ).toBe(true);
    expect(
      document.getElementById('btn-100').classList.contains('selected'),
    ).toBe(false);

    highlightButton(document.getElementById('btn-99'));
    expect(global.userData).toHaveBeenCalledTimes(2);
  });
});

describe('insertArticles', () => {
  beforeEach(() => {
    document.body.innerHTML = `
      <div id="substories">
        <div class="crayons-story" id="initial-story"></div>
      </div>
    `;
    global.userData = jest.fn(() => ({ id: 42, reading_list_ids: [1, 2] }));
    global.buildArticleHTML = jest.fn(
      (article) =>
        `<div class="crayons-story"><a id="article-link-${article.id}"></a></div>`,
    );
    global.insertAfter = jest.fn((newNode, refNode) => {
      refNode.parentNode.insertBefore(newNode, refNode.nextSibling);
    });
    global.initializeReadingListIcons = jest.fn();
    global.initializeFavoritedMarkers = jest.fn();
  });

  afterEach(() => {
    delete global.userData;
    delete global.buildArticleHTML;
    delete global.insertAfter;
    delete global.initializeReadingListIcons;
    delete global.initializeFavoritedMarkers;
  });

  it('does not invoke reading list or favorited initializers inside the per-article loop', () => {
    const insertArticles = loadInsertArticles();
    const articles = Array.from({ length: 15 }, (_, idx) => ({ id: idx + 1 }));

    insertArticles(articles);

    expect(global.userData).toHaveBeenCalledTimes(1);
    expect(global.buildArticleHTML).toHaveBeenCalledTimes(15);
    expect(global.initializeReadingListIcons).not.toHaveBeenCalled();
    expect(global.initializeFavoritedMarkers).not.toHaveBeenCalled();
    expect(document.querySelectorAll('.paged-stories .crayons-story')).toHaveLength(
      15,
    );
  });
});
