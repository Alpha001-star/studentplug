import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Access-Control-Allow-Methods": "POST, OPTIONS"
};

class HttpError extends Error {
    constructor(public status: number, message: string) {
        super(message);
    }
}

class DeliveryError extends Error {
    constructor(message: string, public retryable = true) {
        super(message);
    }
}

type JsonObject = Record<string, unknown>;

type EmailNotification = {
    id: string;
    recipient_email: string;
    recipient_name: string | null;
    subject: string;
    template_id: number | null;
    template_params: JsonObject;
    html_content: string | null;
    text_content: string | null;
    attempt_count: number;
    max_attempts: number;
};

function asObject(value: unknown): JsonObject | null {
    if (typeof value !== "object" || value === null || Array.isArray(value)) {
        return null;
    }
    return value as JsonObject;
}

function jsonResponse(body: unknown, status = 200) {
    return new Response(JSON.stringify(body), {
        status,
        headers: {
            ...corsHeaders,
            "Content-Type": "application/json"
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

function getServiceRoleKey() {
    const keySet = Deno.env.get("SUPABASE_SECRET_KEYS");
    if (keySet) {
        let parsed: unknown;
        try {
            parsed = JSON.parse(keySet);
        } catch {
            throw new HttpError(500, "Supabase server key configuration is invalid.");
        }

        const defaultKey = asObject(parsed)?.default;
        if (typeof defaultKey === "string" && defaultKey) {
            return defaultKey;
        }
    }

    return requiredEnv("SUPABASE_SERVICE_ROLE_KEY");
}

function getServiceClient(serviceRoleKey: string) {
    return createClient(requiredEnv("SUPABASE_URL"), serviceRoleKey, {
        auth: { autoRefreshToken: false, persistSession: false }
    });
}

function getBatchSize(value: unknown) {
    if (value === undefined) return 10;
    if (typeof value !== "number" || !Number.isInteger(value) || value < 1 || value > 10) {
        throw new HttpError(400, "batch_size must be an integer from 1 to 10.");
    }
    return value;
}

async function sendWithBrevo(
    email: EmailNotification,
    apiKey: string,
    senderEmail: string,
    senderName: string
) {
    if (
        email.template_id === null &&
        !email.html_content?.trim() &&
        !email.text_content?.trim()
    ) {
        throw new DeliveryError("Email has no template or content.", false);
    }

    const payload: JsonObject = {
        sender: { email: senderEmail, name: senderName },
        to: [{
            email: email.recipient_email,
            ...(email.recipient_name ? { name: email.recipient_name } : {})
        }],
        subject: email.subject
    };

    if (email.template_id !== null) {
        payload.templateId = email.template_id;
        payload.params = email.template_params;
    } else {
        if (email.html_content !== null) {
            payload.htmlContent = email.html_content;
        }
        if (email.text_content !== null) {
            payload.textContent = email.text_content;
        }
    }

    const response = await fetch("https://api.brevo.com/v3/smtp/email", {
        method: "POST",
        headers: {
            "api-key": apiKey,
            "Content-Type": "application/json",
            Accept: "application/json"
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(10000)
    });

    let responseData: JsonObject = {};
    const responseText = await response.text();
    if (responseText) {
        try {
            responseData = asObject(JSON.parse(responseText)) || {};
        } catch {
            if (response.ok) {
                throw new DeliveryError("Brevo returned an unreadable response.");
            }
        }
    }

    if (!response.ok) {
        const retryable = response.status === 429 || response.status >= 500;
        throw new DeliveryError(`Brevo rejected the email (HTTP ${response.status}).`, retryable);
    }

    return typeof responseData.messageId === "string" ? responseData.messageId : null;
}

async function updateDeliveryFailure(
    client: ReturnType<typeof getServiceClient>,
    email: EmailNotification,
    error: unknown
) {
    const errorMessage = error instanceof Error ? error.message : "Unknown delivery error.";
    const retryable = !(error instanceof DeliveryError) || error.retryable;
    const shouldRetry = retryable && email.attempt_count < email.max_attempts;
    const retryDelayMs = Math.min(
        60 * 60 * 1000,
        60 * 1000 * 2 ** Math.min(Math.max(email.attempt_count - 1, 0), 6)
    );

    const { data: updated, error: updateError } = await client
        .from("email_notifications")
        .update({
            status: shouldRetry ? "queued" : "failed",
            scheduled_at: shouldRetry
                ? new Date(Date.now() + retryDelayMs).toISOString()
                : undefined,
            lock_expires_at: null,
            last_error: errorMessage.slice(0, 2000),
            updated_at: new Date().toISOString()
        })
        .eq("id", email.id)
        .eq("status", "processing")
        .select("id")
        .maybeSingle();

    if (updateError || !updated) {
        throw new Error(`Could not record delivery failure for queue item ${email.id}.`);
    }
    return shouldRetry;
}

Deno.serve(async request => {
    if (request.method === "OPTIONS") {
        return new Response("ok", { headers: corsHeaders });
    }
    if (request.method !== "POST") {
        return jsonResponse({ error: "Method not allowed." }, 405);
    }

    try {
        const serviceRoleKey = getServiceRoleKey();
        if (request.headers.get("Authorization") !== `Bearer ${serviceRoleKey}`) {
            throw new HttpError(401, "Service authorization is required.");
        }

        const apiKey = requiredEnv("BREVO_API_KEY");
        const senderEmail = requiredEnv("BREVO_SENDER_EMAIL");
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(senderEmail)) {
            throw new HttpError(500, "BREVO_SENDER_EMAIL is not a valid email address.");
        }
        const senderName = Deno.env.get("BREVO_SENDER_NAME") || "StudentPlug";

        const rawBody = await request.text();
        let body: JsonObject = {};
        if (rawBody.trim()) {
            try {
                const parsedBody = asObject(JSON.parse(rawBody));
                if (!parsedBody) {
                    throw new HttpError(400, "Request body must be a JSON object.");
                }
                body = parsedBody;
            } catch (error) {
                if (error instanceof HttpError) throw error;
                throw new HttpError(400, "Request body must be valid JSON.");
            }
        }

        const batchSize = getBatchSize(body.batch_size);
        const client = getServiceClient(serviceRoleKey);
        const { data, error } = await client.rpc("claim_email_notifications", {
            p_batch_size: batchSize
        });
        if (error) {
            console.error("Could not claim queued email notifications:", error.message);
            throw new HttpError(500, "Could not claim queued email notifications.");
        }

        const emails = (data || []) as EmailNotification[];
        let sent = 0;
        let retried = 0;
        let failed = 0;

        for (const email of emails) {
            try {
                const messageId = await sendWithBrevo(
                    email,
                    apiKey,
                    senderEmail,
                    senderName
                );
                const { data: updated, error: updateError } = await client
                    .from("email_notifications")
                    .update({
                        status: "sent",
                        sent_at: new Date().toISOString(),
                        provider_message_id: messageId,
                        lock_expires_at: null,
                        last_error: null,
                        updated_at: new Date().toISOString()
                    })
                    .eq("id", email.id)
                    .eq("status", "processing")
                    .select("id")
                    .maybeSingle();

                if (updateError || !updated) {
                    throw new Error(`Could not record successful delivery for queue item ${email.id}.`);
                }
                sent += 1;
            } catch (error) {
                try {
                    if (await updateDeliveryFailure(client, email, error)) {
                        retried += 1;
                    } else {
                        failed += 1;
                    }
                } catch (updateError) {
                    console.error(
                        "Could not record email delivery result:",
                        email.id,
                        updateError
                    );
                    failed += 1;
                }
            }
        }

        return jsonResponse({
            processed: emails.length,
            sent,
            retried,
            failed
        });
    } catch (error) {
        if (error instanceof HttpError) {
            return jsonResponse({ error: error.message }, error.status);
        }
        console.error("Email notification worker failed:", error);
        return jsonResponse({ error: "Email notification worker failed." }, 500);
    }
});
