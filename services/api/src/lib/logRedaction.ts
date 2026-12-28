/**
 * What the request log may say about a request (#442 PR 3).
 *
 * Fastify's default request serializer logs `req.url` with its query string, and some links carry their
 * credential there: the account-deletion and digest-confirm links (`?token=`), the realtime ticket
 * (`?ticket=`), and a client that wrongly puts a JWT on the socket URL (`/v1/ws?token=`, refused by the
 * gateway but still logged before it refuses). The value is replaced, the parameter name is kept, so a
 * log line still says which kind of request it was.
 *
 * A few routes carry such a value in the path. There the log names the route's pattern instead of the address.
 */
const SECRET_QUERY_PARAMS = /([?&](?:token|ticket)=)[^&#]*/gi;

/**
 * Routes with a one-time value in the path, up to that value. `fixed` are the words other routes have in its place.
 * `test/log-route-names.test.ts` fails when a new route has a part in its path that nobody has judged.
 */
const ONE_TIME_PATHS: { pattern: string; fixed: string[] }[] = [
  { pattern: "/v1/devices/pair/:code", fixed: ["claim", "claims"] },
  // The mailed link carries the same id as its `?token=`.
  { pattern: "/v1/family/invites/:id", fixed: [] },
];
const ONE_TIME_URLS = ONE_TIME_PATHS.map(({ pattern, fixed }) => {
  const before = pattern.slice(0, pattern.lastIndexOf("/") + 1);
  const others = fixed.length === 0 ? "" : `(?!(?:${fixed.join("|")})(?:[/?#]|$))`;
  return { pattern, url: new RegExp(`^${before}${others}[^/?#]+`, "i") };
});

/** Also for an address no route answers, such as the right path with the wrong method. */
export function redactUrl(url: string): string {
  const path = ONE_TIME_URLS.reduce((all, { url: found, pattern }) => all.replace(found, () => pattern), url);
  return path.replace(SECRET_QUERY_PARAMS, "$1[redacted]");
}

/** True for a registered route (its pattern) whose address must not be logged, however the caller spelled it. */
export function hasOneTimePath(route: string): boolean {
  return ONE_TIME_PATHS.some(({ pattern }) => route === pattern || route.startsWith(`${pattern}/`));
}

type LoggedRequest = {
  method: string;
  url: string;
  hostname?: string;
  ip?: string;
  socket?: { remotePort?: number };
};

/** Fastify `logger.serializers`: the default request fields, with the URL redacted. */
export const LOGGER_SERIALIZERS = {
  req(req: LoggedRequest) {
    return {
      method: req.method,
      url: redactUrl(req.url),
      hostname: req.hostname,
      remoteAddress: req.ip,
      remotePort: req.socket?.remotePort,
    };
  },
};
