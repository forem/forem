function visitAnalytics(userFixture) {
  cy.testSetup();
  cy.fixture(userFixture).then((user) => cy.loginUser(user));
  cy.visit('/dashboard/analytics');
  cy.get('[data-analytics-controls]');
}

describe('Analytics navigation', () => {
  beforeEach(() => visitAnalytics('users/articleEditorV1User.json'));

  it('should show Week view by default', () => {
    cy.findByRole('navigation', { name: 'Analytics period' }).within(() => {
      cy.findByRole('button', { name: 'Week' }).as('week');
      cy.findByRole('button', { name: 'Month' }).as('month');
      cy.findByRole('button', { name: 'Infinity' }).as('infinity');

      cy.get('@week').should('have.attr', 'aria-current', 'page');
      cy.get('@month').should('not.have.attr', 'aria-current');
      cy.get('@infinity').should('not.have.attr', 'aria-current');
    });
  });

  it('should switch tab to Month view', () => {
    cy.findByRole('navigation', { name: 'Analytics period' }).within(() => {
      cy.findByRole('button', { name: 'Month' }).as('month');
      cy.get('@month').should('not.have.attr', 'aria-current');
      cy.get('@month').click();
    });
    cy.findByRole('navigation', { name: 'Analytics period' })
      .findByRole('button', { name: 'Month' })
      .should('have.attr', 'aria-current', 'page');
  });

  it('should switch tab to Infinity view', () => {
    cy.findByRole('navigation', { name: 'Analytics period' }).within(() => {
      cy.findByRole('button', { name: 'Infinity' }).as('infinity');
      cy.get('@infinity').should('not.have.attr', 'aria-current');
      cy.get('@infinity').click();
    });
    cy.findByRole('navigation', { name: 'Analytics period' })
      .findByRole('button', { name: 'Infinity' })
      .should('have.attr', 'aria-current', 'page');
  });

  it('should hide organizations menu', () => {
    cy.get('[data-analytics-org-menu]').should('not.exist');
  });
});

describe('Analytics navigation for org admins', () => {
  beforeEach(() => visitAnalytics('users/adminUser.json'));

  it('should show organizations menu', () => {
    cy.findByRole('navigation', { name: 'Dashboards' }).findByText('Orgs');
  });

  it('should navigate to correct organization analytics dashboard', () => {
    cy.findByText('Orgs').click();
    cy.findByRole('link', { name: /Bachmanity/ }).click();

    cy.contains('h1', 'Analytics for Bachmanity');
  });
});
