(function () {
    const pageName = window.location.pathname.split("/").pop().toLowerCase();
    const activePage = {
        "order-details.html": "orders.html",
        "view-profile.html": "profile.html",
        "support-conversation.html": "support.html"
    }[pageName] || pageName;
    if (["index.html", "employer.html", "talent.html"].includes(pageName)) return;

    function decoratePageHeading() {
        const main = document.querySelector("main");
        if (!main) return;

        if (pageName === "verification.html") {
            const title = main.querySelector("#pageTitle");
            const description = title && title.nextElementSibling;
            if (title && description && description.matches("p")) {
                const heading = document.createElement("header");
                heading.className = "student-page-heading";
                title.parentNode.insertBefore(heading, title);
                heading.append(title, description);
            }
        }

        const headingCandidates = Array.from(document.body.querySelectorAll(
            "header, .page-header, .page-topbar, .topbar, .page-heading, .header, " +
            ".orders-header, .notification-header, .referral-header, .support-header, " +
            ".settings-header, .profile-header"
        ));
        let heading = headingCandidates.find(candidate =>
            candidate.querySelector("h1, h2, h3") && candidate.querySelector("p")
        );

        if (!heading) {
            const title = main.querySelector("h1");
            if (!title) return;
            heading = title.closest("header, section") || title.parentElement;
        }

        if (
            !heading ||
            heading === main ||
            (pageName === "messages.html" && heading.matches(".messages-topbar"))
        ) return;
        heading.classList.add("student-page-heading");
        if (heading.matches(".ambassador-hero, .profile-hero")) {
            heading.classList.add("student-page-heading-feature");
        }
    }

    function initializeStudentNavigation() {
        if (document.getElementById("studentSharedSidebar")) return;

        document.body.classList.add("student-navigation-enabled");
        if (pageName === "messages.html") {
            document.body.classList.add("student-messages-page");
        }
        decoratePageHeading();

        const header = document.createElement("div");
        header.className = "student-shared-header";

        const toggle = document.createElement("button");
        toggle.className = "student-shared-toggle";
        toggle.type = "button";
        toggle.setAttribute("aria-controls", "studentSharedSidebar");
        toggle.setAttribute("aria-expanded", "false");
        toggle.setAttribute("aria-label", "Open navigation menu");
        toggle.innerHTML = '<span></span><span></span><span></span>';

        const brand = document.createElement("a");
        brand.className = "student-shared-brand";
        brand.href = "index.html";
        brand.textContent = "StudentPlug";
        header.append(toggle, brand);

        const overlay = document.createElement("button");
        overlay.className = "student-shared-overlay";
        overlay.type = "button";
        overlay.setAttribute("aria-label", "Close navigation menu");
        overlay.setAttribute("aria-hidden", "true");

        const sidebar = document.createElement("aside");
        sidebar.className = "student-shared-sidebar";
        sidebar.id = "studentSharedSidebar";
        sidebar.setAttribute("aria-label", "Student navigation");
        sidebar.setAttribute("aria-hidden", "true");
        sidebar.inert = true;

        const sidebarHeader = document.createElement("div");
        sidebarHeader.className = "student-shared-sidebar-header";
        const sidebarBrand = document.createElement("a");
        sidebarBrand.href = "index.html";
        sidebarBrand.className = "student-shared-sidebar-brand";
        sidebarBrand.textContent = "StudentPlug";
        const closeButton = document.createElement("button");
        closeButton.type = "button";
        closeButton.className = "student-shared-close";
        closeButton.setAttribute("aria-label", "Close navigation menu");
        closeButton.textContent = "×";
        sidebarHeader.append(sidebarBrand, closeButton);
        sidebar.appendChild(sidebarHeader);

        const studentGroups = [
            {
                title: "MENU",
                links: [
                    ["🏠", "Overview", "index.html"],
                    ["🔎", "Discover Profiles", "talent.html"],
                    ["💼", "Find Jobs", "jobs.html"],
                    ["🏪", "Campus Hustle", "marketplace.html"],
                    ["🔖", "Saved Jobs", "saved-jobs.html"],
                    ["💚", "Saved Services", "saved-services.html"],
                    ["✨", "Sell Your Skills", "create-service.html"],
                    ["☷", "My Services", "my-services.html"],
                    ["⭐", "My Reviews", "my-reviews.html"],
                    ["🛡️", "Account Verification", "verification.html"],
                    ["📄", "My Applications", "my-applications.html"],
                    ["📦", "My Orders", "orders.html"],
                    ["⚖️", "My Disputes", "disputes.html"],
                    ["💬", "Messages", "messages.html"],
                    ["🔔", "Notifications", "notifications.html"],
                    ["❔", "Support Centre", "support.html"]
                ]
            },
            {
                title: "FINANCES",
                links: [
                    ["📈", "My Earnings", "wallet.html"],
                    ["👛", "Wallet", "wallet.html"]
                ]
            },
            {
                title: "ACCOUNT",
                links: [
                    ["👤", "My Profile", "profile.html"],
                    ["🪪", "Professional Profile", "professional-profile.html"],
                    ["⚙️", "Settings", "settings.html"],
                    ["🎁", "Refer & Earn", "referrals.html"],
                    ["🏆", "Referral Leaderboard", "referral-leaderboard.html"],
                    ["💰", "My Reward History", "reward-history.html"]
                ]
            },
            {
                title: "AMBASSADOR",
                links: [
                    ["🎓", "Campus Ambassador Programme", "ambassador-application.html"],
                    ["🏅", "Ambassador Dashboard", "ambassador-dashboard.html"],
                    ["🚀", "Campus Campaigns", "ambassador-campaigns.html"]
                ]
            }
        ];

        const employerGroups = [
            {
                title: "EMPLOYER MENU",
                links: [
                    ["🏠", "Overview", "employer.html"],
                    ["💼", "My Job Listings", "employer.html#myJobs"],
                    ["➕", "Post a Job", "employer.html#postJob"],
                    ["👥", "Applicants", "employer.html#applications"],
                    ["🎯", "Discover Profiles", "talent.html"],
                    ["🏪", "Services Marketplace", "marketplace.html"],
                    ["📦", "Orders", "orders.html"],
                    ["💬", "Messages", "messages.html"],
                    ["⚙️", "Settings", "settings.html"],
                    ["❔", "Support Centre", "support.html"]
                ]
            }
        ];

        const linksContainer = document.createElement("div");
        linksContainer.className = "student-shared-links";
        function renderGroups(groups) {
            linksContainer.replaceChildren();
            let activeLinkSet = false;
            groups.forEach(group => {
                const label = document.createElement("div");
                label.className = "student-shared-label";
                label.textContent = group.title;
                linksContainer.appendChild(label);

                const nav = document.createElement("nav");
                nav.setAttribute("aria-label", group.title);
                group.links.forEach(([icon, text, href]) => {
                    const link = document.createElement("a");
                    link.href = href;
                    link.className = "student-shared-link";
                    const iconElement = document.createElement("span");
                    iconElement.className = "student-shared-icon";
                    iconElement.setAttribute("aria-hidden", "true");
                    iconElement.textContent = icon;
                    const labelElement = document.createElement("span");
                    labelElement.textContent = text;
                    link.append(iconElement, labelElement);
                    if (
                        !activeLinkSet &&
                        href.toLowerCase().split("#")[0] === activePage
                    ) {
                        link.setAttribute("aria-current", "page");
                        activeLinkSet = true;
                    }
                    link.addEventListener("click", () => closeSidebar(false));
                    nav.appendChild(link);
                });
                linksContainer.appendChild(nav);
            });
        }
        renderGroups(studentGroups);
        sidebar.appendChild(linksContainer);

        const footer = document.createElement("div");
        footer.className = "student-shared-footer";
        const help = document.createElement("div");
        help.className = "student-shared-help";
        const helpTitle = document.createElement("strong");
        helpTitle.textContent = "Need Help?";
        const helpText = document.createElement("p");
        helpText.textContent = "We're here to help you get started.";
        const helpLink = document.createElement("a");
        helpLink.href = "support.html";
        helpLink.textContent = "Contact Support";
        help.append(helpTitle, helpText, helpLink);

        const logoutStatus = document.createElement("p");
        logoutStatus.className = "student-shared-logout-status";
        logoutStatus.setAttribute("role", "status");
        const logoutButton = document.createElement("button");
        logoutButton.type = "button";
        logoutButton.className = "student-shared-logout";
        logoutButton.textContent = "Log Out";
        logoutButton.addEventListener("click", async () => {
            let client = window.studentPlugSupabase || null;
            if (!client && typeof supabaseClient !== "undefined") {
                client = supabaseClient;
            }
            if (!client || !client.auth || typeof client.auth.signOut !== "function") {
                const error = new Error("The StudentPlug session is unavailable.");
                console.error("Unable to log out:", error);
                logoutStatus.textContent = error.message;
                return;
            }

            logoutButton.disabled = true;
            logoutStatus.textContent = "";
            try {
                const { error } = await client.auth.signOut();
                if (error) throw error;
                window.location.href = "../login.html";
            } catch (error) {
                console.error("Unable to log out:", error);
                logoutStatus.textContent = `Unable to log out: ${error.message}`;
                logoutButton.disabled = false;
            }
        });
        footer.append(help, logoutStatus, logoutButton);
        sidebar.appendChild(footer);

        document.body.prepend(header);
        document.body.append(overlay, sidebar);

        function applyAccountRole(role) {
            if (role !== "employer" && role !== "student") return;
            document.documentElement.dataset.accountRole = role;
            const isEmployer = role === "employer";
            sidebar.setAttribute("aria-label", isEmployer ? "Employer navigation" : "Student navigation");
            sidebarBrand.href = isEmployer ? "employer.html" : "index.html";
            brand.href = isEmployer ? "employer.html" : "index.html";
            renderGroups(isEmployer ? employerGroups : studentGroups);
        }

        document.addEventListener("studentplug-account-role", event => {
            applyAccountRole(event.detail?.role);
        });
        applyAccountRole(document.documentElement.dataset.accountRole);

        let previousBodyOverflow = "";
        function openSidebar() {
            previousBodyOverflow = document.body.style.overflow;
            sidebar.classList.add("is-open");
            overlay.classList.add("is-open");
            sidebar.inert = false;
            sidebar.setAttribute("aria-hidden", "false");
            overlay.setAttribute("aria-hidden", "false");
            toggle.setAttribute("aria-expanded", "true");
            toggle.setAttribute("aria-label", "Close navigation menu");
            document.body.style.overflow = "hidden";
            closeButton.focus();
        }

        function closeSidebar(restoreFocus) {
            sidebar.classList.remove("is-open");
            overlay.classList.remove("is-open");
            sidebar.inert = true;
            sidebar.setAttribute("aria-hidden", "true");
            overlay.setAttribute("aria-hidden", "true");
            toggle.setAttribute("aria-expanded", "false");
            toggle.setAttribute("aria-label", "Open navigation menu");
            document.body.style.overflow = previousBodyOverflow;
            if (restoreFocus) toggle.focus();
        }

        toggle.addEventListener("click", () => {
            if (sidebar.classList.contains("is-open")) {
                closeSidebar(true);
            } else {
                openSidebar();
            }
        });
        closeButton.addEventListener("click", () => closeSidebar(true));
        overlay.addEventListener("click", () => closeSidebar(true));
        document.addEventListener("keydown", event => {
            if (event.key === "Escape" && sidebar.classList.contains("is-open")) {
                closeSidebar(true);
            }
        });
        const desktopViewport = window.matchMedia("(min-width: 901px)");
        const handleViewportChange = event => {
            if (event.matches && sidebar.classList.contains("is-open")) closeSidebar();
        };
        if (typeof desktopViewport.addEventListener === "function") {
            desktopViewport.addEventListener("change", handleViewportChange);
        } else {
            desktopViewport.addListener(handleViewportChange);
        }
    }

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", initializeStudentNavigation, { once: true });
    } else {
        initializeStudentNavigation();
    }
})();
