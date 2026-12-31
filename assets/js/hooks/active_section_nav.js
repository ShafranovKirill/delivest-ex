export const ActiveSectionNav = {
  mounted() {
    this.resizeObserver = new ResizeObserver(() => this.revealActiveTab());
    this.resizeObserver.observe(this.el);
    this.revealActiveTab();
    this.anchorClick = (event) => {
      const link = event.target.closest('a[href^="#"]');
      if (!link || !this.el.contains(link)) return;
      const target = document.getElementById(decodeURIComponent(link.hash.slice(1)));
      if (target) requestAnimationFrame(() => target.focus({preventScroll: true}));
    };
    this.el.addEventListener('click', this.anchorClick);
  },
  updated() { this.revealActiveTab(); },
  destroyed() { this.resizeObserver.disconnect(); this.el.removeEventListener('click', this.anchorClick); },
  revealActiveTab() {
    const active = this.el.querySelector('[aria-current="page"], [aria-pressed="true"]');
    if (!active || !active.getClientRects().length) return;
    const left = active.getBoundingClientRect().left - this.el.getBoundingClientRect().left + this.el.scrollLeft;
    const right = left + active.offsetWidth;
    if (left < this.el.scrollLeft || right > this.el.scrollLeft + this.el.clientWidth) {
      this.el.scrollLeft = Math.max(0, left - (this.el.clientWidth - active.offsetWidth) / 2);
    }
    const context = this.el.closest('#staff-context-navigation');
    const container = this.el.closest('#main-sidebar')?.querySelector('nav') || context;
    if (container && (container !== context || getComputedStyle(container).position === 'fixed')) {
      const top = active.getBoundingClientRect().top - container.getBoundingClientRect().top + container.scrollTop;
      const bottom = top + active.offsetHeight;
      if (top < container.scrollTop || bottom > container.scrollTop + container.clientHeight) {
        container.scrollTop = Math.max(0, top - (container.clientHeight - active.offsetHeight) / 2);
      }
    }
  },
};
