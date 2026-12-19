/**
 * Episode pages and Liquid tags share a persistent player across navigation.
 * The web player uses the live audio element for playback and localStorage
 * for restoration. Mobile apps control playback through the native bridge.
 */

/* eslint no-use-before-define: 0 */
/* eslint no-param-reassign: 0 */

import { ahoy } from './ahoy/client';
import {
  releasePodcastMediaSession,
  startPodcastMediaSession,
} from './podcastMediaSession';

export function initializePodcastPlayback() {
  let deviceType = 'web';
  const runtime = window.Forem.Runtime;
  const player = document.getElementById('audiocontent');
  if (!player) return;
  const getById = (name) => player.querySelector(`#${name}`);
  const currentAudio = () => player.querySelector('audio');
  const records = '.record-wrapper, .podcastliquidtag__record';

  // Episode slugs are only unique within a podcast.
  function matchesEpisode(element, { podcast, episode, playbackName }) {
    return (
      element?.dataset.podcast === podcast &&
      element?.dataset.episode === (episode ?? playbackName)
    );
  }

  function findEpisode(selector, data) {
    return Array.from(document.querySelectorAll(selector)).find((element) =>
      matchesEpisode(element, data),
    );
  }

  function currentRecord() {
    const audio = currentAudio();
    return audio && findEpisode(records, audio.dataset);
  }

  function newAudioState(source = {}, playing = source.playing ?? false) {
    const audio = currentAudio();
    window.activeEpisode = audio?.dataset.episode;
    window.activePodcast = audio?.dataset.podcast;

    return {
      html: player.innerHTML,
      currentTime: source.currentTime ?? 0,
      playing,
      muted: source.muted ?? false,
      volume: source.volume ?? 1,
      duration: source.duration || 1,
      updated: Date.now(),
      playbackName: window.activeEpisode,
      podcast: window.activePodcast,
    };
  }

  function currentAudioState() {
    try {
      const state = JSON.parse(localStorage.getItem('media_playback_state_v3'));
      // Older checkpoints only stored the podcast slug in the saved player.
      if (state?.html && !state.podcast) {
        const template = document.createElement('template');
        template.innerHTML = state.html;
        state.podcast =
          template.content.querySelector('audio')?.dataset.podcast;
      }
      return state || newAudioState();
    } catch {
      return newAudioState();
    }
  }

  function spinPodcastRecord(playing) {
    const record = currentRecord();
    if (!record) return;
    record.classList.toggle('playing', playing);
    record.setAttribute('aria-pressed', String(playing));
    if (playing) changeStatusMessage();
  }

  function saveMediaState(source, playing) {
    // Only live playback can take over a different episode's checkpoint.
    const audio = currentAudio();
    if (source !== audio && !matchesEpisode(audio, source)) return;
    const newState = newAudioState(source, playing);
    localStorage.setItem('media_playback_state_v3', JSON.stringify(newState));
  }

  function applyOnclickToPodcastBar(audio) {
    showMuteState(audio.muted);
    getById('barPlayPause').onclick = () => playPause(audio);
    getById('mutebutt').onclick = () => muteUnmute(audio);
    getById('volbutt').onclick = () => muteUnmute(audio);
    getById('bufferwrapper').onclick = (e) => goToTime(e, audio);
    getById('volumeslider').value = audio.volume * 100;
    getById('volumeslider').onchange = (e) => updateVolume(e, audio);
    getById('speed').onclick = () => changePlaybackRate(audio);
    getById('closebutt').onclick = () => terminatePodcastBar(audio);
  }

  function updateProgressListener({ currentTarget: audio }) {
    if (audio !== currentAudio()) return;
    const { currentTime, duration, buffered } = audio;
    if (!audio.paused && currentTime > 0 && currentTime % 1 < 0.4) {
      saveMediaState(audio, true);
    }
    const end = buffered.length ? buffered.end(buffered.length - 1) : 0;
    updateProgress(currentTime, duration, (end / duration) * 100);
  }

  function loadAudio(audio, state = currentAudioState()) {
    if (runtime.podcastMessage) {
      runtime.podcastMessage({
        action: 'load',
        url: audio.querySelector('source').src,
      });
    } else {
      audio.onplaying = () =>
        startPodcastMediaSession(audio, {
          play: () => audio.paused && startAudioPlayback(audio),
          pause: () => !audio.paused && pauseAudioPlayback(audio),
          seek: (seconds) => seekAudio(audio, seconds),
        });
      audio.load();
    }
    if (matchesEpisode(audio, state)) {
      audio.muted = state.muted ?? false;
      if (Number.isFinite(state.volume)) {
        audio.volume = Math.max(0, Math.min(1, state.volume));
      }
      audio.currentTime = state.currentTime || 0;
    }
    audio.ontimeupdate = updateProgressListener;
    applyOnclickToPodcastBar(audio);
  }

  function findAndApplyOnclickToRecords() {
    document.querySelectorAll(records).forEach((record) => {
      record.onclick = () => {
        if (!matchesEpisode(currentAudio(), record.dataset)) {
          const source = findEpisode('.hidden-audio', record.dataset);
          if (!source) return;
          spinPodcastRecord(false);
          releasePodcastMediaSession();
          player.innerHTML = source.innerHTML;
          loadAudio(currentAudio());
        }
        playPause(currentAudio());
      };
    });
  }

  function changePlaybackRate(audio) {
    const el = getById('speed');
    const speed = Number(el.dataset.speed);
    const rate = speed === 2 ? 0.5 : speed + 0.5;
    el.dataset.speed = rate;
    el.textContent = `${rate}x`;
    if (runtime.podcastMessage) {
      runtime.podcastMessage({ action: 'rate', rate: String(rate) });
    } else {
      audio.playbackRate = rate;
    }
    saveMediaState(currentAudioState());
  }

  function changeStatusMessage(message) {
    const statusBox = currentRecord()?.querySelector('.status-message');
    if (!statusBox) return;
    statusBox.classList.toggle('showing', Boolean(message));
    if (message) statusBox.textContent = message;
  }

  function showPlaying(playing) {
    spinPodcastRecord(playing);
    getById('barPlayPause').classList.toggle('playing', playing);
    getById('animated-bars').classList.toggle('playing', playing);
    if (playing) getById('progressBar').classList.add('playing');
  }

  function sendMetadataMessage() {
    const meta = currentRecord()?.closest('[data-meta]')?.dataset.meta;
    if (!meta) return;
    try {
      const { episodeName, podcastName, podcastImageUrl } = JSON.parse(meta);
      runtime.podcastMessage({
        action: 'metadata',
        episodeName,
        podcastName,
        podcastImageUrl,
      });
    } catch (e) {
      console.log('Unable to load Podcast Episode metadata', e); // eslint-disable-line no-console
    }
  }

  async function startAudioPlayback(audio, retry = true) {
    if (runtime.podcastMessage) {
      sendMetadataMessage();
      runtime.podcastMessage({
        action: 'play',
        url: audio.querySelector('source').src,
        seconds: currentAudioState().currentTime.toString(),
      });
      saveMediaState(currentAudioState(), true);
    } else {
      try {
        await audio.play();
      } catch (error) {
        if (error?.name === 'AbortError' || audio !== currentAudio()) return;
        if (retry) {
          changeStatusMessage('initializing...');
          return startAudioPlayback(audio, false);
        }
        changeStatusMessage();
        saveMediaState(currentAudioState(), false);
        showPlaying(false);
        releasePodcastMediaSession();
        return;
      }
      if (audio !== currentAudio() || audio.paused) return;
      saveMediaState(audio, true);
    }
    showPlaying(true);
  }

  function pauseAudioPlayback(audio) {
    changeStatusMessage();
    if (runtime.podcastMessage) runtime.podcastMessage({ action: 'pause' });
    else audio.pause();
    saveMediaState(currentAudioState(), false);
    showPlaying(false);
  }

  function ahoyMessage(action) {
    const properties = {
      action,
      episode: window.activeEpisode,
      podcast: window.activePodcast,
      deviceType,
    };
    ahoy.track('Podcast Player Streaming', properties);
  }

  function playPause(audio) {
    const native = runtime.podcastMessage;
    let currentState = currentAudioState();
    if (!matchesEpisode(audio, currentState)) {
      currentState = newAudioState(native ? undefined : audio);
      saveMediaState(currentState);
    }

    const paused = native ? !currentState.playing : audio.paused;
    if (paused) {
      ahoyMessage('play');
      changeStatusMessage();
      startAudioPlayback(audio);
    } else {
      ahoyMessage('pause');
      pauseAudioPlayback(audio);
    }
  }

  function showMuteState(muted) {
    getById('mutebutt').classList.toggle('showing', muted);
    getById('mutebutt').classList.toggle('hidden', !muted);
    getById('volumeindicator').classList.toggle('showing', !muted);
    getById('volumeindicator').classList.toggle('hidden', muted);
  }

  function muteUnmute(audio) {
    audio.muted = !audio.muted;
    showMuteState(audio.muted);
    runtime.podcastMessage?.({ action: 'muted', muted: String(audio.muted) });
    saveMediaState({ ...currentAudioState(), muted: audio.muted });
  }

  function updateVolume(e, audio) {
    const volume = e.target.value / 100;
    if (runtime.podcastMessage) {
      runtime.podcastMessage({ action: 'volume', volume });
    } else {
      audio.volume = volume;
    }
    saveMediaState({ ...currentAudioState(), volume });
  }

  function updateProgress(currentTime, duration, bufferValue) {
    if (currentTime <= 0) return;
    if (getById('progress') && getById('time')) {
      showSeekPosition(currentTime, duration);
      getById('buffer').style.width = `${bufferValue}%`;
    }
  }

  function seekAudio(audio, seconds) {
    const { duration } = audio;
    if (!Number.isFinite(seconds) || !Number.isFinite(duration)) return;
    if (duration <= 0) return;

    const currentTime = Math.max(0, Math.min(seconds, duration));
    audio.currentTime = currentTime;
    showSeekPosition(currentTime, duration);
    // A paused seek must not move another tab's playing checkpoint.
    if (audio.paused) {
      const state = currentAudioState();
      if (state.playing || !matchesEpisode(audio, state)) return;
    }
    saveMediaState(audio, !audio.paused);
  }

  function showSeekPosition(seconds, duration) {
    getById('time').textContent =
      `${readableDuration(seconds)} / ${readableDuration(duration)}`;
    getById('progress').style.width = `${(seconds / duration) * 100}%`;
  }

  function goToTime(e, audio) {
    if (e.clientX <= 128 || e.target.id === 'closebutt') return;
    const percent = (e.clientX - 128) / (window.innerWidth - 133);
    const native = runtime.podcastMessage;
    if (!native) return seekAudio(audio, audio.duration * percent);
    const state = currentAudioState();
    state.currentTime = state.duration * percent;
    saveMediaState(state);
    native({ action: 'seek', seconds: String(state.currentTime) });
    showSeekPosition(state.currentTime, state.duration);
  }

  function readableDuration(seconds) {
    let sec = Math.floor(seconds);
    let min = Math.floor(sec / 60);
    min = min >= 10 ? min : `0${min}`;
    sec = Math.floor(sec % 60);
    sec = sec >= 10 ? sec : `0${sec}`;
    return `${min}:${sec}`;
  }

  function terminatePodcastBar(audio) {
    releasePodcastMediaSession();
    audio.ontimeupdate = null;
    spinPodcastRecord(false);
    player.innerHTML = '';
    saveMediaState(newAudioState());
    runtime.podcastMessage?.({ action: 'terminate' });
  }

  function handlePodcastMessages(event) {
    const message = JSON.parse(event.detail);
    if (message.namespace !== 'podcast' || !currentAudio()) return;

    const currentState = currentAudioState();
    switch (message.action) {
      case 'init':
        getById('time').innerHTML = 'initializing...';
        currentState.currentTime = 0;
        break;
      case 'play':
      case 'pause':
        ahoyMessage(message.action);
        currentState.playing = message.action === 'play';
        showPlaying(currentState.playing);
        break;
      case 'tick':
        currentState.currentTime = message.currentTime;
        currentState.duration = message.duration;
        updateProgress(currentState.currentTime, currentState.duration, 100);
        break;
      default:
        console.log('Unrecognized message: ', message); // eslint-disable-line no-console
    }

    saveMediaState(currentState);
  }

  if (runtime.isNativeIOS('podcast')) deviceType = 'iOS';
  else if (runtime.isNativeAndroid('podcastMessage')) deviceType = 'Android';
  if (deviceType !== 'web') {
    runtime.podcastMessage = (msg) =>
      window.ForemMobile.injectNativeMessage('podcast', msg);
  }

  findAndApplyOnclickToRecords();
  if (!window.Forem.audioInitialized) {
    window.Forem.audioInitialized = true;
    if (runtime.podcastMessage) {
      document.addEventListener('ForemMobile', handlePodcastMessages);
    }
    const state = currentAudioState();
    player.innerHTML = state.html || '';
    const audio = currentAudio();
    if (!audio) return;
    loadAudio(audio, state);
    if (state.playing) startAudioPlayback(audio, false);
  } else if (currentAudio()) {
    spinPodcastRecord(getById('barPlayPause').classList.contains('playing'));
  }
}
