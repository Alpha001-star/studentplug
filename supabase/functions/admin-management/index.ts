import { createClient, type SupabaseClient } from "@supabase/supabase-js";

const corsHeaders = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info, x-supabase-api-version",
    "Access-Control-Allow-Methods": "POST, OPTIONS"
};

class HttpError extends Error {
    constructor(public status: number, message: string) {
        super(message);
    }
}

type JsonObject = Record<string, unknown>;

type ManagementDatabase = {
    public: {
        Tables: {
            profiles: {
                Row: { id: string; role: string };
                Insert: { id: string; role?: string };
                Update: { role?: string };
                Relationships: [];
            };
            verification_requests: {
                Row: {
                    id: string;
                    user_id: string;
                    account_type: string;
                    document_type: string;
                    document_path: string;
                    status: string;
                    submitted_at: string;
                };
                Insert: {
                    id?: string;
                    user_id: string;
                    account_type: string;
                    document_type: string;
                    document_path: string;
                    status?: string;
                };
                Update: { status?: string };
                Relationships: [];
            };
        };
        Views: Record<string, never>;
        Functions: {
            admin_suspend_user: {
                Args: {
                    p_user_id: string;
                    p_reason: string;
                    p_suspended_until: string | null;
                };
                Returns: undefined;
            };
            admin_restore_user: {
                Args: { p_user_id: string };
                Returns: undefined;
            };
            admin_review_verification_request: {
                Args: {
                    p_request_id: string;
                    p_decision: string;
                    p_admin_note: string | null;
                    p_admin_id: string;
                };
                Returns: string;
            };
        };
        Enums: Record<string, never>;
        CompositeTypes: Record<string, never>;
    };
};
type ManagementClient = SupabaseClient<ManagementDatabase, "public">;

function asObject(value: unknown): JsonObject | null {
    if (typeof value !== "object" || value === null || Array.isArray(value)) {
        return null;
    }
    return value as JsonObject;
}

function jsonResponse(
    body: unknown,
    status = 200,
    extraHeaders: Record<string, string> = {}
) {
    return new Response(JSON.stringify(body), {
        status,
        headers: {
            ...corsHeaders,
            "Content-Type": "application/json",
            ...extraHeaders
        }
    });
}

function requiredEnv(name: string) {
    const value = Deno.env.get(name);
    if (!value) {
        throw new HttpError(500, `Server configuration is missing ${name}.`);
    }
    return value;
}

function getDefaultApiKey(keySetEnv: string, legacyEnv: string) {
    const keySet = Deno.env.get(keySetEnv);
    if (keySet) {
        let parsed: unknown;
        try {
            parsed = JSON.parse(keySet);
        } catch {
            throw new HttpError(500, `Server configuration in ${keySetEnv} is invalid.`);
        }

        const defaultKey = asObject(parsed)?.default;
        if (typeof defaultKey === "string" && defaultKey) {
            return defaultKey;
        }
    }

    return requiredEnv(legacyEnv);
}

function getClients(request: Request): {
    userClient: ManagementClient;
    adminClient: ManagementClient;
} {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) {
        throw new HttpError(401, "Sign in as an administrator.");
    }

    const url = requiredEnv("SUPABASE_URL");
    const userClient = createClient<ManagementDatabase>(
        url,
        getDefaultApiKey("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY"),
        {
            auth: { autoRefreshToken: false, persistSession: false },
            global: { headers: { Authorization: authorization } }
        }
    );
    const adminClient = createClient<ManagementDatabase>(
        url,
        getDefaultApiKey("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY"),
        { auth: { autoRefreshToken: false, persistSession: false } }
    );
    return { userClient, adminClient };
}

async function requireAdmin(userClient: ManagementClient) {
    const { data: { user }, error: userError } = await userClient.auth.getUser();
    if (userError || !user) {
        throw new HttpError(401, "Your session is invalid or expired. Sign in again.");
    }

    const { data: profile, error } = await userClient
        .from("profiles")
        .select("role")
        .eq("id", user.id)
        .maybeSingle();

    if (error) {
        throw new HttpError(500, "Unable to verify administrator access.");
    }
    if (profile?.role !== "admin") {
        throw new HttpError(403, "Administrator access required.");
    }

    return user;
}

function validateUserId(value: unknown) {
    if (
        typeof value !== "string" ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)
    ) {
        throw new HttpError(400, "A valid user ID is required.");
    }
    return value;
}

