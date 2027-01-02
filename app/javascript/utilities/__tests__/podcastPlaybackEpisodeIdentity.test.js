import { initializePodcastPlayback } from '../podcastPlayback';

function playerHtml(podcast, episode) {
  return `
    <audio id="audio" data-episode="${episode}" data-podcast="${podcast}">
      <source src="https://example.com/${podcast}/${episode}.mp3" type="audio/mpeg">
    </audio>
    <div id="progressBar">
      <span id="animated-bars"></span>
      <button id="barPlayPause"></button>
      <button id="mutebutt"></button>
      <button id="volbutt"></button>
      <div id="bufferwrapper"></div>
      <input id="volumeslider" type="range">
      <button id="speed" data-speed="1">1x</button>
      <button id="closebutt"></button>
    </div>`;
}

function recordHtml(podcast, episode, className = 'record-wrapper') {
  const containerClass =
    className === 'record-wrapper'
      ? 'podcast-episode-container'
      : 'podcastliquidtag';
  const metadata = JSON.stringify({
    podcastName: podcast,
    episodeName: episode,
  });
  return `
    <div class="${containerClass}" data-meta='${metadata}'>
    <button id="record-${episode}" class="${className}" data-episode="${episode}"
      data-podcast="${podcast}" aria-pressed="false"></button>
    <div class="hidden-audio" id="hidden-audio-${episode}" data-episode="${episode}"
      data-podcast="${podcast}">${playerHtml(podcast, episode)}</div>
    </div>`;
}

function activeAudio() {
  return document.querySelector('#audiocontent audio');
}

function savedState() {
  return JSON.parse(localStorage.getItem('media_playback_state_v3'));
}

function showPlayingEpisode(podcast, episode, pageHtml) {
  const html = playerHtml(podcast, episode);
  document.body.innerHTML = `<div id="audiocontent">${html}</div>${pageHtml}`;
  window.activeEpisode = episode;
  window.activePodcast = podcast;
  window.Forem.audioInitialized = true;
  localStorage.setItem(
    'media_playback_state_v3',
    JSON.stringify({
      html,
      currentTime: 37,
      duration: 100,
      playing: true,
      muted: false,
      volume: 1,
      playbackName: episode,
    }),
  );
  initializePodcastPlayback();
}

