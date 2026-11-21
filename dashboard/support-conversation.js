(function () {
    const SUPABASE_URL = "https://gykkocmrjfjocmwjwfst.supabase.co";
    const SUPABASE_KEY = "sb_publishable_WSvJdtO4jRhbXw4PZexD0w_gBEiCkFT";
    const supabaseClient = window.supabase
        ? window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY)
        : null;
    const ticketId = new URLSearchParams(window.location.search).get("ticket");
    const ticketIdPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const pageStatus = document.getElementById("pageStatus");
    const messagesContainer = document.getElementById("conversationMessages");
    const replyForm = document.getElementById("replyForm");
    const replyInput = document.getElementById("replyMessage");
    const sendButton = document.getElementById("sendReply");
    let supportUser = null;
    let activeTicket = null;

    function setStatus(message, isError) {
        pageStatus.textContent = message;
        pageStatus.classList.toggle("error", Boolean(isError));
    }

    function errorMessage(error) {
        return error && error.message
            ? error.message
            : "An unexpected error occurred.";
    }

    function renderMessages(messages) {
        messagesContainer.replaceChildren();
        if (!messages.length) {
            messagesContainer.textContent = "No messages have been posted yet.";
            return;
        }

        messages.forEach(message => {
            const bubble = document.createElement("article");
            bubble.className = "message-bubble";
            if (message.sender_id === supportUser.id) {
                bubble.classList.add("mine");
            }

            const sender = document.createElement("strong");
            sender.textContent = message.is_admin ? "StudentPlug Support" : "You";
            const content = document.createElement("p");
            content.textContent = message.message;
            const timestamp = document.createElement("time");
            const createdAt = new Date(message.created_at);
            timestamp.dateTime = createdAt.toISOString();
            timestamp.textContent = createdAt.toLocaleString();
            bubble.append(sender, content, timestamp);
            messagesContainer.appendChild(bubble);
        });

        messagesContainer.scrollTop = messagesContainer.scrollHeight;
    }

    async function loadMessages() {
        messagesContainer.textContent = "Loading conversation...";
        const { data, error } = await supabaseClient
            .from("support_messages")
            .select("id, sender_id, message, is_admin, created_at")
            .eq("ticket_id", activeTicket.id)
            .order("created_at", { ascending: true });

        if (error) throw error;
        renderMessages(data || []);
    }

    async function loadTicket() {
        const { data, error } = await supabaseClient
            .from("support_tickets")
            .select("id, subject, category, status, created_at")
            .eq("id", ticketId)
            .eq("user_id", supportUser.id)
            .maybeSingle();

        if (error) throw error;
        if (!data) {
            setStatus("This support ticket could not be found or you do not have access.", true);
            replyForm.hidden = true;
            messagesContainer.textContent = "";
            return false;
        }

        activeTicket = data;
        document.getElementById("ticketSubject").textContent = data.subject;
        document.getElementById("ticketDescription").textContent =
            "Continue your conversation with StudentPlug Support.";
        document.getElementById("ticketCategory").textContent =
            data.category.replaceAll("_", " ");
        document.getElementById("ticketStatus").textContent =
            data.status.replaceAll("_", " ");
        document.getElementById("ticketCreated").textContent =
            new Date(data.created_at).toLocaleString();

        const isClosed = ["resolved", "closed"].includes(data.status);
        replyInput.disabled = isClosed;
        sendButton.disabled = isClosed;
        if (isClosed) {
            setStatus("This ticket is closed to new replies.", false);
        } else {
            setStatus("", false);
        }

        await loadMessages();
        return true;
    }

    async function initializeConversation() {
        if (!ticketId || !ticketIdPattern.test(ticketId)) {
            setStatus("This support conversation link is invalid.", true);
            replyForm.hidden = true;
            messagesContainer.textContent = "";
            return;
        }

        if (!supabaseClient) {
            setStatus("Support is unavailable because the database connection could not be loaded.", true);
            replyForm.hidden = true;
            messagesContainer.textContent = "";
            return;
        }

        try {
            const { data, error } = await supabaseClient.auth.getSession();
            if (error) throw error;
            if (!data.session) {
                window.location.href = "../login.html";
                return;
            }

            supportUser = data.session.user;
            await loadTicket();
        } catch (error) {
            console.error("Unable to load support conversation:", error);
            setStatus(errorMessage(error), true);
            messagesContainer.textContent = "";
        }
    }

    replyForm.addEventListener("submit", async event => {
        event.preventDefault();
        if (!supportUser || !activeTicket || sendButton.disabled) return;

        const message = replyInput.value.trim();
        if (!message) return;

        sendButton.disabled = true;
        sendButton.textContent = "Sending...";
        try {
            const { error } = await supabaseClient
                .from("support_messages")
                .insert({
                    ticket_id: activeTicket.id,
                    sender_id: supportUser.id,
                    message,
                    is_admin: false
                });
            if (error) throw error;

            replyInput.value = "";
            await loadMessages();
            setStatus("Your reply was sent.", false);
        } catch (error) {
            console.error("Unable to send support reply:", error);
            setStatus(errorMessage(error), true);
        } finally {
            sendButton.textContent = "Send Reply";
            sendButton.disabled =
                !activeTicket || ["resolved", "closed"].includes(activeTicket.status);
        }
    });

    initializeConversation();
})();
