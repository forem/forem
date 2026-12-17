/* eslint-disable no-use-before-define */
/* eslint-disable no-undef */
/* eslint-disable func-names */
/* eslint-disable consistent-return */
/* eslint-disable no-unused-vars */

function initializeReadingListIcons() {
  var user = userData();
  setReadingListButtonsState(user);
  addReadingListCountToHomePage(user);
}

// set SAVE or SAVED articles buttons
function setReadingListButtonsState(user) {
  var currentUser = user === undefined ? userData() : user;
  var readingListIds =
    currentUser && Array.isArray(currentUser.reading_list_ids)
      ? new Set(currentUser.reading_list_ids)
      : null;
  var readingListButtons = document.querySelectorAll(
    '.bookmark-button:not([data-initial-feed])',
  );
  Array.from(readingListButtons).forEach(function (button) {
    highlightButton(button, readingListIds);
  });
}

// private

function highlightButton(button, readingListIds) {
  var ids = readingListIds;
  if (ids === undefined) {
    var user = userData();
    ids =
      user && Array.isArray(user.reading_list_ids)
        ? new Set(user.reading_list_ids)
        : null;
  }
  var buttonIdInt = parseInt(button.dataset.reactableId, 10);
  if (ids && ids.has(buttonIdInt)) {
    button.classList.add('selected');
  } else {
    button.classList.remove('selected');
  }
  if (!button.dataset.saveInitialized) {
    button.addEventListener('click', reactToReadingListButtonClick);
    button.dataset.saveInitialized = true;
  }
}

function addReadingListCountToHomePage(user) {
  const currentUser = user === undefined ? userData() : user;
  const readingListContainers = document.querySelectorAll(
    '.js-reading-list-count',
  );
  if (currentUser && currentUser.reading_list_ids && readingListContainers) {
    readingListContainers.forEach(function (e) {
      const count = currentUser.reading_list_ids.length;
      let readingListCount = '';
      if (count > 999) {
        readingListCount = '999+';
      } else if (count > 0) {
        readingListCount = count;
      }
      e.innerHTML = readingListCount;
      e.dataset.count = count;
    });
  }
}

function reactToReadingListButtonClick(event) {
  var button;
  var userStatus;
  event.preventDefault();
  sendHapticMessage('medium');
  userStatus = document.body.getAttribute('data-user-status');
  if (userStatus === 'logged-out') {
    showLoginModal({
      referring_source: 'post_index_toolbar',
      trigger: 'reading_list',
    });
    return;
  }
  button = properButtonFromEvent(event);
  renderOptimisticResult(button);
  getCsrfToken()
    .then(sendFetch('reaction-creation', buttonFormData(button)))
    .then(function (response) {
      if (response.status === 200) {
        return response.json().then(function (json) {
          renderButtonState(button, json);
          renderNewSidebarCount(button, json);
        });
      } // else {
      // there's currently no errorCb.
      // }
    })
    .catch(function (error) {
      // there's currently no error handling.
    });
}

function renderButtonState(button, json) {
  if (json.result === 'create') {
    button.classList.add('selected');
  } else {
    button.classList.remove('selected');
  }
}

function renderNewSidebarCount(button, json) {
  const readingListContainers = document.querySelectorAll(
    '.js-reading-list-count',
  );
  if (readingListContainers) {
    readingListContainers.forEach(function (e) {
      const count = parseInt(e.dataset.count, 10);
      let newCount;
      if (json.result === 'create') {
        newCount = count + 1;
      } else if (count !== 0) {
        newCount = count - 1;
      }
      e.dataset.count = newCount;
      if (newCount > 999) {
        e.innerHTML = '999+';
      } else {
        e.innerHTML = newCount > 0 ? newCount : '';
      }
    });
  }
}

function buttonFormData(button) {
  var formData = new FormData();
  formData.append('reactable_type', 'Article');
  formData.append('reactable_id', button.dataset.reactableId);
  formData.append('category', 'readinglist');
  return formData;
}

function renderOptimisticResult(button) {
  renderButtonState(button, { result: 'create' }); // optimistic create only for now
}

function properButtonFromEvent(event) {
  var properElement;
  if (event.target.tagName === 'BUTTON') {
    properElement = event.target;
  } else {
    properElement = event.target.parentElement;
  }
  return properElement;
}

/*
  Determines if the element is the target of the reading list button hover.
*/
function isReadingListButtonHoverTarget(element) {
  var classList = element.classList;

  return (
    (element.tagName === 'BUTTON' &&
      classList.contains('bookmark-button') &&
      classList.contains('selected')) ||
    (element.tagName === 'SPAN' && classList.contains('bm-success'))
  );
}

function readingListButtonMouseHandler(event) {
  var target = event.target;

  if (isReadingListButtonHoverTarget(target)) {
    event.preventDefault();

    var textReplacement = this; // `this` is the text to be replaced
    var textSpan;
    if (target.tagName === 'BUTTON') {
      textSpan = target.getElementsByClassName('bm-success')[0];
    } else {
      textSpan = target;
    }

    textSpan.innerHTML = textReplacement;
  }
}

/* eslint-enable no-use-before-define */
/* eslint-enable no-undef */
/* eslint-enable func-names */
/* eslint-enable consistent-return */
/* eslint-enable no-unused-vars */
