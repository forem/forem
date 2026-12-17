import { waitFor } from '@testing-library/preact';
import { initializePodcastPlayback } from '../podcastPlayback';

const stateKey = 'media_playback_state_v3';
const savedState = () => JSON.parse(localStorage.getItem(stateKey));
const saveState = (state) =>
  localStorage.setItem(stateKey, JSON.stringify(state));
const localPlayback = {
  playbackName: 'one',
  podcast: 'show',
  playing: true,
  muted: false,
  volume: 1,
};

const episode = (slug, podcast = 'show', embed = true) => `
  <div class="${embed ? 'podcastliquidtag' : 'podcast-episode-container'}" data-meta='{"episodeName":"Episode ${slug}", "podcastName":"${podcast}"}'>
  <button class="${embed ? 'podcastliquidtag__record' : 'record-wrapper'}" data-episode="${slug}" data-podcast="${podcast}"></button>
  <div hidden class="hidden-audio" id="hidden-audio-${slug}" data-episode="${slug}" data-podcast="${podcast}">
    <audio id="audio" data-episode="${slug}" data-podcast="${podcast}" data-podcast-title="Show one">
      <source src="/episode.mp3">
    </audio>
    <img id="episode-profile-image" alt="Episode ${slug}" src="/cover.jpg">
    <input id="volumeslider">
    <span id="barPlayPause"></span><span id="animated-bars"></span>
    <span id="mutebutt"></span><span id="volumeindicator"><span id="volbutt"></span></span>
    <span id="bufferwrapper"></span><span id="speed"></span>
    <span id="closebutt"></span><span id="progressBar"></span>
    <span id="time"></span><span id="progress"></span><span id="buffer"></span>
  </div></div>`;

