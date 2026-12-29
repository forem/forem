/* global insertAfter, formatAllTimeElements, buildArticleHTML, nextPage:writable, fetching:writable, done:writable, InstantClick */

// Infinite scrolling for article feeds and video collections.

var client;

function fetchNext(el, endpoint, insertCallback, suffix) {
  var indexParams = JSON.parse(el.dataset.params);
  // Rails reserves action, so retain the original controller action separately.
  const updatedIndexParams = {};
  if (indexParams['action']) {
    delete Object.assign(updatedIndexParams, indexParams, {
      ['controller_action']: indexParams['action'],
    })['action'];
  }

  var urlParams = new URLSearchParams(updatedIndexParams).toString();
  if (urlParams.indexOf('q=') > -1) {
    return;
  }

  var fetchUrl =
    `${endpoint}?page=${nextPage}&${urlParams}${suffix}&signature=${parseInt(
      Date.now() / 400000,
      10,
    )}`.replace('&&', '&');
  window
    .fetch(fetchUrl)
    .then(function handleResponse(response) {
      response.json().then(function insertEntries(entries) {
        nextPage += 1;
        insertCallback(entries);
        if (entries.length === 0) {
          const loadingElement = document.getElementById('loading-articles');
          if (loadingElement) {
            loadingElement.style.display = 'none';
          }
          done = true;
        }
      });
    })
    .catch(function logError(err) {
      // eslint-disable-next-line no-console
      console.log(err);
    });
}

