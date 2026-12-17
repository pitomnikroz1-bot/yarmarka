type SubmissionNotification = {
  table: "companies" | "products";
  item_name: string;
  category?: string;
  region?: string;
  phone?: string;
  contact_email?: string;
};

function jsonResponse(status: number, body: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function escapeTelegram(value: string): string {
  return value.replace(/([_*[\]()~`>#+\-=|{}.!])/g, "\\$1");
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return jsonResponse(405, { error: "Method not allowed" });
  }

  const expectedSecret = Deno.env.get("SUBMISSION_NOTIFICATION_WEBHOOK_SECRET");
  if (!expectedSecret || request.headers.get("x-submission-webhook-secret") !== expectedSecret) {
    return jsonResponse(401, { error: "Unauthorized" });
  }

  let submission: SubmissionNotification;
  try {
    submission = await request.json();
  } catch {
    return jsonResponse(400, { error: "Invalid JSON" });
  }

  if (!["companies", "products"].includes(submission.table) || typeof submission.item_name !== "string") {
    return jsonResponse(400, { error: "Invalid notification data" });
  }

  const token = Deno.env.get("TELEGRAM_BOT_TOKEN");
  const chatId = Deno.env.get("TELEGRAM_CHAT_ID");
  if (!token || !chatId) {
    console.error("Missing Telegram configuration");
    return jsonResponse(500, { error: "Telegram is not configured" });
  }

  const kind = submission.table === "companies" ? "Компания" : "Товар";
  const lines = [
    "🌿 Новая заявка",
    "",
    `*${kind}:* ${escapeTelegram(submission.item_name)}`,
  ];
  if (submission.category) lines.push(`*Категория:* ${escapeTelegram(submission.category)}`);
  if (submission.region) lines.push(`*Регион:* ${escapeTelegram(submission.region)}`);
  if (submission.phone) lines.push(`*Телефон:* ${escapeTelegram(submission.phone)}`);
  if (submission.contact_email) lines.push(`*E-mail:* ${escapeTelegram(submission.contact_email)}`);

  const telegramResponse = await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      chat_id: chatId,
      text: lines.join("\n"),
      parse_mode: "MarkdownV2",
      disable_web_page_preview: true,
    }),
  });

  if (!telegramResponse.ok) {
    const details = await telegramResponse.text().catch(() => "");
    console.error("Telegram rejected submission notification", telegramResponse.status, details);
    return jsonResponse(502, { error: "Telegram rejected the message" });
  }

  return jsonResponse(200, { status: "sent" });
});