describe('podcast playback episode selection', () => {
  let load;
  let play;
  let pause;

  beforeEach(() => {
    jest.useFakeTimers();
    load = jest
      .spyOn(HTMLMediaElement.prototype, 'load')
      .mockImplementation(() => {});
    play = jest.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue();
    pause = jest
      .spyOn(HTMLMediaElement.prototype, 'pause')
      .mockImplementation(() => {});
    window.Forem = {
      Runtime: {
        isNativeIOS: () => false,
        isNativeAndroid: () => false,
      },
    };
    localStorage.removeItem('media_playback_state_v3');
  });

  afterEach(() => {
    jest.clearAllTimers();
    jest.useRealTimers();
    jest.restoreAllMocks();
    localStorage.removeItem('media_playback_state_v3');
    document.body.innerHTML = '';
    delete window.Forem;
    delete window.activeEpisode;
    delete window.activePodcast;
  });

  it('switches to an episode whose slug is a substring of the playing episode', async () => {
    showPlayingEpisode(
      'podcast',
      'episode-10',
      recordHtml('podcast', 'episode-1'),
    );

    document.getElementById('record-episode-1').click();
    await Promise.resolve();

    expect(activeAudio().dataset.episode).toBe('episode-1');
    expect(activeAudio().querySelector('source').src).toBe(
      'https://example.com/podcast/episode-1.mp3',
    );
    expect(play).toHaveBeenCalledTimes(1);
    expect(pause).not.toHaveBeenCalled();
    expect(savedState().currentTime).toBe(0);
    expect(savedState().playing).toBe(true);
  });

  it('switches to an identically named episode from a different podcast', async () => {
    showPlayingEpisode(
      'first-show',
      'introduction',
      recordHtml('second-show', 'introduction'),
    );
    const record = document.getElementById('record-introduction');

    expect(record.getAttribute('aria-pressed')).toBe('false');
    record.click();
    await Promise.resolve();

    expect(activeAudio().dataset.podcast).toBe('second-show');
    expect(activeAudio().querySelector('source').src).toBe(
      'https://example.com/second-show/introduction.mp3',
    );
    expect(play).toHaveBeenCalledTimes(1);
    expect(pause).not.toHaveBeenCalled();
    expect(savedState().currentTime).toBe(0);
    expect(savedState().playing).toBe(true);
  });

  it('selects the matching hidden player when an article embeds identically named episodes', async () => {
    showPlayingEpisode(
      'first-show',
      'introduction',
      recordHtml('first-show', 'introduction', 'podcastliquidtag__record') +
        recordHtml('second-show', 'introduction', 'podcastliquidtag__record'),
    );
    const records = document.querySelectorAll('.podcastliquidtag__record');

    records[1].click();
    await Promise.resolve();
    await Promise.resolve();

    expect(activeAudio().dataset.podcast).toBe('second-show');
    expect(records[0].getAttribute('aria-pressed')).toBe('false');
    expect(records[1].getAttribute('aria-pressed')).toBe('true');
  });

  it('toggles a playing episode without loading it again', () => {
    showPlayingEpisode('podcast', 'episode', recordHtml('podcast', 'episode'));
    const audio = activeAudio();

    document.getElementById('record-episode').click();

    expect(activeAudio()).toBe(audio);
    expect(pause).toHaveBeenCalledTimes(1);
    expect(load).not.toHaveBeenCalled();
    expect(play).not.toHaveBeenCalled();
    expect(savedState().currentTime).toBe(37);
    expect(savedState().playing).toBe(false);
  });

  it('resumes an episode restored from legacy saved player markup', async () => {
    showPlayingEpisode('podcast', 'episode', recordHtml('podcast', 'episode'));
    localStorage.setItem(
      'media_playback_state_v3',
      JSON.stringify({ ...savedState(), playing: false }),
    );
    window.Forem.audioInitialized = false;
    document.body.innerHTML = `<div id="audiocontent"></div>${recordHtml('podcast', 'episode')}`;
    initializePodcastPlayback();
    const audio = activeAudio();
    load.mockClear();

    document.getElementById('record-episode').click();
    await Promise.resolve();

    expect(activeAudio()).toBe(audio);
    expect(load).not.toHaveBeenCalled();
    expect(play).toHaveBeenCalledTimes(1);
    expect(savedState().currentTime).toBe(37);
    expect(savedState().playing).toBe(true);
  });

  it('updates a restored embedded episode on a page with its own podcast record', async () => {
    const embeddedRecord = recordHtml(
      'embedded-show',
      'episode',
      'podcastliquidtag__record',
    );
    showPlayingEpisode('embedded-show', 'episode', embeddedRecord);
    localStorage.setItem(
      'media_playback_state_v3',
      JSON.stringify({ ...savedState(), playing: false }),
    );
    window.Forem.audioInitialized = false;
    document.body.innerHTML = `<div id="audiocontent"></div>${recordHtml('page-show', 'episode')}${embeddedRecord}`;
    initializePodcastPlayback();
    const pageRecord = document.querySelector('.record-wrapper');
    const commentRecord = document.querySelector('.podcastliquidtag__record');

    document.getElementById('barPlayPause').click();
    await Promise.resolve();
    await Promise.resolve();

    expect(activeAudio().dataset.podcast).toBe('embedded-show');
    expect(play).toHaveBeenCalledTimes(1);
    expect(pageRecord.getAttribute('aria-pressed')).toBe('false');
    expect(commentRecord.getAttribute('aria-pressed')).toBe('true');
    expect(commentRecord.classList.contains('playing')).toBe(true);

    document.getElementById('barPlayPause').click();

    expect(commentRecord.getAttribute('aria-pressed')).toBe('false');
    expect(commentRecord.classList.contains('playing')).toBe(false);
  });

  it('loads the selected episode when the player has no active audio', async () => {
    document.body.innerHTML = `<div id="audiocontent"></div>${recordHtml('podcast', 'episode')}`;
    initializePodcastPlayback();
    load.mockClear();

    document.getElementById('record-episode').click();
    await Promise.resolve();

    expect(activeAudio().dataset.episode).toBe('episode');
    expect(window.Forem.audioInitialized).toBe(true);
    expect(load).toHaveBeenCalledTimes(1);
    expect(play).toHaveBeenCalledTimes(1);
    expect(savedState().playing).toBe(true);
  });

  it('selects the correct native playback metadata for an embedded episode', () => {
    window.Forem.Runtime.podcastMessage = jest.fn();
    showPlayingEpisode(
      'first-show',
      'introduction',
      recordHtml('first-show', 'introduction', 'podcastliquidtag__record') +
        recordHtml('second-show', 'introduction', 'podcastliquidtag__record'),
    );

    document.querySelectorAll('.podcastliquidtag__record')[1].click();

    expect(window.Forem.Runtime.podcastMessage).toHaveBeenCalledWith({
      action: 'metadata',
      episodeName: 'introduction',
      podcastName: 'second-show',
    });
    expect(window.Forem.Runtime.podcastMessage).toHaveBeenCalledWith({
      action: 'play',
      url: 'https://example.com/second-show/introduction.mp3',
      seconds: '0',
    });
  });
});
