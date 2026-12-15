describe('Dashboard navigation', () => {
  beforeEach(() => {
    cy.testSetup();
    cy.fixture('users/articleEditorV1User.json').then((user) => {
      cy.loginUser(user);
    });
    cy.visit('/dashboard');
    cy.get('.dashboard-summary[aria-busy="false"]');
  });

  const sections = [
    ['Followers', '/dashboard/user_followers'],
    ['Following tags', '/dashboard/following_tags'],
    ['Following users', '/dashboard/following_users'],
    ['Following orgs', '/dashboard/following_organizations'],
    ['Hidden tags', '/dashboard/hidden_tags'],
  ];

  it('keeps the desktop links and mobile destinations in sync', () => {
    cy.findByRole('heading', { name: 'Posts' });
    cy.get('.dashboard-nav [aria-current="page"]')
      .should('have.length', 1)
      .and('have.attr', 'href', '/dashboard');

    sections.forEach(([label, url]) => {
      cy.get(`.dashboard-nav a[href="${url}"]`)
        .should('contain', label)
        .and('not.have.attr', 'aria-current');
      cy.get(`#mobile_nav_dashboard option[value="${url}"]`).should(
        'contain',
        label,
      );
    });
  });

  it('opens the author series page outside dashboard navigation', () => {
    cy.get('.dashboard-nav')
      .findByRole('link', { name: /Series/ })
      .click();
    cy.location('pathname').should('eq', '/article_editor_v1_user/series');
    cy.get('.dashboard-nav').should('not.exist');
  });

  sections.forEach(([label, url]) => {
    it(`opens ${label} and selects the same section in both menus`, () => {
      cy.get(`.dashboard-nav a[href="${url}"]`).click();
      cy.findByRole('heading', { name: `Dashboard » ${label}` });
      cy.location('pathname').should('eq', url);
      cy.get('.dashboard-nav [aria-current="page"]')
        .should('have.length', 1)
        .and('have.attr', 'href', url);
      cy.get('#mobile_nav_dashboard').should('have.value', url);
    });
  });

  it('preserves the existing podcast dashboard URL', () => {
    cy.visit('/dashboard/following_podcasts');
    cy.findByRole('heading', { name: 'Dashboard » Following podcasts' });
  });
});