async function suspendUser(
    userClient: ManagementClient,
    adminClient: ManagementClient,
    body: JsonObject
) {
    const userId = validateUserId(body.user_id);
    const reason = typeof body.reason === "string" ? body.reason.trim() : "";
    if (reason.length < 3 || reason.length > 500) {
        throw new HttpError(400, "Enter a suspension reason between 3 and 500 characters.");
    }

    let suspendedUntil: string | null = null;
    let banDuration = "876000h";
    if (body.suspended_until !== null) {
        if (typeof body.suspended_until !== "string") {
            throw new HttpError(400, "The suspension end time is invalid.");
        }
        const timestamp = Date.parse(body.suspended_until);
        const remainingSeconds = Math.ceil((timestamp - Date.now()) / 1000);
        if (
            !Number.isFinite(timestamp) ||
            remainingSeconds <= 0 ||
            remainingSeconds > 3650 * 24 * 60 * 60
        ) {
            throw new HttpError(400, "Suspension must end within the next 3650 days.");
        }
        suspendedUntil = new Date(timestamp).toISOString();
        banDuration = `${remainingSeconds}s`;
    }

    const { error: recordError } = await userClient.rpc("admin_suspend_user", {
        p_user_id: userId,
        p_reason: reason,
        p_suspended_until: suspendedUntil
    });
    if (recordError) throw new HttpError(400, recordError.message);

    const { error: banError } = await adminClient.auth.admin.updateUserById(
        userId,
        { ban_duration: banDuration }
    );

    if (banError) {
        const { error: rollbackError } = await userClient.rpc("admin_restore_user", {
            p_user_id: userId
        });
        if (rollbackError) {
            console.error("Auth suspension failed and restriction rollback failed:", rollbackError);
            throw new HttpError(
                500,
                "The Auth suspension failed and the restriction could not be rolled back. Contact support."
            );
        }
        throw new HttpError(502, `Unable to suspend the account in Auth: ${banError.message}`);
    }

    return { status: "suspended" };
}

async function restoreUser(
    userClient: ManagementClient,
    adminClient: ManagementClient,
    body: JsonObject
) {
    const userId = validateUserId(body.user_id);
    const { error: unbanError } = await adminClient.auth.admin.updateUserById(
        userId,
        { ban_duration: "0s" }
    );
    if (unbanError) {
        throw new HttpError(502, `Unable to restore the account in Auth: ${unbanError.message}`);
    }

    const { error } = await userClient.rpc("admin_restore_user", {
        p_user_id: userId
    });
    if (error) {
        throw new HttpError(
            500,
            `The Auth ban was cleared but the restriction could not be updated: ${error.message}`
        );
    }

    return { status: "restored" };
}

function validateRequestId(value: unknown) {
    if (
        typeof value !== "string" ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value)
    ) {
        throw new HttpError(400, "A valid verification request ID is required.");
    }
    return value;
}

async function reviewVerificationRequest(
    adminClient: ManagementClient,
    adminId: string,
    body: JsonObject
) {
    const requestId = validateRequestId(body.request_id);
    const decision = body.decision;
    if (decision !== "approved" && decision !== "rejected") {
        throw new HttpError(400, "Choose an approval or rejection decision.");
    }

    const note = typeof body.admin_note === "string" ? body.admin_note.trim() : "";
    if (note.length > 1000 || (decision === "rejected" && note.length < 3)) {
        throw new HttpError(
            400,
            decision === "rejected"
                ? "Enter a rejection reason between 3 and 1000 characters."
                : "The review note must be 1000 characters or fewer."
        );
    }

    const { data, error } = await adminClient.rpc(
        "admin_review_verification_request",
        {
            p_request_id: requestId,
            p_decision: decision,
            p_admin_note: note || null,
            p_admin_id: adminId
        }
    );
    if (error) throw new HttpError(400, error.message);

    return { status: data };
}

async function getVerificationDocument(
    adminClient: ManagementClient,
    body: JsonObject
) {
    const requestId = validateRequestId(body.request_id);
    const { data: request, error: requestError } = await adminClient
        .from("verification_requests")
        .select("document_path")
        .eq("id", requestId)
        .maybeSingle();

    if (requestError) {
        throw new HttpError(500, "Unable to load the verification document.");
    }
    if (!request) {
        throw new HttpError(404, "Verification request not found.");
    }

    const { data, error } = await adminClient.storage
        .from("verification-documents")
        .createSignedUrl(request.document_path, 300);
    if (error || !data) {
        throw new HttpError(502, "Unable to create a private document link.");
    }

    return { signed_url: data.signedUrl };
}

Deno.serve(async request => {
    if (request.method === "OPTIONS") {
        return new Response("ok", { headers: corsHeaders });
    }
    if (request.method !== "POST") {
        return jsonResponse({ error: "Method not allowed." }, 405);
    }

    try {
        let body: JsonObject | null;
        try {
            body = asObject(await request.json());
        } catch {
            throw new HttpError(400, "Request body must be valid JSON.");
        }
        if (!body) {
            throw new HttpError(400, "Request body must be a JSON object.");
        }

        const { userClient, adminClient } = getClients(request);
        const admin = await requireAdmin(userClient);

        if (body.action === "suspend_user") {
            return jsonResponse(
                await suspendUser(userClient, adminClient, body)
            );
        }
        if (body.action === "restore_user") {
            return jsonResponse(
                await restoreUser(userClient, adminClient, body)
            );
        }
        if (body.action === "review_verification") {
            return jsonResponse(
                await reviewVerificationRequest(adminClient, admin.id, body)
            );
        }
        if (body.action === "get_verification_document") {
            return jsonResponse(
                await getVerificationDocument(adminClient, body),
                200,
                { "Cache-Control": "no-store" }
            );
        }

        throw new HttpError(400, "Unsupported admin action.");
    } catch (error) {
        console.error("Admin management function error:", error);
        const status = error instanceof HttpError ? error.status : 500;
        const message = error instanceof HttpError ? error.message : "Admin action failed.";
        return jsonResponse({ error: message }, status);
    }
});
