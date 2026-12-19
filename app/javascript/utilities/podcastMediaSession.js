// The active player survives InstantClick navigation and owns the media keys.
let activeAudio;
const actions = ['play', 'pause', 'seekbackward', 'seekforward', 'seekto'];

function setHandlers(handlers = {}) {
  const { mediaSession } = navigator;
  actions.forEach((action) => {
    try {
      mediaSession.setActionHandler(action, handlers[action] ?? null);
    } catch {
      // Browsers can support individual actions independently.
    }
  });
}

function onPlaying({ target }) {
  if (target === activeAudio || !(target instanceof HTMLMediaElement)) return;
  if (!target.muted) releasePodcastMediaSession();
}

export function releasePodcastMediaSession() {
  if (!activeAudio) return;
  document.removeEventListener('playing', onPlaying, true);
  activeAudio.removeEventListener('ended', releasePodcastMediaSession);
  activeAudio.removeEventListener('error', releasePodcastMediaSession);
  activeAudio = null;
  setHandlers();
  navigator.mediaSession.metadata = null;
}

export function startPodcastMediaSession(audio, { play, pause, seek }) {
  const { mediaSession } = navigator;
  if (!mediaSession || !window.MediaMetadata || activeAudio === audio) return;

  const player = document.getElementById('audiocontent');
  if (!player?.contains(audio)) return;
  releasePodcastMediaSession();
  const cover = player.querySelector('#episode-profile-image');
  mediaSession.metadata = new window.MediaMetadata({
    title: cover?.alt || audio.dataset.episode,
    artist: audio.dataset.podcastTitle || audio.dataset.podcast,
    artwork: cover?.src ? [{ src: cover.src }] : [],
  });
  activeAudio = audio;
  setHandlers({
    play,
    pause,
    seekbackward: ({ seekOffset = 15 }) => seek(audio.currentTime - seekOffset),
    seekforward: ({ seekOffset = 15 }) => seek(audio.currentTime + seekOffset),
    seekto: ({ seekTime }) => seek(seekTime),
  });
  audio.addEventListener('ended', releasePodcastMediaSession);
  audio.addEventListener('error', releasePodcastMediaSession);
  document.addEventListener('playing', onPlaying, true);
}
