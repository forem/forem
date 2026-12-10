/* global checkUserLoggedIn */

function removeExistingCSRF() {
  var csrfTokenMeta = document.querySelector("meta[name='csrf-token']");
  var csrfParamMeta = document.querySelector("meta[name='csrf-param']");
  if (csrfTokenMeta && csrfParamMeta) {
    csrfTokenMeta.parentNode.removeChild(csrfTokenMeta);
    csrfParamMeta.parentNode.removeChild(csrfParamMeta);
  }
}

function fetchBaseData() {
  return fetch('/async_info/base_data')
    .then((response) => {
      if (!response.ok) {
        throw new Error(
          `Failed to fetch /async_info/base_data (${response.status} ${response.statusText})`,
        );
      }
      return response.json();
    })
    .catch((error) => {
      console.error('Error fetching base data:', error);
      return null;
    })
    .then((data) => {
      if (!data) {
        return;
      }

      const {
        token,
        param,
        broadcast,
        user,
        creator,
        client_geolocation,
        default_email_optin_allowed,
      } = data;

      if (token) {
        removeExistingCSRF();
      }

      const newCsrfParamMeta = document.createElement('meta');
      newCsrfParamMeta.name = 'csrf-param';
      newCsrfParamMeta.content = param;
      document.head.appendChild(newCsrfParamMeta);

      const newCsrfTokenMeta = document.createElement('meta');
      newCsrfTokenMeta.name = 'csrf-token';
      newCsrfTokenMeta.content = token;
      document.head.appendChild(newCsrfTokenMeta);
      document.body.dataset.loaded = 'true';

      if (broadcast) {
        document.body.dataset.broadcast = broadcast;
      }

      if (checkUserLoggedIn() && user) {
        document.body.dataset.user = user;
        document.body.dataset.creator = creator;
        document.body.dataset.clientGeolocation =
          JSON.stringify(client_geolocation);
        document.body.dataset.default_email_optin_allowed =
          default_email_optin_allowed;
        const userJson = JSON.parse(user);
        browserStoreCache('set', user);
        document.dispatchEvent(new CustomEvent('forem:userDataLoaded'));
        document.body.className = userJson.config_body_class;
        applyColorMode(userJson.config_body_class);
        watchColorModeChanges();

        if (window && window.ReactNativeWebView) {
          window.ReactNativeWebView.postMessage(JSON.stringify({
            action: 'user',
            data: userJson,
          }));
          // If path is "/" send a "go_home" RN message
          if (window.location.pathname === "/" && userJson.saw_onboarding === true) {
            window.ReactNativeWebView.postMessage(JSON.stringify({
              action: 'go_home',
            }));
          }
        }

        const isForemWebview = navigator.userAgent === 'ForemWebView/1';
        let isEmbeddedFrame = Boolean(window.frameElement);
        if (!isEmbeddedFrame) {
          try {
            isEmbeddedFrame = window.self !== window.top;
          } catch (e) {
            isEmbeddedFrame = true;
          }
        }
        const isEmbedMode = new URLSearchParams(window.location.search).get('mode') === 'embed';
        if (isForemWebview || isEmbeddedFrame || isEmbedMode) { // Hide top bar and footer when loaded within iframe
          document.body.classList.add("hidden-shell");
        }

        setTimeout(() => {
          if (typeof ga === 'function') {
            ga('set', 'userId', userJson.id);
          }
          if (typeof gtag === 'function') {
            gtag('set', 'user_Id', userJson.id);
          }
        }, 400);
      } else if (checkUserLoggedIn()){
        // Reload page if user is present but document user check is not
        delete document.body.dataset.user;
        delete document.body.dataset.creator;
        browserStoreCache('remove');
        location.reload();
      } else {
        // Ensure user data is not exposed if no one is logged in
        delete document.body.dataset.user;
        delete document.body.dataset.creator;
        browserStoreCache('remove');
      }
    });
}

function initializeBodyData() {
  fetchBaseData();
}
