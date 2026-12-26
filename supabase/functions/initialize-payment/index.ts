import { createClient } from "@supabase/supabase-js";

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

function getPaystackSecret() {
    const secret = requiredEnv("PAYSTACK_SECRET_KEY");
    if (!secret.startsWith("sk_test_") && !secret.startsWith("sk_live_")) {
        throw new HttpError(500, "Configure a valid Paystack secret key.");
    }
    return secret;
}

function getAdminClient() {
    return createClient(
        requiredEnv("SUPABASE_URL"),
        getDefaultApiKey("SUPABASE_SECRET_KEYS", "SUPABASE_SERVICE_ROLE_KEY"),
        { auth: { autoRefreshToken: false, persistSession: false } }
    );
}

async function getAuthenticatedUser(request: Request) {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) {
        throw new HttpError(401, "Sign in before starting or verifying a payment.");
    }

    const userClient = createClient(
        requiredEnv("SUPABASE_URL"),
        getDefaultApiKey("SUPABASE_PUBLISHABLE_KEYS", "SUPABASE_ANON_KEY"),
        {
            auth: { autoRefreshToken: false, persistSession: false },
            global: { headers: { Authorization: authorization } }
        }
    );
    const { data, error } = await userClient.auth.getUser();
    if (error || !data.user) {
        throw new HttpError(401, "Your session is invalid or expired. Sign in again.");
    }

    return data.user;
}

async function parseResponse(response: Response) {
    let value: unknown;
    try {
        value = await response.json();
    } catch {
        throw new HttpError(502, "Paystack returned an unreadable response.");
    }
    const result = asObject(value);
    if (!result) {
        throw new HttpError(502, "Paystack returned an unreadable response.");
    }
    return result;
}

function validateCallbackUrl(value: unknown, request: Request) {
    if (typeof value !== "string") {
        throw new HttpError(400, "A payment callback URL is required.");
    }

    let callback: URL;
    try {
        callback = new URL(value);
    } catch {
        throw new HttpError(400, "The wallet callback URL is invalid.");
    }

    const requestOrigin = request.headers.get("Origin");
    if (
        !requestOrigin ||
        requestOrigin === "null" ||
        callback.origin !== requestOrigin ||
        !["http:", "https:"].includes(callback.protocol) ||
        !(
            callback.pathname.endsWith("/dashboard/wallet.html") ||
            callback.pathname.endsWith("/dashboard/services.html")
        )
    ) {
        throw new HttpError(400, "Open the wallet or services marketplace from a web server before paying.");
    }

    callback.search = "";
    callback.hash = "";
    return callback.toString();
}

function validateTransaction(transactionValue: unknown, reference: string, userId: string, email: string) {
    const transaction = asObject(transactionValue);
    const metadata = asObject(transaction?.metadata);
    const customer = asObject(transaction?.customer);
    const amount = transaction?.amount;
    if (
        !transaction ||
        !metadata ||
        !customer ||
        transaction.status !== "success" ||
        transaction.reference !== reference ||
        typeof amount !== "number" ||
        !Number.isSafeInteger(amount) ||
        amount < 10000 ||
        transaction.currency !== "NGN" ||
        metadata?.user_id !== userId ||
        metadata?.payment_type !== "wallet_deposit" ||
        typeof customer.email !== "string" ||
        customer.email.toLowerCase() !== email.toLowerCase()
    ) {
        throw new HttpError(400, "Paystack has not confirmed a valid wallet deposit.");
    }
    return amount;
}

async function creditWallet(userId: string, reference: string, amountKobo: number) {
    const { data, error } = await getAdminClient().rpc("credit_paystack_wallet_deposit", {
        p_user_id: userId,
        p_reference: reference,
        p_amount_kobo: amountKobo
    });

    if (error) {
        console.error("Verified payment could not be credited:", error);
        throw new HttpError(500, "Payment was verified but the wallet could not be updated. Retry or contact support.");
    }

    if (typeof data !== "boolean") {
        throw new HttpError(500, "Wallet deposit confirmation returned an invalid result.");
    }
    return data === false;
}

async function verifyTransaction(reference: string, userId: string, email: string) {
    if (!/^SP-[a-zA-Z0-9-]{1,90}$/.test(reference)) {
        throw new HttpError(400, "The Paystack reference is invalid.");
    }

    const secret = getPaystackSecret();
    const response = await fetch(
        `https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`,
        { headers: { Authorization: `Bearer ${secret}`, Accept: "application/json" } }
    );
    const result = await parseResponse(response);
    if (!response.ok || result.status !== true) {
        throw new HttpError(502, "Unable to verify this payment with Paystack.");
    }

    const amountKobo = validateTransaction(result.data, reference, userId, email);
    const alreadyCredited = await creditWallet(userId, reference, amountKobo);
    return {
        status: "success",
        already_credited: alreadyCredited,
        reference,
        amount_kobo: amountKobo
    };
}

