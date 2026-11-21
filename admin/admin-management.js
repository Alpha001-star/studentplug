const managementClient = supabaseClient;

function managementElement(id) {
    return document.getElementById(id);
}

function managementText(tag, value) {
    const element = document.createElement(tag);
    element.textContent = value == null ? "" : String(value);
    return element;
}

function managementButton(label, action, className = "") {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = label;
    if (className) button.className = className;
    button.addEventListener("click", action);
    return button;
}

function managementMoney(kobo) {
    return new Intl.NumberFormat("en-NG", {
        style: "currency",
        currency: "NGN",
        maximumFractionDigits: 2
    }).format(Number(kobo || 0) / 100);
}

function managementDate(value) {
    return value ? new Date(value).toLocaleString("en-NG") : "-";
}

function setManagementMessage(element, message, isError = false) {
    element.textContent = message;
    element.style.color = isError ? "#d93025" : "#159447";
}

async function managementRPC(name, args) {
    const { data, error } = await managementClient.rpc(name, args);
    if (error) throw error;
    return data;
}

async function managementAction(body) {
    const { data, error } = await managementClient.functions.invoke(
        "admin-management",
        { body }
    );

    if (error) {
        throw new Error(data?.error || error.message || "Admin action failed.");
    }
    if (data?.error) throw new Error(data.error);
    return data;
}

async function verifyManagementAdmin() {
    const { data: { session }, error: sessionError } =
        await managementClient.auth.getSession();
    if (sessionError) throw sessionError;
    if (!session) return false;

    const { data: profile, error } = await managementClient
        .from("profiles")
        .select("role")
        .eq("id", session.user.id)
        .maybeSingle();

    if (error) throw error;
    return profile?.role === "admin";
}

async function loadPlatformFee() {
    const message = managementElement("feeMessage");
    try {
        const { data, error } = await managementClient
            .from("platform_settings")
            .select("setting_value")
            .eq("setting_key", "marketplace_fee_percent")
            .single();
        if (error) throw error;

        managementElement("platformFee").value = data.setting_value;
        setManagementMessage(
            message,
            `Current commission: ${data.setting_value}%.`
        );
    } catch (error) {
        console.error("Unable to load marketplace commission:", error);
        setManagementMessage(message, error.message, true);
    }
}

async function savePlatformFee() {
    const button = managementElement("savePlatformFee");
    const message = managementElement("feeMessage");
    const percentage = Number(managementElement("platformFee").value);
    button.disabled = true;

    try {
        await managementRPC("admin_update_platform_fee", {
            p_percentage: percentage
        });
        setManagementMessage(
            message,
            `Commission saved at ${percentage}%. New checkouts will use this rate.`
        );
    } catch (error) {
        console.error("Unable to save marketplace commission:", error);
        setManagementMessage(message, error.message, true);
    } finally {
        button.disabled = false;
    }
}

