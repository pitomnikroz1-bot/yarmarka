type StatusNotification = {
  table: "companies" | "products";
  status: "approved" | "rejected";
  item_name: string;
  contact_email: string;
};

function jsonResponse(status: number, body: Record<string, string>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function escapeHtml(value: string): string {
  return value.replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  })[char] ?? char);
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return jsonResponse(405, { error: "Method not allowed" });
  }

  const expectedSecret = Deno.env.get("STATUS_NOTIFICATION_WEBHOOK_SECRET");
  if (!expectedSecret || request.headers.get("x-status-webhook-secret") !== expectedSecret) {
    return jsonResponse(401, { error: "Unauthorized" });
  }

  let notification: StatusNotification;
  try {
    notification = await request.json();
  } catch {
    return jsonResponse(400, { error: "Invalid JSON" });
  }

  if (
    !["companies", "products"].includes(notification.table) ||
    !["approved", "rejected"].includes(notification.status) ||
    !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(notification.contact_email) ||
    typeof notification.item_name !== "string"
  ) {
    return jsonResponse(400, { error: "Invalid notification data" });
  }

  const apiKey = Deno.env.get("RESEND_API_KEY");
  const sender = Deno.env.get("STATUS_NOTIFICATION_FROM");
  if (!apiKey || !sender) {
    console.error("Missing Resend configuration");
    return jsonResponse(500, { error: "Email service is not configured" });
  }

  const approved = notification.status === "approved";
  const kind = notification.table === "companies" ? "компании" : "товара";
  const itemName = escapeHtml(notification.item_name);
  const result = approved ? "одобрена" : "не одобрена";
  const response = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: {
      authorization: `Bearer ${apiKey}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({
      from: sender,
      to: [notification.contact_email],
      subject: `Результат проверки заявки на размещение ${kind}`,
      html: `<p>Заявка на размещение ${kind} «${itemName}» ${result}.</p><p>С уважением,<br>Ярмарка растений</p>`,
    }),
  });

  if (!response.ok) {
    console.error("Resend rejected status notification", response.status);
    return jsonResponse(502, { error: "Email provider rejected the message" });
  }

  return jsonResponse(200, { status: "sent" });
});
