// Regression fixture: must trigger no-raw-smooth-scroll
export function badScroll(el: HTMLElement) {
  el.scrollTo({ top: 100, behavior: 'smooth' });
}