async function searchManagementUsers() {
    const results = managementElement("userManagementResults");
    const search = managementElement("userSearch").value.trim();
    results.replaceChildren();

    if (search.length < 2) {
        results.textContent = "Enter at least two characters.";
        return;
    }

    const pattern = `%${search}%`;
    const [names, emails] = await Promise.all([
        managementClient
            .from("profiles")
            .select("id, full_name, email, role")
            .ilike("full_name", pattern)
            .limit(15),
        managementClient
            .from("profiles")
            .select("id, full_name, email, role")
            .ilike("email", pattern)
            .limit(15)
    ]);

    const queryError = names.error || emails.error;
    if (queryError) {
        console.error("Unable to search accounts:", queryError);
        results.textContent = queryError.message;
        return;
    }

    const users = [...new Map(
        [...(names.data || []), ...(emails.data || [])]
            .map(user => [user.id, user])
    ).values()].slice(0, 15);

    if (!users.length) {
        results.textContent = "No users found.";
        return;
    }

    for (const user of users) {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", user.full_name || "Unnamed account"),
            managementText("small", user.email || "No email on profile"),
            managementText("small", `Role: ${user.role}`)
        );

        if (user.role === "admin") {
            item.appendChild(managementText("small", "Administrator account is protected."));
            results.appendChild(item);
            continue;
        }

        const { data: restriction, error } = await managementClient
            .from("account_restrictions")
            .select("is_active, suspended_until, reason")
            .eq("user_id", user.id)
            .maybeSingle();

        if (error) {
            console.error("Unable to load account restriction:", error);
            item.appendChild(managementText("small", error.message));
            results.appendChild(item);
            continue;
        }

        const currentlySuspended = Boolean(
            restriction?.is_active &&
            (!restriction.suspended_until ||
                new Date(restriction.suspended_until) > new Date())
        );

        if (currentlySuspended) {
            item.appendChild(
                managementText(
                    "small",
                    `Suspended: ${restriction.reason}${restriction.suspended_until
                        ? ` (until ${managementDate(restriction.suspended_until)})`
                        : " (indefinitely)"}`
                )
            );
            item.appendChild(
                managementButton("Restore Account", async event => {
                    if (!confirm("Restore this user's account?")) return;
                    const button = event.currentTarget;
                    button.disabled = true;
                    try {
                        await managementAction({
                            action: "restore_user",
                            user_id: user.id
                        });
                        await searchManagementUsers();
                    } catch (actionError) {
                        console.error("Unable to restore account:", actionError);
                        alert(actionError.message);
                        button.disabled = false;
                    }
                })
            );
        } else {
            item.appendChild(managementText("small", "Account active"));
            item.appendChild(
                managementButton("Suspend Account", async event => {
                    const reason = prompt("Why are you suspending this account?");
                    if (!reason?.trim()) return;

                    const duration = prompt(
                        "Suspension duration in days. Enter 0 for indefinite suspension."
                    );
                    if (duration === null) return;

                    const days = Number(duration);
                    if (!Number.isInteger(days) || days < 0 || days > 3650) {
                        alert("Enter a whole number from 0 to 3650 days.");
                        return;
                    }

                    const suspendedUntil = days === 0
                        ? null
                        : new Date(Date.now() + days * 86400000).toISOString();
                    const button = event.currentTarget;
                    button.disabled = true;

                    try {
                        await managementAction({
                            action: "suspend_user",
                            user_id: user.id,
                            reason: reason.trim(),
                            suspended_until: suspendedUntil
                        });
                        await searchManagementUsers();
                    } catch (actionError) {
                        console.error("Unable to suspend account:", actionError);
                        alert(actionError.message);
                        button.disabled = false;
                    }
                }, "danger-btn")
            );
        }

        results.appendChild(item);
    }
}

async function loadJobModeration() {
    const results = managementElement("jobModerationResults");
    results.replaceChildren();

    const { data: jobs, error } = await managementClient
        .from("jobs")
        .select("id, title, company_name, moderation_status, created_at")
        .in("moderation_status", ["pending", "under_review"])
        .order("created_at", { ascending: false })
        .limit(30);

    if (error) {
        console.error("Unable to load jobs for moderation:", error);
        results.textContent = error.message;
        return;
    }
    if (!jobs.length) {
        results.textContent = "No jobs require moderation.";
        return;
    }

    jobs.forEach(job => {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", job.title),
            managementText("small", job.company_name || "No company listed"),
            managementText("small", `Status: ${job.moderation_status}`),
            managementText("small", `Submitted: ${managementDate(job.created_at)}`)
        );
        item.append(
            managementButton("Approve", () => reviewManagementJob(job.id, "approved")),
            managementButton(
                "Investigate",
                () => reviewManagementJob(job.id, "under_review"),
                "secondary-btn"
            ),
            managementButton(
                "Reject",
                () => reviewManagementJob(job.id, "rejected"),
                "danger-btn"
            )
        );
        results.appendChild(item);
    });
}

async function reviewManagementJob(jobId, decision) {
    let note = null;
    if (decision !== "approved") {
        note = prompt("Add a moderation note (optional):");
        if (note === null) return;
    }

    try {
        await managementRPC("admin_review_job", {
            p_job_id: jobId,
            p_decision: decision,
            p_note: note
        });
        await loadJobModeration();
    } catch (error) {
        console.error("Unable to update job moderation:", error);
        alert(error.message);
    }
}

function appendReportActions(item, report) {
    item.append(
        managementButton("Investigating", () =>
            updateManagementReport(report.id, "investigating")
        ),
        managementButton("Resolve", () =>
            updateManagementReport(report.id, "resolved")
        ),
        managementButton(
            "Dismiss",
            () => updateManagementReport(report.id, "dismissed"),
            "secondary-btn"
        )
    );
}

async function loadManagementReports() {
    const results = managementElement("reportResults");
    results.replaceChildren();

    const { data: reports, error } = await managementClient
        .from("platform_reports")
        .select("id, target_type, target_id, reason, details, status, created_at")
        .in("status", ["open", "investigating"])
        .order("created_at", { ascending: false })
        .limit(30);

    if (error) {
        console.error("Unable to load reports:", error);
        results.textContent = error.message;
        return;
    }
    if (!reports.length) {
        results.textContent = "No open reports.";
        return;
    }

    reports.forEach(report => {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", `${report.target_type} report`),
            managementText("small", `Reason: ${report.reason}`),
            managementText("small", report.details || "No additional details"),
            managementText("small", `Status: ${report.status}`),
            managementText("small", `Submitted: ${managementDate(report.created_at)}`)
        );
        appendReportActions(item, report);
        results.appendChild(item);
    });
}

