document.addEventListener("click", async event => {
    const button = event.target.closest("[data-report-type][data-report-id]");
    if (!button || typeof supabaseClient === "undefined" || !supabaseClient) return;

    const targetType = button.dataset.reportType;
    const targetId = button.dataset.reportId;
    if (!["job", "service"].includes(targetType) || !targetId) return;

    const reason = prompt("Why are you reporting this listing?");
    if (reason === null) return;
    if (reason.trim().length < 3 || reason.trim().length > 100) {
        alert("Enter a reason between 3 and 100 characters.");
        return;
    }

    const details = prompt("Add any helpful details (optional):");
    if (details === null) return;
    if (details.length > 2000) {
        alert("Additional details must be 2000 characters or fewer.");
        return;
    }

    button.disabled = true;
    try {
        const { data: { user }, error: userError } = await supabaseClient.auth.getUser();
        if (userError) throw userError;
        if (!user) throw new Error("Sign in before reporting a listing.");

        const { error } = await supabaseClient
            .from("platform_reports")
            .insert({
                reporter_id: user.id,
                target_type: targetType,
                target_id: targetId,
                reason: reason.trim(),
                details: details.trim() || null
            });
        if (error) throw error;

        button.textContent = "Reported";
        alert("Thanks. Your report has been sent to the StudentPlug team.");
    } catch (error) {
        console.error("Unable to submit content report:", error);
        alert(error.message || "Unable to submit your report. Try again.");
        button.disabled = false;
    }
});
