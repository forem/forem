import { initializePodcastPlayback } from '../podcastPlayback';

function playerHtml(speed = 1) {
  return `
    <audio id="audio" data-episode="episode" data-podcast="podcast">
      <source src="https://example.com/episode.mp3" type="audio/mpeg">
    </audio>
    <div id="progressBar">
      <span id="animated-bars"></span>
      <button id="barPlayPause"></button>
      <button id="mutebutt"></button>
      <button id="volbutt"></button>
      <div id="bufferwrapper"></div>
      <input id="volumeslider" type="range">
      <button id="speed" data-speed="${speed}">${speed}x</button>
      <button id="closebutt"></button>
    </div>`;
}

function savePlayer(speed = 1, playing = false) {
  window.localStorage.setItem(
    'media_playback_state_v3',
    JSON.stringify({
      html: playerHtml(speed),
      currentTime: 23,
      duration: 100,
      playing,
      muted: false,
      volume: 1,
      playbackName: 'episode',
    }),
  );
}

function initializePage() {
  document.body.innerHTML = `
    <div id="audiocontent"></div>
    <div class="podcast-episode-container" data-meta='{"episodeName":"Episode","podcastName":"Podcast"}'>
      <button class="record-wrapper" id="record-episode" data-podcast="podcast" data-episode="episode"></button>
    </div>`;
  window.Forem.audioInitialized = false;
  initializePodcastPlayback();
}

function mockNativePlayback(platform = 'iOS') {
  const injectNativeMessage = jest.fn();
  window.Forem.Runtime.isNativeIOS = () => platform === 'iOS';
  window.Forem.Runtime.isNativeAndroid = () => platform === 'Android';
  window.ForemMobile = { injectNativeMessage };
  return injectNativeMessage;
}

describe('podcast playback restoration', () => {
  let load;

  beforeEach(() => {
    jest.useFakeTimers();
    load = jest
      .spyOn(HTMLMediaElement.prototype, 'load')
      .mockImplementation(() => {});
    window.Forem = {
      Runtime: {
        isNativeIOS: () => false,
        isNativeAndroid: () => false,
      },
    };
    window.localStorage.removeItem('media_playback_state_v3');
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    load.mockRestore();
    window.localStorage.removeItem('media_playback_state_v3');
    document.body.innerHTML = '';
    delete window.Forem;
    delete window.ForemMobile;
    delete window.activeEpisode;
    delete window.activePodcast;
  });

  it('restores the selected playback speed when the player is recreated', () => {
    savePlayer();
    initializePage();
    document.getElementById('speed').click();
    expect(document.getElementById('audio').playbackRate).toBe(1.5);

    initializePage();
    expect(document.getElementById('speed').textContent).toBe('1.5x');
    expect(document.getElementById('audio').playbackRate).toBe(1.5);
  });

  it('restores the saved rate on Android before an external resume', () => {
    savePlayer(2);
    const injectNativeMessage = mockNativePlayback('Android');
    initializePage();

    expect(injectNativeMessage.mock.calls).toEqual([
      ['podcast', { action: 'load', url: 'https://example.com/episode.mp3' }],
      ['podcast', { action: 'rate', rate: '2' }],
    ]);
  });

  it('sends speed changes to Android immediately while paused', () => {
    savePlayer();
    const injectNativeMessage = mockNativePlayback('Android');
    initializePage();
    injectNativeMessage.mockClear();

    document.getElementById('speed').click();

    expect(injectNativeMessage.mock.calls).toEqual([
      ['podcast', { action: 'rate', rate: '1.5' }],
    ]);
  });

  it.each([1, 2])(
    'defers the saved %sx rate on iOS when restoring a paused player',
    (speed) => {
      savePlayer(speed);
      const injectNativeMessage = mockNativePlayback();
      initializePage();

      expect(injectNativeMessage.mock.calls).toEqual([
        ['podcast', { action: 'load', url: 'https://example.com/episode.mp3' }],
      ]);
      expect(document.getElementById('speed').textContent).toBe(`${speed}x`);
    },
  );

  it('applies the native playback rate after resuming at the saved position', () => {
    savePlayer(2, true);
    const injectNativeMessage = mockNativePlayback();
    initializePage();

    expect(injectNativeMessage.mock.calls).toEqual([
      ['podcast', { action: 'load', url: 'https://example.com/episode.mp3' }],
      [
        'podcast',
        {
          action: 'play',
          url: 'https://example.com/episode.mp3',
          seconds: '23',
        },
      ],
      ['podcast', { action: 'rate', rate: '2' }],
    ]);
  });

  it('applies the saved native rate when the user plays a restored paused episode', async () => {
    savePlayer(2);
    const injectNativeMessage = mockNativePlayback();
    initializePage();
    injectNativeMessage.mockClear();

    document.getElementById('barPlayPause').click();
    await Promise.resolve();

    expect(injectNativeMessage.mock.calls.slice(-2)).toEqual([
      [
        'podcast',
        {
          action: 'play',
          url: 'https://example.com/episode.mp3',
          seconds: '23',
        },
      ],
      ['podcast', { action: 'rate', rate: '2' }],
    ]);
  });

  it('defers speed changes on paused iOS playback until play', async () => {
    savePlayer(1);
    const injectNativeMessage = mockNativePlayback();
    initializePage();
    injectNativeMessage.mockClear();

    document.getElementById('speed').click();
    expect(injectNativeMessage).not.toHaveBeenCalled();
    expect(document.getElementById('speed').textContent).toBe('1.5x');

    document.getElementById('barPlayPause').click();
    await Promise.resolve();

    expect(injectNativeMessage.mock.calls.slice(-2)).toEqual([
      [
        'podcast',
        {
          action: 'play',
          url: 'https://example.com/episode.mp3',
          seconds: '23',
        },
      ],
      ['podcast', { action: 'rate', rate: '1.5' }],
    ]);
  });

  it('applies a speed change immediately while native playback is playing', () => {
    savePlayer(1, true);
    const injectNativeMessage = mockNativePlayback();
    initializePage();
    injectNativeMessage.mockClear();

    document.getElementById('speed').click();

    expect(injectNativeMessage.mock.calls).toEqual([
      ['podcast', { action: 'rate', rate: '1.5' }],
    ]);
  });

  it('keeps the default rate when saved markup has no valid speed', () => {
    savePlayer('invalid');
    initializePage();

    expect(document.getElementById('audio').playbackRate).toBe(1);
  });
});