async function updateManagementReport(reportId, status) {
    const notes = prompt("Enter administrative notes (optional):");
    if (notes === null) return;

    try {
        await managementRPC("admin_resolve_report", {
            p_report_id: reportId,
            p_status: status,
            p_notes: notes
        });
        await loadManagementReports();
    } catch (error) {
        console.error("Unable to update report:", error);
        alert(error.message);
    }
}

async function loadManagementDisputes() {
    const results = managementElement("disputeResults");
    results.replaceChildren();

    const { data: disputes, error } = await managementClient
        .from("order_disputes")
        .select("id, order_id, reporter_id, reason, details, status, created_at")
        .in("status", ["open", "investigating"])
        .order("created_at", { ascending: false })
        .limit(30);

    if (error) {
        console.error("Unable to load disputes:", error);
        results.textContent = error.message;
        return;
    }
    if (!disputes.length) {
        results.textContent = "No open disputes.";
        return;
    }

    disputes.forEach(dispute => {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", `Order: ${dispute.order_id}`),
            managementText("small", `Reported by: ${dispute.reporter_id}`),
            managementText("small", `Reason: ${dispute.reason}`),
            managementText("small", dispute.details || "No additional details"),
            managementText("small", `Status: ${dispute.status}`),
            managementText("small", `Submitted: ${managementDate(dispute.created_at)}`)
        );
        item.append(
            managementButton("Investigating", () =>
                resolveManagementDispute(dispute.id, "investigating")
            ),
            managementButton("Resolve", () =>
                resolveManagementDispute(dispute.id, "resolved")
            ),
            managementButton(
                "Reject",
                () => resolveManagementDispute(dispute.id, "rejected"),
                "danger-btn"
            )
        );
        results.appendChild(item);
    });
}

async function resolveManagementDispute(disputeId, status) {
    const resolution = prompt("Enter the decision or investigation notes:");
    if (resolution === null || resolution.trim().length < 3) {
        if (resolution !== null) alert("Enter at least three characters.");
        return;
    }

    try {
        await managementRPC("admin_resolve_dispute", {
            p_dispute_id: disputeId,
            p_status: status,
            p_resolution: resolution.trim()
        });
        await loadManagementDisputes();
    } catch (error) {
        console.error("Unable to update dispute:", error);
        alert(error.message);
    }
}

async function loadVerificationRequests() {
    const results = managementElement("verificationResults");
    results.replaceChildren();

    const { data: requests, error } = await managementClient
        .from("verification_requests")
        .select("id, user_id, account_type, document_type, submitted_at")
        .eq("status", "pending")
        .order("submitted_at", { ascending: true })
        .limit(50);

    if (error) {
        console.error("Unable to load verification requests:", error);
        results.textContent =
            error.code === "PGRST205" || error.code === "42P01"
                ? "Verification is not configured in Supabase yet. Apply supabase/account-verification.sql, then reload."
                : error.message;
        return;
    }
    if (!requests.length) {
        results.textContent = "No account verification requests are waiting.";
        return;
    }

    const userIds = [...new Set(requests.map(request => request.user_id))];
    const { data: profiles, error: profilesError } = await managementClient
        .from("profiles")
        .select("id, full_name, email")
        .in("id", userIds);

    if (profilesError) {
        console.error("Unable to load verification applicant profiles:", profilesError);
        results.textContent = profilesError.message;
        return;
    }

    const profileById = new Map(
        (profiles || []).map(profile => [profile.id, profile])
    );

    requests.forEach(request => {
        const applicant = profileById.get(request.user_id);
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText(
                "strong",
                applicant?.full_name || applicant?.email || request.user_id
            ),
            managementText("small", applicant?.email || request.user_id),
            managementText("small", `Request: ${request.id}`),
            managementText("small", `Account: ${request.account_type}`),
            managementText("small", `Document: ${request.document_type.replace(/_/g, " ")}`),
            managementText("small", `Submitted: ${managementDate(request.submitted_at)}`)
        );

        const documentLink = document.createElement("a");
        documentLink.hidden = true;
        documentLink.target = "_blank";
        documentLink.rel = "noopener noreferrer";
        documentLink.textContent = "Open private document link";

        item.append(
            managementButton("Create document link", async event => {
                const button = event.currentTarget;
                button.disabled = true;
                try {
                    const response = await managementAction({
                        action: "get_verification_document",
                        request_id: request.id
                    });
                    documentLink.href = response.signed_url;
                    documentLink.hidden = false;
                } catch (error) {
                    console.error("Unable to create verification document link:", error);
                    alert(error.message);
                } finally {
                    button.disabled = false;
                }
            }, "secondary-btn"),
            documentLink,
            managementButton(
                "Approve",
                () => reviewVerificationRequest(request.id, "approved")
            ),
            managementButton(
                "Reject",
                () => reviewVerificationRequest(request.id, "rejected"),
                "danger-btn"
            )
        );
        results.appendChild(item);
    });
}

