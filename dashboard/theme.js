(function () {
    const storageKey = "studentplug-theme";
    const currentScript = document.currentScript;
    const currentScriptUrl = currentScript && currentScript.src;

    function applyTheme(theme) {
        const resolved = theme === "dark" ? "dark" : "light";
        document.documentElement.dataset.theme = resolved;
        document.documentElement.style.colorScheme = resolved;
        let themeMeta = document.querySelector('meta[name="theme-color"]');
        if (!themeMeta) {
            themeMeta = document.createElement("meta");
            themeMeta.name = "theme-color";
            document.head.appendChild(themeMeta);
        }
        themeMeta.content = resolved === "dark" ? "#0d1512" : "#f3f7f5";
        window.dispatchEvent(new CustomEvent("studentplug-themechange", {
            detail: { theme: resolved }
        }));
    }

    function getPreferredTheme() {
        const saved = localStorage.getItem(storageKey);
        if (saved === "dark" || saved === "light") return saved;
        return window.matchMedia("(prefers-color-scheme: dark)").matches
            ? "dark"
            : "light";
    }

    const themeLinkId = "studentplug-theme-css";
    if (!document.getElementById(themeLinkId)) {
        const link = document.createElement("link");
        link.id = themeLinkId;
        link.rel = "stylesheet";
        link.href = currentScriptUrl
            ? new URL("theme.css", currentScriptUrl).href
            : "theme.css";
        document.head.appendChild(link);
    }

    applyTheme(getPreferredTheme());

    window.setStudentPlugTheme = function (theme) {
        const resolved = theme === "dark" ? "dark" : "light";
        localStorage.setItem(storageKey, resolved);
        applyTheme(resolved);
    };

    window.toggleStudentPlugTheme = function () {
        const next = document.documentElement.dataset.theme === "dark"
            ? "light"
            : "dark";
        window.setStudentPlugTheme(next);
        return next;
    };

    window.getStudentPlugTheme = function () {
        return document.documentElement.dataset.theme || getPreferredTheme();
    };

    const dashboardDirectory = currentScriptUrl
        ? new URL(".", currentScriptUrl).pathname
        : "";
    const pagePath = window.location.pathname;
    const pageName = pagePath.split("/").pop().toLowerCase();
    if (
        dashboardDirectory &&
        pagePath.indexOf(dashboardDirectory) === 0 &&
        !["index.html", "employer.html", "talent.html"].includes(pageName)
    ) {
        const navigationScript = document.createElement("script");
        navigationScript.src = new URL("student-navigation.js", currentScriptUrl).href;
        document.head.appendChild(navigationScript);
    }
})();