function validateServiceOrderTransaction(
    transactionValue: unknown,
    reference: string,
    userId: string,
    buyerEmail: string
) {
    const transaction = asObject(transactionValue);
    const metadata = asObject(transaction?.metadata);
    const customer = asObject(transaction?.customer);
    const amount = transaction?.amount;
    if (
        !transaction ||
        !metadata ||
        !customer ||
        transaction.status !== "success" ||
        transaction.reference !== reference ||
        typeof amount !== "number" ||
        !Number.isSafeInteger(amount) ||
        amount < 10000 ||
        transaction.currency !== "NGN" ||
        metadata.user_id !== userId ||
        metadata.payment_type !== "service_order_payment" ||
        typeof customer.email !== "string" ||
        customer.email.toLowerCase() !== buyerEmail.toLowerCase()
    ) {
        throw new HttpError(400, "Paystack has not confirmed a valid service-order payment.");
    }
    return amount;
}

async function getServiceOrderIntent(reference: string) {
    const { data, error } = await getAdminClient()
        .from("service_order_payment_intents")
        .select("buyer_id, buyer_email")
        .eq("payment_reference", reference)
        .maybeSingle();

    if (error || !data) {
        throw new HttpError(400, "This service-order payment reference is not recognized.");
    }
    return data;
}

async function recordServiceOrderPayment(reference: string, buyerId: string, amountKobo: number) {
    const { data, error } = await getAdminClient().rpc("record_service_order_payment", {
        p_reference: reference,
        p_buyer_id: buyerId,
        p_amount_kobo: amountKobo
    });

    if (error) {
        console.error("Verified service payment could not be recorded:", error);
        throw new HttpError(500, "Payment was verified but the order could not be created. Contact support.");
    }

    const result = asObject(data);
    if (typeof result?.order_id !== "string") {
        throw new HttpError(500, "Service payment confirmation returned an invalid result.");
    }
    return result;
}

async function verifyServiceOrderPayment(reference: string, userId: string) {
    if (!/^SP-[a-zA-Z0-9-]{1,90}$/.test(reference)) {
        throw new HttpError(400, "The Paystack reference is invalid.");
    }

    const intent = await getServiceOrderIntent(reference);
    if (intent.buyer_id !== userId) {
        throw new HttpError(403, "This payment belongs to a different account.");
    }

    const response = await fetch(
        `https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`,
        { headers: { Authorization: `Bearer ${getPaystackSecret()}`, Accept: "application/json" } }
    );
    const result = await parseResponse(response);
    if (!response.ok || result.status !== true) {
        throw new HttpError(502, "Unable to verify this service-order payment with Paystack.");
    }

    const amountKobo = validateServiceOrderTransaction(
        result.data,
        reference,
        userId,
        intent.buyer_email
    );
    const payment = await recordServiceOrderPayment(reference, userId, amountKobo);
    return {
        status: "success",
        order_id: payment.order_id,
        already_recorded: payment.already_recorded === true,
        reference,
        amount_kobo: amountKobo
    };
}

async function initializeServiceOrderPayment(
    request: Request,
    user: { id: string; email?: string },
    body: JsonObject
) {
    if (!user.email) {
        throw new HttpError(400, "Your account needs an email address to make a payment.");
    }

    const serviceId = body.service_id;
    const requirements = body.requirements;
    if (
        typeof serviceId !== "string" ||
        !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(serviceId) ||
        typeof requirements !== "string" ||
        requirements.trim().length < 10 ||
        requirements.trim().length > 10000
    ) {
        throw new HttpError(400, "Choose a service and describe your order requirements.");
    }

    const callbackUrl = validateCallbackUrl(body.callback_url, request);
    const reference = `SP-${crypto.randomUUID()}`;
    const { data: intentValue, error: intentError } = await getAdminClient().rpc(
        "create_service_order_payment_intent",
        {
            p_service_id: serviceId,
            p_buyer_id: user.id,
            p_buyer_email: user.email,
            p_requirements: requirements.trim(),
            p_reference: reference
        }
    );
    if (intentError) {
        throw new HttpError(400, intentError.message);
    }

    const intent = asObject(intentValue);
    const amountKobo = intent?.amount_kobo;
    if (
        typeof amountKobo !== "number" ||
        !Number.isSafeInteger(amountKobo) ||
        amountKobo < 10000
    ) {
        throw new HttpError(500, "Service checkout returned an invalid amount.");
    }

    const response = await fetch("https://api.paystack.co/transaction/initialize", {
        method: "POST",
        headers: {
            Authorization: `Bearer ${getPaystackSecret()}`,
            "Content-Type": "application/json",
            Accept: "application/json"
        },
        body: JSON.stringify({
            email: user.email,
            amount: amountKobo,
            currency: "NGN",
            reference,
            callback_url: callbackUrl,
            metadata: {
                user_id: user.id,
                payment_type: "service_order_payment"
            }
        })
    });
    const result = await parseResponse(response);
    const resultData = asObject(result.data);
    if (
        !response.ok ||
        result.status !== true ||
        typeof resultData?.authorization_url !== "string"
    ) {
        console.error("Paystack service checkout initialization failed:", result);
        throw new HttpError(502, "Paystack could not start service checkout. Try again.");
    }

    return {
        authorization_url: resultData.authorization_url,
        reference
    };
}

