import { h } from 'preact';
import { fireEvent, render, waitFor } from '@testing-library/preact';
import { axe } from 'jest-axe';
import { ColorPicker } from '@crayons';

describe('<ColorPicker />', () => {
  it('should have no a11y violations when rendered', async () => {
    const { container } = render(
      <ColorPicker
        id="color-picker"
        buttonLabelText="Choose a color"
        inputProps={{ 'aria-label': 'Choose a color' }}
      />,
    );

    const results = await axe(container);
    expect(results).toHaveNoViolations();
  });

  it('should render', () => {
    const { container } = render(
      <ColorPicker
        id="color-picker"
        buttonLabelText="Choose a color"
        inputProps={{ 'aria-label': 'Choose a color' }}
      />,
    );
    expect(container.innerHTML).toMatchSnapshot();
  });

  it('should render with a default value', () => {
    const { container } = render(
      <ColorPicker
        id="color-picker"
        buttonLabelText="Choose a color"
        defaultValue="#ababab"
        inputProps={{ 'aria-label': 'Choose a color' }}
      />,
    );
    expect(container.innerHTML).toMatchSnapshot();
  });

  it('converts 3 char hex codes to full 6 chars on blur', async () => {
    const changeHandler = jest.fn();

    const { getByRole } = render(
      <ColorPicker
        id="color-picker"
        buttonLabelText="Choose a color"
        defaultValue="#0B6"
        inputProps={{ 'aria-label': 'Choose a color' }}
        onChange={changeHandler}
      />,
    );

    const input = getByRole('textbox', { name: 'Choose a color' });
    input.focus();
    input.blur();

    await waitFor(() => expect(changeHandler).toHaveBeenCalledWith('#00BB66'));
  });

  it('exposes aria-valuenow on the saturation slider and ignores non-primary mouse clicks', () => {
    const changeHandler = jest.fn();

    const { getByRole } = render(
      <ColorPicker
        id="color-picker"
        buttonLabelText="Choose a color"
        defaultValue="#1abc9c"
        inputProps={{ 'aria-label': 'Choose a color' }}
        onChange={changeHandler}
      />,
    );

    const saturationSlider = getByRole('slider', { name: 'Color' });
    expect(saturationSlider.getAttribute('aria-valuenow')).toBe('86');

    fireEvent.mouseDown(saturationSlider, { button: 2 });
    expect(changeHandler).not.toHaveBeenCalled();
  });
});
