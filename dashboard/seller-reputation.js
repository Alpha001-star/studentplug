(function () {
    function createSellerReputationComponent(reputation, isVerified, isAvailable) {
        const wrapper = document.createElement("section");
        wrapper.className = "seller-reputation";
        wrapper.setAttribute("aria-label", "Seller reputation");

        const heading = document.createElement("div");
        heading.className = "reputation-heading";

        const reviewCount = Number(reputation?.total_reviews || 0);
        const averageRating = Number(reputation?.average_rating);
        const hasReviews = Number.isFinite(reviewCount) && reviewCount > 0;
        const hasRating = Number.isFinite(averageRating);

        const level = document.createElement("span");
        level.className = "reputation-level";
        if (!isAvailable) {
            level.textContent = "Ratings unavailable";
        } else {
            level.textContent = hasReviews ? "Customer rated" : "New Seller";
        }
        heading.appendChild(level);

        if (isVerified) {
            const verified = document.createElement("span");
            verified.className = "verified-badge";
            verified.textContent = "✓ Verified";
            heading.appendChild(verified);
        }

        const score = document.createElement("div");
        score.className = "reputation-score";
        if (!isAvailable) {
            score.textContent = "Rating unavailable";
        } else if (hasReviews && hasRating) {
            score.textContent = `★ ${averageRating.toFixed(1)} / 5`;
        } else {
            score.textContent = hasReviews ? "Rating unavailable" : "Not rated yet";
        }

        const rating = document.createElement("div");
        rating.className = "reputation-rating";
        if (!isAvailable) {
            rating.textContent = "Seller ratings could not be loaded.";
        } else if (hasReviews) {
            const fiveStarCount = Number(reputation.five_star_reviews || 0);
            rating.textContent =
                `${reviewCount} review${reviewCount === 1 ? "" : "s"} · ` +
                `${fiveStarCount} five-star`;
        } else {
            rating.textContent = "No customer reviews yet";
        }

        wrapper.append(heading, score, rating);

        if (isAvailable && hasReviews && hasRating) {
            const progressBackground = document.createElement("div");
            progressBackground.className = "reputation-progress";
            progressBackground.setAttribute("role", "meter");
            progressBackground.setAttribute("aria-label", "Average seller rating");
            progressBackground.setAttribute("aria-valuemin", "0");
            progressBackground.setAttribute("aria-valuemax", "5");
            progressBackground.setAttribute(
                "aria-valuenow",
                String(averageRating)
            );

            const progress = document.createElement("div");
            progress.className = "reputation-progress-fill";
            const percent = Math.max(0, Math.min(100, averageRating / 5 * 100));
            progress.style.width = `${percent}%`;
            progressBackground.appendChild(progress);
            wrapper.appendChild(progressBackground);
        }

        return wrapper;
    }

    window.createSellerReputationComponent = createSellerReputationComponent;
})();