describe('podcast media controls', () => {
  let handlers;
  let playback;
  const media = HTMLMediaElement.prototype;
  const control = (id) => document.querySelector(`#audiocontent #${id}`);
  const waitForPlayback = () =>
    waitFor(() => expect(control('barPlayPause.playing')).toExist());

  function seekOneThird() {
    const clientX = 128 + (window.innerWidth - 133) / 3;
    control('bufferwrapper').dispatchEvent(
      new MouseEvent('click', { clientX }),
    );
  }

  async function play(slug = 'one', podcast = 'show') {
    const button = `button[data-episode="${slug}"][data-podcast="${podcast}"]`;
    document.querySelector(button).click();
    const audio = control('audio');
    audio.dispatchEvent(new Event('playing'));
    await waitForPlayback();
    return audio;
  }

  beforeEach(() => {
    handlers = {};
    navigator.mediaSession = {
      setActionHandler: jest.fn((action, handler) => {
        handlers[action] = handler;
      }),
    };
    window.MediaMetadata = jest.fn((data) => data);
    window.Forem = {
      audioInitialized: false,
      Runtime: { isNativeIOS: () => false, isNativeAndroid: () => false },
    };
    jest.spyOn(media, 'load').mockImplementation(() => {});
    playback = Promise.resolve();
    jest.spyOn(media, 'play').mockImplementation(function () {
      jest.spyOn(this, 'paused', 'get').mockReturnValue(false);
      return playback;
    });
    jest.spyOn(media, 'pause').mockImplementation(function () {
      jest.spyOn(this, 'paused', 'get').mockReturnValue(true);
    });
    document.body.innerHTML = `<div id="audiocontent"></div>
      ${episode('one')}${episode('two', 'show', false)}${episode('one', 'other')}`;
    initializePodcastPlayback();
  });

  afterEach(() => {
    control('closebutt')?.click();
    document.body.innerHTML = '';
    localStorage.clear();
    jest.restoreAllMocks();
    delete navigator.mediaSession;
    delete window.MediaMetadata;
    delete window.Forem;
    delete window.activeEpisode;
    delete window.activePodcast;
  });

  it('toggles once when the page and Liquid tag both initialize playback', async () => {
    initializePodcastPlayback();
    const audio = await play();
    expect(audio.play).toHaveBeenCalledTimes(1);
    expect(audio.pause).not.toHaveBeenCalled();
    expect(handlers.pause).toExist();
    document.querySelector('button').click();
    expect(audio.pause).toHaveBeenCalledTimes(1);
  });

  it('follows the active episode and releases controls when closed', async () => {
    expect(handlers).toEqual({});
    const previous = await play('two');
    expect(navigator.mediaSession.metadata).toEqual({
      title: 'Episode two',
      artist: 'Show one',
      artwork: [{ src: new URL('/cover.jpg', location.href).href }],
    });
    saveState({ ...localPlayback, currentTime: 5, muted: true });
    const current = await play();
    expect(current.currentTime).toBe(5);
    expect(current.muted).toBe(true);
    previous.dispatchEvent(new Event('error'));
    expect(navigator.mediaSession.metadata.title).toBe('Episode one');
    control('closebutt').click();
    expect(handlers.play).toBeNull();
    expect(navigator.mediaSession.metadata).toBeNull();
  });

  it('isolates equal episode slugs across shows on load, paused seek and switch', async () => {
    await play('two');
    const other = {
      ...localPlayback,
      podcast: 'other',
      playing: false,
      currentTime: 25,
      muted: true,
    };
    saveState(other);
    const audio = await play();
    expect(savedState()).toMatchObject({ ...localPlayback, currentTime: 0 });
    handlers.pause();
    saveState(other);
    Object.defineProperty(audio, 'duration', { value: 60 });
    handlers.seekto({ seekTime: 10 });
    expect(savedState()).toEqual(other);
    expect((await play('one', 'other')).currentTime).toBe(25);
  });

  it.each([0, 0.2])(
    'restores volume %s from a legacy player when reloading',
    async (volume) => {
      await play();
      saveState({ ...savedState(), podcast: undefined, volume });
      window.Forem.audioInitialized = false;
      initializePodcastPlayback();
      await waitForPlayback();
      expect(control('audio').volume).toBe(volume);
      expect(control('volumeslider').value).toBe(String(volume * 100));
      expect(savedState()).toMatchObject({ podcast: 'show', volume });
    },
  );

  it.each(['ended', 'error'])('releases the session on %s', async (event) => {
    const audio = await play();
    audio.dispatchEvent(new Event('pause'));
    expect(handlers.play).toExist();
    audio.dispatchEvent(new Event(event));
    expect(Object.values(handlers)).toEqual(Array(5).fill(null));
    expect(navigator.mediaSession.metadata).toBeNull();
  });

  it('releases controls when resume fails without an audio error event', async () => {
    const audio = await play();
    handlers.pause();
    audio.play.mockRejectedValue(new DOMException('Denied', 'NotAllowedError'));
    await handlers.play();
    expect(handlers.play).toBeNull();
    expect(navigator.mediaSession.metadata).toBeNull();
  });

  it.each(['resolve', 'reject'])(
    'stays paused after a pending play settles (%s)',
    async (settle) => {
      const audio = await play();
      handlers.pause();
      const pending = Promise.withResolvers();
      playback = pending.promise;
      const resume = handlers.play();
      handlers.pause();
      if (settle === 'reject') {
        pending.reject(new DOMException('Paused', 'AbortError'));
      } else {
        pending.resolve();
      }
      await resume;
      expect(audio.play).toHaveBeenCalledTimes(2);
      expect(savedState().playing).toBe(false);
      expect(document.querySelector('#barPlayPause.playing')).toBeNull();
    },
  );

  it.each([
    [0, 'two'],
    [15, 'two'],
    [0, 'one'],
    [15, 'one'],
  ])(
    'keeps a local seek to %i when another tab saves %s',
    async (currentTime, playbackName) => {
      const audio = await play();
      Object.defineProperty(audio, 'duration', { value: 60 });
      handlers.pause();
      const other = {
        ...localPlayback,
        playbackName,
        currentTime: 42,
        muted: true,
        volume: 0.2,
      };
      saveState(other);
      handlers.seekto({ seekTime: currentTime });
      expect(savedState()).toEqual(other);
      audio.dispatchEvent(new Event('timeupdate'));
      expect(savedState()).toEqual(other);
      await handlers.play();
      expect(audio.currentTime).toBe(currentTime);
      expect(savedState()).toMatchObject({ ...localPlayback, currentTime });
    },
  );

  it('checkpoints the playing episode with its own settings', async () => {
    const audio = await play();
    saveState({ playbackName: 'two', muted: true, volume: 0.2 });
    audio.currentTime = 20;
    audio.dispatchEvent(new Event('timeupdate'));
    expect(savedState()).toMatchObject({ ...localPlayback, currentTime: 20 });
  });

  it('seeks on the bar using the loaded duration while another tab plays', async () => {
    const audio = await play();
    Object.defineProperty(audio, 'duration', { value: 60 });
    handlers.pause();
    const other = { playbackName: 'two', duration: 120, playing: true };
    saveState(other);
    seekOneThird();
    expect(audio.currentTime).toBe(20);
    expect(control('time').textContent).toBe('00:20 / 01:00');
    expect(savedState()).toEqual(other);
  });

  it.each([false, true])(
    'toggles mute locally with native bridge %s',
    async (native) => {
      const bridge = jest.fn();
      if (native) window.Forem.Runtime.podcastMessage = bridge;
      const audio = await play();
      const other = { playbackName: 'two', muted: false };
      saveState(other);
      control('volbutt').click();
      expect(control('mutebutt.showing')).toExist();
      control('mutebutt').click();
      expect(control('mutebutt.hidden')).toExist();
      expect(audio.muted).toBe(false);
      if (native)
        expect(bridge).toHaveBeenLastCalledWith({
          action: 'muted',
          muted: 'false',
        });
      expect(savedState()).toEqual(other);
    },
  );

  it('seeks within bounds and resumes at the chosen time while paused', async () => {
    const audio = await play();
    handlers.seekforward({});
    expect(audio.currentTime).toBe(0);
    Object.defineProperty(audio, 'duration', { value: 60 });
    handlers.pause();
    expect(audio.pause).toHaveBeenCalledTimes(1);
    handlers.seekforward({});
    expect(audio.currentTime).toBe(15);
    handlers.seekbackward({ seekOffset: 20 });
    expect(audio.currentTime).toBe(0);
    handlers.seekto({ seekTime: 90 });
    expect(audio.currentTime).toBe(60);
    handlers.seekto({ seekTime: 30 });
    expect(savedState().currentTime).toBe(30);
    expect(control('time').textContent).toBe('00:30 / 01:00');
    await handlers.play();
    expect(audio.play).toHaveBeenCalledTimes(2);
    expect(audio.currentTime).toBe(30);
  });

  it('leaves playback available without the browser API', async () => {
    delete navigator.mediaSession;
    await play();
    expect(media.play).toHaveBeenCalledTimes(1);
    expect(handlers).toEqual({});
  });

  it('sends the selected embed metadata to the native player', async () => {
    const bridge = jest.fn();
    window.Forem.Runtime.podcastMessage = bridge;
    await play('one', 'other');
    expect(media.play).not.toHaveBeenCalled();
    expect(handlers).toEqual({});
    expect(bridge).toHaveBeenCalledWith(
      expect.objectContaining({ action: 'metadata', podcastName: 'other' }),
    );
  });

  it('resumes a paused native seek before the next tick', async () => {
    const bridge = jest.fn();
    window.Forem.Runtime.podcastMessage = bridge;
    await play();
    control('barPlayPause').click();
    saveState({ ...savedState(), duration: 60 });
    seekOneThird();
    control('barPlayPause').click();
    expect(bridge).toHaveBeenLastCalledWith(
      expect.objectContaining({ action: 'play', seconds: '20' }),
    );
  });

  it('hands off to another player even with partial action support', async () => {
    navigator.mediaSession.setActionHandler.mockImplementationOnce(() => {
      throw new Error('Unsupported');
    });
    await play();
    expect(handlers.seekforward).toExist();
    const video = document.body.appendChild(document.createElement('video'));
    video.dispatchEvent(new Event('playing'));
    expect(handlers.seekforward).toBeNull();
    expect(navigator.mediaSession.metadata).toBeNull();
  });
});
