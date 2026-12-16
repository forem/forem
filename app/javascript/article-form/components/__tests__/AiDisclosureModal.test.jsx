import { h } from 'preact';
import { render } from '@testing-library/preact';
import { userEvent } from '@testing-library/user-event';
import '@testing-library/jest-dom';
import { axe } from 'jest-axe';
import { AiDisclosureModal } from '../AiDisclosureModal';

describe('<AiDisclosureModal />', () => {
  it('exposes one radio per choice and selects once when the card is clicked', async () => {
    const onChange = jest.fn();
    const { container, getAllByRole, getByRole, getByText } = render(
      <AiDisclosureModal isOpen onClose={jest.fn()} onChange={onChange} />,
    );

    expect(getAllByRole('radio')).toHaveLength(3);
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

  it('supports Enter and clearing a selection without closing the dialog', async () => {
    const onChange = jest.fn();
    const onClose = jest.fn();
    const { getByRole } = render(
      <AiDisclosureModal isOpen onClose={onClose} onChange={onChange} />,
    );
    const choice = getByRole('radio', { name: 'No AI' });
    choice.focus();
    await userEvent.keyboard('{Enter}');
    expect(choice).toBeChecked();
    await userEvent.click(getByRole('button', { name: 'Clear selection' }));
    expect(choice).not.toBeChecked();
    expect(onChange.mock.calls[1][0].target.value).toBe('not_disclosed');
    expect(onClose).not.toHaveBeenCalled();
    await userEvent.click(getByRole('button', { name: 'Done' }));
    expect(onClose).toHaveBeenCalledTimes(1);
  });
});
