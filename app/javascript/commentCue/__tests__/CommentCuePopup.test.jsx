import { h } from 'preact';
import { axe } from 'jest-axe';
import '@testing-library/jest-dom';
import { render, fireEvent } from '@testing-library/preact';
import { CommentCuePopup } from '../CommentCuePopup';

function renderPopup(overrides = {}) {
  const onDismiss = overrides.onDismiss || jest.fn();
  const result = render(
    <CommentCuePopup
      message="Jump in!"
      closeLabel="Dismiss"
      onDismiss={onDismiss}
      {...overrides}
    />,
  );
  return { ...result, onDismiss };
}

function finishLeaveAnimation(container) {
  const popup = container.querySelector('.comment-cue-popup--leaving');
  if (popup)
    fireEvent(popup, animationEvent('animationend', 'comment-cue-popup-out'));
}

function animationEvent(type, animationName) {
  const event = new Event(type);
  Object.defineProperty(event, 'animationName', { value: animationName });
  return event;
}

describe('CommentCuePopup', () => {
  afterEach(() => {
    document.body.innerHTML = '';
  });

  it('renders the popup with the message', () => {
    const { getByText, getByLabelText } = renderPopup();
    expect(getByText('Jump in!')).toBeInTheDocument();
    expect(getByLabelText('Dismiss')).toBeInTheDocument();
  });

  it('has no a11y violations', async () => {
    const { container } = renderPopup();
    const results = await axe(container);
    expect(results).toHaveNoViolations();
  });

  it('calls onDismiss after the leave animation when the close button is clicked', () => {
    const { getByLabelText, container, onDismiss } = renderPopup();
    fireEvent.click(getByLabelText('Dismiss'));
    expect(onDismiss).not.toHaveBeenCalled();
    finishLeaveAnimation(container);
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });

  it('dismisses without an animation when reduced motion is enabled', () => {
    const originalMatchMedia = window.matchMedia;
    window.matchMedia = jest.fn().mockReturnValue({ matches: true });
    try {
      const { getByLabelText, onDismiss } = renderPopup();
      fireEvent.click(getByLabelText('Dismiss'));
      expect(onDismiss).toHaveBeenCalledTimes(1);
    } finally {
      window.matchMedia = originalMatchMedia;
    }
  });

  it('dismisses once when the leave animation is cancelled', () => {
    const { getByLabelText, container, onDismiss } = renderPopup();
    fireEvent.click(getByLabelText('Dismiss'));
    const popup = container.querySelector('.comment-cue-popup--leaving');
    fireEvent(popup, animationEvent('animationcancel', 'comment-cue-popup-out'));
    expect(onDismiss).toHaveBeenCalledTimes(1);
    finishLeaveAnimation(container);
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });

  it('ignores cancellation of the entrance animation while dismissing', () => {
    const { getByLabelText, container, onDismiss } = renderPopup();
    fireEvent.click(getByLabelText('Dismiss'));
    const popup = container.querySelector('.comment-cue-popup--leaving');
    fireEvent(popup, animationEvent('animationcancel', 'comment-cue-popup-in'));
    expect(onDismiss).not.toHaveBeenCalled();
    finishLeaveAnimation(container);
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });

  it('calls onDismiss after the leave animation when Escape is pressed', () => {
    const { container, onDismiss } = renderPopup();
    fireEvent.keyDown(document, { key: 'Escape' });
    expect(onDismiss).not.toHaveBeenCalled();
    finishLeaveAnimation(container);
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });

  it('calls onDismiss after the leave animation on click outside the popup', () => {
    const outside = document.createElement('div');
    document.body.appendChild(outside);
    const { container, onDismiss } = renderPopup();
    fireEvent.mouseDown(outside);
    expect(onDismiss).not.toHaveBeenCalled();
    finishLeaveAnimation(container);
    expect(onDismiss).toHaveBeenCalledTimes(1);
  });
});
