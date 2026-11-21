window.setAccountAvatar = function (element, imageUrl, fallback, altText) {
    if (!element) return;

    const initials = String(fallback || "S").trim().charAt(0).toUpperCase() || "S";
    element.textContent = initials;

    if (typeof imageUrl !== "string" || !imageUrl.trim()) return;

    const image = document.createElement("img");
    image.src = imageUrl;
    image.alt = altText || "Profile picture";
    image.addEventListener("error", () => {
        element.textContent = initials;
    }, { once: true });
    element.replaceChildren(image);
};
