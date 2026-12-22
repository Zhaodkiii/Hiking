import http from "../http";

export const endpoints = {
  M01: ["GET", "channel-settings/", "channel.read"],
  M02: ["POST", "probes/", "probe.create"],
  M03: ["GET", "probes/:id/", "probe.read"],
  M04: ["POST", "probes/:id/observation/", "probe.attest"],
  M05: ["GET", "notification-intents/", "trace.read"],
  M06: ["GET", "notification-intents/:id/", "trace.read"],
  M07: ["GET", "notifications/records/:channel/", "delivery.read"],
  M08: ["GET", "notifications/logs/detail/:id/", "delivery.read"],
  M09: ["POST", "deliveries/:id/retry/", "delivery.retry"],
  M10: ["POST", "gates/:scope/", "gate.write"],
  M11: ["GET", "overview/", "overview.read"],
  M12: ["GET", "notification-scenes/", "scene.read"],
  M13: ["GET", "notification-scenes/:key/", "scene.read"],
  M14: ["PATCH", "notification-scenes/:key/", "scene.edit"],
  M15: ["GET", "notifications/templates/", "template.read"],
  M16: ["POST", "notifications/templates/", "template.edit"],
  M17: ["PATCH", "notifications/templates/:id/", "template.edit"],
  M18: ["POST", "notifications/preview/", "template.preview"],
  M19: ["POST", "reviews/", "review.submit"],
  M20: ["POST", "reviews/:id/decision/", "review.decide"],
  M21: ["POST", "versions/:id/publish/", "version.publish"],
  M22: ["POST", "versions/:id/rollback/", "version.rollback"],
  M23: ["GET", "notifications/suppressions/", "suppression.read"],
  M24: ["POST", "notifications/suppressions/", "suppression.add"],
  M25: [
    "POST",
    "notifications/suppressions/:id/release/",
    "suppression.release",
  ],
  M26: ["GET", "reviews/", "review.read"],
  M27: ["GET", "notifications/users/", "audience.read"],
  M28: ["POST", "audiences/estimate/", "audience.estimate"],
  M29: ["POST", "audiences/snapshots/", "audience.freeze"],
  M30: ["GET", "notifications/campaigns/", "campaign.read"],
  M31: ["POST", "notifications/campaigns/", "campaign.create"],
  M32: ["POST", "campaigns/:id/commands/", "campaign.execute"],
  M33: ["GET", "analytics/", "analytics.read"],
  M34: ["GET", "audit/", "audit.read"],
  M35: ["POST", "exports/", "export.create"],
  M36: ["GET", "exports/:id/", "export.read"],
  M37: [
    "POST",
    "notifications/sms-records/:id/query-send-details/",
    "sms.query",
  ],
  M38: ["GET", "campaigns/:id/", "campaign.read"],
} as const;
export type Op = keyof typeof endpoints;
export type Row = Record<string, any>;
export function request(
  op: Op,
  env: string,
  input: Row = {},
  path: Row = {},
  revision?: string,
  signal?: AbortSignal,
  key = crypto.randomUUID(),
  download?: string,
) {
  const [method, route] = endpoints[op];
  const url =
    "/api/admin/v1/notification-center/" +
    route.replace(/:(\w+)/g, (_, name) => encodeURIComponent(path[name]));
  const headers: Record<string, string> = {};
  if (method !== "GET") headers["Idempotency-Key"] = key;
  if (revision) headers["If-Match"] = '"' + revision + '"';
  if (download) headers["X-Download-Ref"] = download;
  const body = { ...input, env };
  return http.request<unknown, Row>({
    method,
    url,
    signal,
    headers,
    ...(method === "GET" ? { params: body } : { data: body }),
  });
}
