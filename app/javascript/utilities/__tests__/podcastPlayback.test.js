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

function savePlayer(speed = 1) {
  window.localStorage.setItem(
    'media_playback_state_v3',
    JSON.stringify({
      html: playerHtml(speed),
      currentTime: 0,
      duration: 100,
      playing: false,
      muted: false,
      volume: 1,
      playbackName: 'episode',
    }),
  );
}

function initializePage() {
  document.body.innerHTML = '<div id="audiocontent"></div>';
  window.Forem.audioInitialized = false;
  initializePodcastPlayback();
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

  it('restores the rate encoded in an existing saved player for native playback', () => {
    savePlayer(2);
    const podcastMessage = jest.fn();
    window.Forem.Runtime.podcastMessage = podcastMessage;
    initializePage();

    expect(podcastMessage).toHaveBeenCalledWith({ action: 'rate', rate: '2' });
  });

  it('keeps the default rate when saved markup has no valid speed', () => {
    savePlayer('invalid');
    initializePage();

    expect(document.getElementById('audio').playbackRate).toBe(1);
  });
});
