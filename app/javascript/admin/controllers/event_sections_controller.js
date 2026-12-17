import { Controller } from '@hotwired/stimulus';

export default class EventSectionsController extends Controller {
  connect() {
    this.links = Array.from(this.element.querySelectorAll('a[href^="#"]'));
    this.update();
  }

  update() {
    if (!this.links.length) return;

    const edge = this.element.getBoundingClientRect().bottom + 24;
    const atEnd =
      window.scrollY + window.innerHeight >=
      document.documentElement.scrollHeight - 1;
    let current = this.links[0];
    this.links.forEach((link) => {
      const section = document.getElementById(link.hash.slice(1));
      if (section && section.getBoundingClientRect().top <= edge)
        current = link;
    });

    // Short sections near the end of the page can't scroll up to the sticky nav.
    if (atEnd) {
      current =
        this.links.find((link) => {
          if (link.hash !== window.location.hash) return false;
          const section = document.getElementById(link.hash.slice(1));
          return section && section.getBoundingClientRect().top >= edge - 48;
        }) || this.links[this.links.length - 1];
    }
    if (current === this.current) return;
    this.current?.removeAttribute('aria-current');
    this.current = current;
    current.setAttribute('aria-current', 'location');
    if (this.element.scrollWidth > this.element.clientWidth) {
      this.element.scrollLeft =
        current.offsetLeft -
        (this.element.clientWidth - current.offsetWidth) / 2;
    }
  }
}
