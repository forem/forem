function openOptionsMenu(callback) {
  cy.findByRole('button', { name: 'Following tag: tag0' })
    .closest('[data-tag-id]')
    .findByRole('button', { name: 'Options' })
    .as('option');
  cy.get('@option').should('have.attr', 'aria-haspopup', 'true');
  cy.get('@option').should('have.attr', 'aria-expanded', 'false');
  // Can't find a better way to get to the aria-controls attribute at the moment
  // Might be possible if we use pipe(click) with the helper method used in AdjustPostTags spec,
  // instead of the .then syntax... but skipping the linter may be safest of all.
  /* eslint-disable-next-line cypress/unsafe-to-chain-command */
  cy.get('@option')
    .click()
    .then(([button]) => {
      expect(button.getAttribute('aria-expanded')).to.equal('true');
      const dropdownId = button.getAttribute('aria-controls');

      cy.get(`#${dropdownId}`).within(callback);
    });
}

describe('Dashboard: Following Tags', () => {
  beforeEach(() => {
    cy.testSetup();
    cy.fixture('users/adminUser.json').as('user');

    cy.get('@user').then((user) => {
      cy.loginUser(user);
      cy.visit('/dashboard/following_tags');
      cy.findByRole('heading', { name: 'Dashboard » Following tags' });
      cy.get('.dashboard-nav [data-dashboard-count="following_tags"]').should(
        'contain',
        '5',
      );
    });
  });

  it('shows the correct number of tags on the page', () => {
    cy.get('.dashboard__tag__container').should('have.length', 5);
  });

  it('shows the appropriate buttons on the card', () => {
    cy.findByRole('button', { name: 'Following tag: tag0' });
    openOptionsMenu(() => {
      cy.findByRole('button', { name: 'Hide tag: tag0' }).click();
    });
  });

  it('unfollows a tag', () => {
    cy.get('.dashboard__tag__container').should('have.length', 5);

    cy.intercept('/follows').as('followsRequest');
    cy.findByRole('button', { name: 'Following tag: tag0' }).as(
      'followingButton',
    );

    cy.get('@followingButton').click();
    cy.wait('@followsRequest');

    // it removes the item from the 'Following tags' page
    cy.get('.dashboard__tag__container').should('have.length', 4);
    cy.findByRole('button', { name: 'Following tag: tag0' }).should(
      'not.exist',
    );

    // it decreases the count from the 'Following tags' nav item
    cy.get('.js-following-tags-link .c-indicator').as('followingTagsCount');
    cy.get('@followingTagsCount').should('contain', '4');
  });

  it('hides a tag', () => {
    cy.get('.dashboard__tag__container').should('have.length', 5);

    cy.intercept('/follows').as('followsRequest');
    openOptionsMenu(() => {
      cy.findByRole('button', { name: 'Hide tag: tag0' }).as('hideButton');
    });

    cy.get('@hideButton').click();
    cy.wait('@followsRequest');

    // it removes the item from the 'Following tags' page
    cy.get('.dashboard__tag__container').should('have.length', 4);
    cy.findByRole('button', { name: 'Following tag: tag0' }).should(
      'not.exist',
    );

    // it decreases the count from the 'Following tags' nav item
    cy.get('.js-following-tags-link .c-indicator').as('followingTagsCount');
    cy.get('@followingTagsCount').should('contain', '4');

    // it increases the count from the 'Hidden tags' nav item
    cy.get('.js-hidden-tags-link .c-indicator').as('hiddenTagsCount');
    cy.get('@hiddenTagsCount').should('contain', '6');
  });

  it('shows the number of posts published for a tag', () => {
    cy.findByRole('button', { name: 'Following tag: tag0' })
      .closest('[data-tag-id]')
      .should('contain', '0 posts');
    cy.findByRole('button', { name: 'Following tag: tag1' })
      .closest('[data-tag-id]')
      .should('contain', '1 post');
  });

  it('shows a modal when there is an error with hiding a tag', () => {
    cy.intercept('/follows', { statusCode: 500 }).as('followsRequest');

    openOptionsMenu(() => {
      cy.findByRole('button', { name: 'Hide tag: tag0' }).click();
    });
    cy.wait('@followsRequest');

    cy.findByTestId('modal-container').as('confirmationModal');

    cy.get('@confirmationModal')
      .findByText('Your hide action could not be updated due to a server error')
      .should('exist');
  });

  it('shows a modal when there is an error with following a tag', () => {
    cy.intercept('/follows', { statusCode: 500 }).as('followsRequest');
    cy.findByRole('button', { name: 'Following tag: tag0' }).as(
      'followingButton',
    );

    cy.get('@followingButton').click();
    cy.wait('@followsRequest');

    cy.findByTestId('modal-container').as('confirmationModal');

    cy.get('@confirmationModal')
      .findByText(
        'Your follow action could not be updated due to a server error',
      )
      .should('exist');
  });

  // TODO: add a test for the pagination
});
