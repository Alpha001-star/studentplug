function getNotificationIcon(type) {
    const icons = {
        application: "📄",
        payment: "💳",
        withdrawal: "🏦",
        referral: "🎁",
        referral_reward: "💰",
        dispute: "⚖️",
        fraud_alert: "🚨",
        message: "💬",
        system: "🔔"
    };

    return icons[type] || "🔔";
}