async function reviewVerificationRequest(requestId, decision) {
    const promptText = decision === "rejected"
        ? "Enter the reason for rejecting this request (at least 3 characters):"
        : "Add an optional review note:";
    const note = prompt(promptText);
    if (note === null) return;

    if (
        (decision === "rejected" && note.trim().length < 3) ||
        note.trim().length > 1000
    ) {
        alert(
            decision === "rejected"
                ? "Enter a rejection reason between 3 and 1000 characters."
                : "The review note must be 1000 characters or fewer."
        );
        return;
    }

    try {
        await managementAction({
            action: "review_verification",
            request_id: requestId,
            decision,
            admin_note: note.trim() || null
        });
        await loadVerificationRequests();
    } catch (error) {
        console.error("Unable to review verification request:", error);
        alert(error.message);
    }
}

async function loadMarketplacePayments() {
    const results = managementElement("marketplacePaymentResults");
    results.replaceChildren();

    const { data: payments, error } = await managementClient
        .from("service_order_payments")
        .select("order_id, payment_reference, gross_amount_kobo, commission_percent, commission_amount_kobo, seller_net_kobo, status, created_at")
        .order("created_at", { ascending: false })
        .limit(30);

    if (error) {
        console.error("Unable to load marketplace payments:", error);
        results.textContent = error.message;
        return;
    }
    if (!payments.length) {
        results.textContent = "No marketplace payments yet.";
        return;
    }

    payments.forEach(payment => {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", `Order ${payment.order_id}`),
            managementText("small", `Reference: ${payment.payment_reference}`),
            managementText("small", `Gross: ${managementMoney(payment.gross_amount_kobo)}`),
            managementText(
                "small",
                `Commission (${payment.commission_percent}%): ${managementMoney(payment.commission_amount_kobo)}`
            ),
            managementText("small", `Seller net: ${managementMoney(payment.seller_net_kobo)}`),
            managementText("small", `Status: ${payment.status}`),
            managementText("small", `Paid: ${managementDate(payment.created_at)}`)
        );
        results.appendChild(item);
    });
}

async function loadManagementAudit() {
    const results = managementElement("auditResults");
    results.replaceChildren();

    const { data: logs, error } = await managementClient
        .from("admin_audit_logs")
        .select("action, target_type, target_id, details, created_at")
        .order("created_at", { ascending: false })
        .limit(30);

    if (error) {
        console.error("Unable to load administrative activity:", error);
        results.textContent = error.message;
        return;
    }
    if (!logs.length) {
        results.textContent = "No administrative activity yet.";
        return;
    }

    logs.forEach(log => {
        const item = document.createElement("div");
        item.className = "management-item";
        item.append(
            managementText("strong", log.action),
            managementText("small", `${log.target_type || ""} ${log.target_id || ""}`.trim()),
            managementText("small", JSON.stringify(log.details || {})),
            managementText("small", managementDate(log.created_at))
        );
        results.appendChild(item);
    });
}

async function initializeManagementCentre() {
    try {
        if (!await verifyManagementAdmin()) return;

        managementElement("savePlatformFee")
            .addEventListener("click", savePlatformFee);
        managementElement("searchUsers")
            .addEventListener("click", searchManagementUsers);
        managementElement("refreshModeration")
            .addEventListener("click", loadJobModeration);
        managementElement("refreshReports")
            .addEventListener("click", loadManagementReports);
        managementElement("refreshDisputes")
            .addEventListener("click", loadManagementDisputes);
        managementElement("refreshVerifications")
            .addEventListener("click", loadVerificationRequests);
        managementElement("refreshMarketplacePayments")
            .addEventListener("click", loadMarketplacePayments);
        managementElement("refreshAudit")
            .addEventListener("click", loadManagementAudit);

        await Promise.all([
            loadPlatformFee(),
            loadVerificationRequests()
        ]);
    } catch (error) {
        console.error("Unable to initialize the Management Centre:", error);
        const message = managementElement("feeMessage");
        if (message) setManagementMessage(message, error.message, true);
    }
}

initializeManagementCentre();
