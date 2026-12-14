export const ThemeToggle = {
  mounted() {
    this.el.checked = document.documentElement.getAttribute("data-theme") === "dark";

    this.el.addEventListener("change", (e) => {
      const theme = e.target.checked ? "dark" : "light";
      document.documentElement.setAttribute("data-theme", theme);
      document.documentElement.setAttribute("data-theme-source", "user");
      localStorage.setItem("phx:theme", theme);
    });
  },

  updated() {
    this.el.checked = document.documentElement.getAttribute("data-theme") === "dark";
  },
};
