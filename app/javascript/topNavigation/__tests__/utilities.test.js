// TODO: Once this is merged, PR up the removal of this and in other tests and move it to testSetup.js
import '@testing-library/jest-dom';
import { getByLabelText } from '@testing-library/dom';
import {
  closeHeaderMenu,
  closeMobileMenu,
  getInstantClick,
  initializeMemberMenu,
  initializeMobileMenu,
  setCurrentPageIconLink,
} from '../utilities';

// TODO: ★★★ These tests should be promoted to E2E tests once we have that in place. ★★★
describe('top navigation utilities', () => {
  beforeEach(() => {
    // Recreating the body element completely so as to remove any CSS classes
    // that were added to it.
    document.body = document.createElement('body');
  });

  describe('getInstantClick', () => {
    it('should fail if not found in the alloted time.', async () => {
      await expect(getInstantClick(50)).rejects.toEqual(
        new Error('Unable to resolve InstantClick'),
      );
    });

    it('should resolve InstantClick.', async () => {
      global.InstantClick = {};

      expect(await getInstantClick(50)).toEqual(InstantClick);

      delete global.InstantClick;
    });
  });

  describe('initializeMobileMenu', () => {
    it('should open the hamburger menu', () => {
      document.body.innerHTML = `
    <button aria-label="nav-button-left" class="c-btn c-btn--icon-alone radius-full js-hamburger-trigger mx-2">
      <svg><title>Navigation menu</title></svg>
    </button>
      `;

      const navButton = getByLabelText(document.body, 'nav-button-left');

      initializeMobileMenu([navButton], []);

      expect(document.body.dataset.leftNavState).toBeUndefined();
      navButton.click();
      expect(document.body.dataset.leftNavState).toEqual('open');
    });

    it('should close the hamburger menu', () => {
      document.body.innerHTML = `
    <button aria-label="nav-button-left" class="c-btn c-btn--icon-alone radius-full js-hamburger-trigger mx-2">
      <svg><title>Navigation menu</title></svg>
    </button>
      `;
      const navButton = getByLabelText(document.body, 'nav-button-left');

      initializeMobileMenu([navButton], []);

      expect(document.body.dataset.leftNavState).toBeUndefined();
      navButton.click();
      expect(document.body.dataset.leftNavState).toEqual('open');

      navButton.click();
      expect(document.body.dataset.leftNavState).toEqual('closed');
    });

    it('should close an open member menu when opening the hamburger menu', () => {
      document.body.innerHTML = `
        <button aria-label="nav-button-left" class="js-hamburger-trigger"></button>
        <div id="crayons-header__menu" class="showing" data-clicked="clicked">
          <button id="member-menu-button" aria-expanded="true"></button>
          <div class="crayons-header__menu__dropdown"></div>
        </div>
      `;

      const navButton = getByLabelText(document.body, 'nav-button-left');
      const memberMenu = document.getElementById('crayons-header__menu');
      const menuNavButton = document.getElementById('member-menu-button');

      initializeMobileMenu([navButton]);
      navButton.click();

      expect(document.body.dataset.leftNavState).toEqual('open');
      expect(memberMenu).not.toHaveClass('showing');
      expect(memberMenu.dataset.clicked).toBeUndefined();
      expect(menuNavButton).toHaveAttribute('aria-expanded', 'false');
    });
  });

  describe('closeMobileMenu', () => {
    it('closes the hamburger menu when open', () => {
      document.body.dataset.leftNavState = 'open';

      closeMobileMenu();

      expect(document.body.dataset.leftNavState).toEqual('closed');
    });

    it('leaves leftNavState untouched when not open', () => {
      closeMobileMenu();

      expect(document.body.dataset.leftNavState).toBeUndefined();
    });
  });

  describe('initializeMemberMenu', () => {
    beforeEach(() => {
      global.isTouchDevice = jest.fn(() => false);
    });

    afterEach(() => {
      delete global.isTouchDevice;
    });

    it('closes an open hamburger menu when opening the member menu', () => {
      document.body.dataset.leftNavState = 'open';
      document.body.innerHTML = `
        <div id="crayons-header__menu">
          <button id="member-menu-button" aria-expanded="false"></button>
          <div class="crayons-header__menu__dropdown">
            <a id="second-last-nav-link" href="/settings">Settings</a>
            <a id="last-nav-link" href="/signout_confirm">Sign Out</a>
          </div>
        </div>
      `;

      const memberMenu = document.getElementById('crayons-header__menu');
      const menuNavButton = document.getElementById('member-menu-button');

      initializeMemberMenu(memberMenu, menuNavButton);
      menuNavButton.click();

      expect(memberMenu).toHaveClass('showing');
      expect(document.body.dataset.leftNavState).toEqual('closed');
    });
  });

  describe('closeHeaderMenu', () => {
    it('clears menu open state and safely ignores missing elements', () => {
      expect(() => closeHeaderMenu(null, null)).not.toThrow();

      document.body.innerHTML = `
        <div id="crayons-header__menu" class="showing desktop" data-clicked="clicked">
          <button id="member-menu-button" aria-expanded="true"></button>
        </div>
      `;

      const memberMenu = document.getElementById('crayons-header__menu');
      const menuNavButton = document.getElementById('member-menu-button');

      closeHeaderMenu(memberMenu, menuNavButton);

      expect(memberMenu).not.toHaveClass('showing');
      expect(memberMenu).not.toHaveClass('desktop');
      expect(memberMenu.dataset.clicked).toBeUndefined();
      expect(menuNavButton).toHaveAttribute('aria-expanded', 'false');
    });
  });

  describe('setCurrentPageIconLink', () => {
    it('should set the current page icon', () => {
      document.body.innerHTML = `
        <a href="/notifications" id="notifications-link" class="c-link c-link--icon-alone c-link--block radius-full mx-1" aria-current="page" aria-label="Notifications"></a>
    `;

      const notificationsLink = getByLabelText(document.body, 'Notifications');

      const pageEntries = Object.entries({
        'page-1': notificationsLink,
      });

      setCurrentPageIconLink('page-1', pageEntries);

      expect(notificationsLink).toHaveAttribute('aria-current', 'page');
    });
  });
});
