import { h } from 'preact';
import { useLayoutEffect, useState } from 'preact/hooks';
import { render } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';
import '@testing-library/jest-dom';
import { axe } from 'jest-axe';
import { AiDisclosureModal } from '../AiDisclosureModal';

function renderDisclosure(onChange, onClose = jest.fn()) {
  const Editor = () => {
    const [value, setValue] = useState('not_disclosed');
    const [answered, setAnswered] = useState(false);
    return (
      <AiDisclosureModal
        isOpen
        answered={answered}
        currentValue={value}
        onClose={onClose}
        onChange={(event) => {
          onChange(event);
          setValue(event.target.value);
          setAnswered(true);
        }}
      />
    );
  };
  return render(<Editor />);
}

describe('<AiDisclosureModal />', () => {
  it('exposes one radio per choice and selects once when the card is clicked', async () => {
    const onChange = jest.fn();
    const { container, getAllByRole, getByRole, getByText } =
      renderDisclosure(onChange);

    expect(getAllByRole('radio')).toHaveLength(4);
    expect(await axe(container)).toHaveNoViolations();
    await userEvent.click(getByText('Assisted'));
    const choice = getByRole('radio', { name: 'Some AI (AI-assisted)' });
    expect(choice).toBeChecked();
    expect(choice).toHaveAccessibleDescription(/Written by a human/);
    expect(onChange).toHaveBeenCalledTimes(1);
    expect(onChange.mock.calls[0][0].target).toEqual({
      name: 'aiDisclosureLevel',
      value: 'some_ai',
    });
  });

  it('supports Enter and choosing not to disclose without closing the dialog', async () => {
    const onChange = jest.fn();
    const onClose = jest.fn();
    const { getByRole } = renderDisclosure(onChange, onClose);
    const choice = getByRole('radio', { name: 'No AI' });
    choice.focus();
    await userEvent.keyboard('{Enter}');
    expect(choice).toBeChecked();
    await userEvent.click(getByRole('radio', { name: 'Not disclosed' }));
    expect(choice).not.toBeChecked();
    expect(getByRole('radio', { name: 'Not disclosed' })).toBeChecked();
    expect(onChange.mock.calls[1][0].target.value).toBe('not_disclosed');
    expect(onClose).not.toHaveBeenCalled();
    await userEvent.click(getByRole('button', { name: 'Done' }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  it('shows the current editor value before paint, even when it changes rapidly', () => {
    const painted = [];
    const onClose = jest.fn();
    const Editor = ({ value }) => {
      useLayoutEffect(() => {
        painted.push(document.querySelector('input:checked')?.value);
      }, [value]);
      return (
        <AiDisclosureModal
          isOpen
          currentValue={value}
          onClose={onClose}
          onChange={jest.fn()}
        />
      );
    };

    const { rerender } = render(<Editor value="no_ai" />);
    rerender(<Editor value="some_ai" />);
    rerender(<Editor value="not_disclosed" />);
    expect(painted).toEqual(['no_ai', 'some_ai', undefined]);
  });
});