async function verifyWebhookSignature(body: string, signature: string) {
    const key = await crypto.subtle.importKey(
        "raw",
        new TextEncoder().encode(getPaystackSecret()),
        { name: "HMAC", hash: "SHA-512" },
        false,
        ["sign"]
    );
    const digest = new Uint8Array(
        await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body))
    );
    const expected = Array.from(digest, byte => byte.toString(16).padStart(2, "0")).join("");

    if (signature.length !== expected.length) return false;
    let difference = 0;
    for (let index = 0; index < expected.length; index += 1) {
        difference |= expected.charCodeAt(index) ^ signature.charCodeAt(index);
    }
    return difference === 0;
}

Deno.serve(async request => {
    if (request.method === "OPTIONS") {
        return new Response("ok", { headers: corsHeaders });
    }
    if (request.method !== "POST") {
        return jsonResponse({ error: "Method not allowed." }, 405);
    }

    try {
        const rawBody = await request.text();
        let body: JsonObject | null;
        try {
            body = asObject(JSON.parse(rawBody));
        } catch {
            throw new HttpError(400, "Request body must be valid JSON.");
        }
        if (!body) {
            throw new HttpError(400, "Request body must be a JSON object.");
        }

        if (body.event) {
            if (body.event !== "charge.success") {
                return jsonResponse({ received: true });
            }

            const signature = request.headers.get("x-paystack-signature") || "";
            if (!await verifyWebhookSignature(rawBody, signature)) {
                throw new HttpError(401, "Paystack webhook signature is invalid.");
            }

            const transaction = asObject(body.data);
            const metadata = asObject(transaction?.metadata);
            const customer = asObject(transaction?.customer);
            const userId = metadata?.user_id;
            const email = customer?.email;
            const reference = transaction?.reference;
            if (
                typeof userId !== "string" ||
                typeof email !== "string" ||
                typeof reference !== "string" ||
                !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(userId)
            ) {
                throw new HttpError(400, "Paystack webhook is missing required payment details.");
            }

            if (metadata?.payment_type === "wallet_deposit") {
                const amountKobo = validateTransaction(transaction, reference, userId, email);
                await creditWallet(userId, reference, amountKobo);
            } else if (metadata?.payment_type === "service_order_payment") {
                const intent = await getServiceOrderIntent(reference);
                if (intent.buyer_id !== userId) {
                    throw new HttpError(400, "Paystack webhook buyer does not match the payment intent.");
                }
                const amountKobo = validateServiceOrderTransaction(
                    transaction,
                    reference,
                    userId,
                    intent.buyer_email
                );
                await recordServiceOrderPayment(reference, userId, amountKobo);
            }
            return jsonResponse({ received: true });
        }

        const user = await getAuthenticatedUser(request);
        if (!user.email) {
            throw new HttpError(400, "Your account needs an email address to make a payment.");
        }

        if (body.action === "initialize") {
            const amountKobo = body.amount_kobo;
            if (typeof amountKobo !== "number" || !Number.isSafeInteger(amountKobo) || amountKobo < 10000) {
                throw new HttpError(400, "Minimum deposit is ₦100.");
            }

            const callbackUrl = validateCallbackUrl(body.callback_url, request);
            const reference = `SP-${crypto.randomUUID()}`;
            const response = await fetch("https://api.paystack.co/transaction/initialize", {
                method: "POST",
                headers: {
                    Authorization: `Bearer ${getPaystackSecret()}`,
                    "Content-Type": "application/json",
                    Accept: "application/json"
                },
                body: JSON.stringify({
                    email: user.email,
                    amount: amountKobo,
                    currency: "NGN",
                    reference,
                    callback_url: callbackUrl,
                    metadata: {
                        user_id: user.id,
                        payment_type: "wallet_deposit"
                    }
                })
            });
            const result = await parseResponse(response);
            const resultData = asObject(result.data);
            if (
                !response.ok ||
                result.status !== true ||
                typeof resultData?.authorization_url !== "string"
            ) {
                console.error("Paystack initialization failed:", result);
                throw new HttpError(502, "Paystack could not start the payment. Check the configured secret key and try again.");
            }

            return jsonResponse({
                authorization_url: resultData.authorization_url,
                reference
            });
        }

        if (body.action === "initialize_service_order") {
            return jsonResponse(
                await initializeServiceOrderPayment(request, user, body)
            );
        }

        if (body.action === "verify") {
            if (typeof body.reference !== "string") {
                throw new HttpError(400, "A Paystack reference is required.");
            }
            return jsonResponse(
                await verifyTransaction(body.reference, user.id, user.email)
            );
        }

        if (body.action === "verify_service_order") {
            if (typeof body.reference !== "string") {
                throw new HttpError(400, "A Paystack reference is required.");
            }
            return jsonResponse(
                await verifyServiceOrderPayment(body.reference, user.id)
            );
        }

        throw new HttpError(400, "Use a supported wallet or service-order payment action.");
    } catch (error) {
        console.error("Paystack function error:", error);
        const status = error instanceof HttpError ? error.status : 500;
        const message = error instanceof HttpError ? error.message : "Payment request failed.";
        return jsonResponse({ error: message }, status);
    }
});