function escapeScrollHTML(value) {
  return String(value == null ? '' : value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function getScrollBaseOrigin() {
  if (
    typeof window !== 'undefined' &&
    window.location &&
    window.location.origin &&
    window.location.origin !== 'null'
  ) {
    return window.location.origin;
  }

  return 'https://forem.invalid';
}

function safeScrollPath(value, fallback = '#') {
  if (typeof value !== 'string') {
    return fallback;
  }

  const trimmed = value.trim();
  if (!trimmed || (!trimmed.startsWith('/') && !/^https?:\/\//i.test(trimmed))) {
    return fallback;
  }

  try {
    const baseOrigin = getScrollBaseOrigin();
    const parsed = new URL(trimmed, baseOrigin);
    if (
      (parsed.protocol === 'https:' || parsed.protocol === 'http:') &&
      parsed.origin === baseOrigin
    ) {
      return `${parsed.pathname}${parsed.search}${parsed.hash}`;
    }
  } catch (e) {
    return fallback;
  }

  return fallback;
}

function safeScrollUrl(value, fallback = '') {
  if (typeof value !== 'string') {
    return fallback;
  }

  const trimmed = value.trim();
  if (!trimmed || (!trimmed.startsWith('/') && !/^https?:\/\//i.test(trimmed))) {
    return fallback;
  }

  try {
    const baseOrigin = getScrollBaseOrigin();
    const parsed = new URL(trimmed, baseOrigin);
    if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') {
      return fallback;
    }

    if (trimmed.startsWith('/')) {
      if (parsed.origin !== baseOrigin) {
        return fallback;
      }
      return `${parsed.pathname}${parsed.search}${parsed.hash}`;
    }

    return parsed.href;
  } catch (e) {
    return fallback;
  }
}

function buildVideoArticleHTML(videoArticle) {
  const allowedHostnames = ['youtube.com', 'www.youtube.com'];
  const allowedProtocols = ['https:', 'http:'];
  let videoUrl;
  try {
    videoUrl = new URL(videoArticle.video);
  } catch (e) {
    videoUrl = null;
  }

  const safeId = escapeScrollHTML(videoArticle.id);
  const safePath = escapeScrollHTML(safeScrollPath(videoArticle.path));
  const safeTitle = escapeScrollHTML(videoArticle.title);
  const safeUserName = escapeScrollHTML(
    videoArticle.user && videoArticle.user.name,
  );

  if (
    videoUrl &&
    allowedProtocols.includes(videoUrl.protocol) &&
    allowedHostnames.includes(videoUrl.hostname)
  ) {
    const safeVideoSrc = escapeScrollHTML(videoUrl.href);
    return `<a href="${safePath}" id="video-article-${safeId}" class="crayons-card media-card">
      <div class="crayons-article__cover" style="width:100%; aspect-ratio:16/9; position:relative;">
        <iframe
          src="${safeVideoSrc}"
          style="border:0; position:absolute; top:0; left:0; width:100%; height:100%;"
          allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture"
          allowfullscreen
          title="${safeTitle}"
        ></iframe>
      </div>
      <div class="media-card__content">
        <h2 class="fs-base mb-2 fw-medium">${safeTitle}</h2>
        <small class="fs-s">
          ${safeUserName}
        </small>
      </div>
    </a>`;
  } else {
    const safeThumbnailUrl = escapeScrollHTML(
      safeScrollUrl(videoArticle.video_thumbnail_url, ''),
    );
    const safeDuration = escapeScrollHTML(
      videoArticle.video_duration_in_minutes,
    );
    return `<a href="${safePath}" id="video-article-${safeId}" class="crayons-card media-card">
      <div class="media-card__artwork">
        <img src="${safeThumbnailUrl}" class="w-100 object-cover block aspect-16-9 h-auto" width="320" height="180" alt="${safeTitle}" loading="lazy">
        <span class="media-card__artwork__badge">${safeDuration}</span>
      </div>
      <div class="media-card__content">
        <h2 class="fs-base mb-2 fw-medium">${safeTitle}</h2>
        <small class="fs-s">
          ${safeUserName}
        </small>
      </div>
    </a>`;
  }
}

function insertVideos(videoArticles) {
  var list = document.getElementById('subvideos');
  var newVideosHTML = '';
  videoArticles.forEach(function insertAVideo(videoArticle) {
    var existingEl = document.getElementById(
      'video-article-' + videoArticle.id,
    );
    if (!existingEl) {
      var newHTML = buildVideoArticleHTML(videoArticle);
      newVideosHTML += newHTML;
    }
  });

  var distanceFromBottom =
    document.documentElement.scrollHeight - document.body.scrollTop;

  var parentNode = document.querySelector('.js-video-collection');
  var frag = document.createRange().createContextualFragment(newVideosHTML);
  parentNode.appendChild(frag);

  if (nextPage > 0) {
    fetching = false;
  }
}

function fetchNextVideoPage(el, tag) {
  fetchNext(el, `/api/videos`, insertVideos, `&tag=${tag}`);
}

function insertArticles(articles) {
  var list = document.getElementById('substories');
  var newArticlesHTML = '';
  var el = document.getElementById('home-articles-object');
  var currentUser = userData();
  var currentUserId = currentUser && currentUser.id;
  if (el) {
    el.outerHTML = '';
  }
  var replacedExisting = false;
  articles.forEach(function insertAnArticle(article) {
    var existingEl = document.getElementById('article-link-' + article.id);
    if (
      ![
        '/',
        '/top/week',
        '/top/month',
        '/top/year',
        '/top/infinity',
        '/latest',
      ].includes(window.location.pathname) &&
      existingEl &&
      existingEl.parentElement &&
      existingEl.parentElement.classList.contains('crayons-story') &&
      !document.getElementById('video-player-' + article.id)
    ) {
      existingEl.parentElement.outerHTML = buildArticleHTML(
        article,
        currentUserId,
      );
      replacedExisting = true;
    } else if (!existingEl) {
      var newHTML = buildArticleHTML(article, currentUserId);
      newArticlesHTML += newHTML;
    }
  });
  var distanceFromBottom =
    document.documentElement.scrollHeight - document.body.scrollTop;
  var newNode = document.createElement('div');
  newNode.classList.add('paged-stories');
  newNode.innerHTML = newArticlesHTML;

  newNode.addEventListener('click', (event) => {
    const { classList } = event.target;

    // This looks a little messy, but it's the only
    // way to make the entire card clickable.
    if (
      classList.contains('crayons-story') ||
      classList.contains('crayons-story__top') ||
      classList.contains('crayons-story__body') ||
      classList.contains('crayons-story__indention') ||
      classList.contains('crayons-story__title') ||
      classList.contains('crayons-story__tags') ||
      classList.contains('crayons-story__bottom')
    ) {
      let element = event.target;
      let { articlePath } = element.dataset;

      while (!articlePath) {
        articlePath = element.dataset.articlePath;
        element = element.parentElement;
      }

      InstantClick.preload(articlePath);
      InstantClick.display(articlePath);
    }
  });

  var singleArticles = document.querySelectorAll(
    '.single-article:not(.ltag__link--embedded *), .crayons-story:not(.ltag__link--embedded *)',
  );
  var lastElement = singleArticles[singleArticles.length - 1];
  insertAfter(newNode, lastElement);

  // Format dates in newly inserted articles using user's local timezone
  if (typeof formatAllTimeElements === 'function') {
    formatAllTimeElements(newNode);
  }

  if (window.observeFeedElements && articles.length > 0) {
    window.observeFeedElements(replacedExisting ? null : newNode);
  }
  if (nextPage > 0) {
    fetching = false;
  }
}

function paginate(tag, params, requiresApproval) {
  const searchHash = Object.assign(
    { per_page: 15, page: nextPage },
    JSON.parse(params),
  );

  if (tag && tag.length > 0) {
    searchHash.tag_names = searchHash.tag_names || [];
    searchHash.tag_names.push(tag);
  }
  searchHash.approved = requiresApproval === 'true' ? 'true' : '';

  var homeEl = document.getElementById('index-container');
  if (homeEl.dataset.feed === 'base-feed') {
    searchHash.class_name = 'Article';
    const isHomePageFeed = window.location.pathname == '/';
    const currentUser = isHomePageFeed ? userData() : null;
    if (currentUser) {
      const hidden_tags = JSON.parse(currentUser.followed_tags).reduce(function (
        array,
        tag,
      ) {
        if (tag.points < 0) {
          array.push(tag.name);
        }
        return array;
      },
      []);

      searchHash.hidden_tags = hidden_tags;
    }
  } else if (homeEl.dataset.feed === 'latest') {
    searchHash.class_name = 'Article';
    searchHash.sort_by = 'published_at';
  } else {
    searchHash.class_name = 'Article';
    if (homeEl.dataset.feed !== 'infinity' && homeEl.dataset.articlesSince) {
      searchHash['published_at[gte]'] = homeEl.dataset.articlesSince;
    }
    searchHash.sort_by = 'score';
  }

  // Brute force copying code from a utility for quick fix
  const searchParams = new URLSearchParams();
  Object.keys(searchHash).forEach((key) => {
    const value = searchHash[key];
    if (Array.isArray(value)) {
      value.forEach((arrayValue) => {
        searchParams.append(`${key}[]`, arrayValue);
      });
    } else {
      searchParams.append(key, value);
    }
  });

  // We load content from stories/feed but had been using search/feed_content.
  // Below is a some code to be able to toggle on the stories endpoint.
  // And if we do, we need to change the URL and adjust some misalignment with the API
  // And the nextpage incrementing.
  let useStoriesFeed = (homeEl.dataset.feed === 'base-feed' || homeEl.dataset.feed === 'latest') && homeEl.dataset.feedContextType === 'home' && homeEl.dataset.feedUseStoriesEndpoint === 'true';
  let feedTypeOf = localStorage?.getItem('current_feed');
  if (feedTypeOf !== 'discover' && feedTypeOf !== 'following') {
    feedTypeOf = 'discover';
  }
  let latestString = homeEl.dataset.feed === 'latest' ? '/latest' : '';
  let url = useStoriesFeed ? `/stories/feed${latestString}/?page=${nextPage + 2}&type_of=${feedTypeOf}` : `/search/feed_content?${searchParams.toString()}`;
  fetch(url, {
    method: 'GET',
    headers: {
      Accept: 'application/json',
      'X-CSRF-Token': window.csrfToken,
      'Content-Type': 'application/json',
    },
    credentials: 'same-origin',
  })
    .then((response) => response.json())
    .then((content) => {
      nextPage += 1;
      let resultsCollection = useStoriesFeed ? content : content.result
      insertArticles(resultsCollection);
      const checkBlockedContentEvent = new CustomEvent('checkBlockedContent');
      window.dispatchEvent(checkBlockedContentEvent);
      initializeReadingListIcons();
      initializeFavoritedMarkers();
      if (resultsCollection.length === 0) {
        const loadingElement = document.getElementById('loading-articles');
        if (loadingElement) {
          loadingElement.style.display = 'none';
        }
        done = true;
      }
    });
}

function fetchNextPageIfNearBottom() {
  var indexContainer = document.getElementById('index-container');
  var elCheck = indexContainer && !document.getElementById('query-wrapper');
  if (!elCheck) {
    return;
  }

  var indexWhich = indexContainer.dataset.which;

  var fetchCallback;
  var scrollableElem;

  if (indexWhich === 'videos') {
    scrollableElem = document.getElementById('main-content');
    fetchCallback = function fetch() {
      const tag = JSON.parse(indexContainer.dataset.params).tag || '';
      fetchNextVideoPage(indexContainer, tag);
    };
  } else {
    scrollableElem =
      document.getElementById('main-content') ||
      document.getElementById('articles-list');

    fetchCallback = function fetch() {
      paginate(
        indexContainer.dataset.tag,
        indexContainer.dataset.params,
        indexContainer.dataset.requiresApproval,
      );
    };
  }

  if (
    scrollableElem &&
    !done &&
    !fetching &&
    window.scrollY > scrollableElem.scrollHeight - 3700
  ) {
    fetching = true;
    fetchCallback();
  }
}

/**
 * Checks if the user is near the bottom of the page and if so, fetches the next page.
 * It also sets up an interval to check if the user is near the bottom of the page.
 */
function checkIfNearBottomOfPage() {
  const loadingElement = document.getElementById('loading-articles');
  if (
    (document.getElementsByClassName('crayons-story').length < 2 &&
      document.getElementsByClassName('single-article').length < 2) ||
    window.location.search.indexOf('q=') > -1
  ) {
    if (loadingElement) {
      loadingElement.style.display = 'none';
    }
    done = true;
  } else if (loadingElement) {
    loadingElement.style.display = 'block';
  }

  fetchNextPageIfNearBottom();
  setInterval(function handleInterval() {
    fetchNextPageIfNearBottom();
  }, 210);
}

/**
 * Initializes the scrolling for the page. It looks for the index-container element and if it exists, it sets up the scrolling.
 */
function initScrolling() {
  var elCheck = document.getElementById('index-container');

  if (elCheck && elCheck.dataset.disableInfiniteScroll !== 'true') {
    initScrolling.called = true;
    checkIfNearBottomOfPage();
  }
}
