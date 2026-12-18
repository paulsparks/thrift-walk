import { isIPv6 } from "node:net";

// Who a request comes from, for limits per address. No imports from the
// rest of lib/, so lib/auth.ts and lib/email-quota.ts can use it.

/**
 * The client's address. In production Caddy sets X-Forwarded-For to the
 * address it saw (it does not pass on one the client sent), and the web
 * container is reachable only through Caddy.
 */
export function clientIp(headers: Headers) {
    const forwarded = headers.get("x-forwarded-for")?.split(",")[0]?.trim();
    return forwarded || headers.get("x-real-ip")?.trim() || "unknown";
}

/**
 * The network an address belongs to for per-address limits: an IPv4
 * address as is, an IPv6 address by its /64 (whoever holds one address
 * usually holds the whole /64 and could otherwise use a new address for
 * each request).
 */
export function guessNetwork(ip: string) {
    const mapped = /^::ffff:(\d+\.\d+\.\d+\.\d+)$/i.exec(ip);
    if (mapped) return mapped[1];
    if (!isIPv6(ip)) return ip;
    const groups = (part: string) =>
        part
            ? part
                  .split(":")
                  .flatMap((g) => (g.includes(".") ? ["0", "0"] : [g]))
            : [];
    const [head, tail] = ip.split("::");
    const first = groups(head);
    const last = tail === undefined ? [] : groups(tail);
    const all = [
        ...first,
        ...Array(Math.max(0, 8 - first.length - last.length)).fill("0"),
        ...last,
    ];
    return `${all
        .slice(0, 4)
        .map((g) => Number.parseInt(g, 16).toString(16))
        .join(":")}::/64`;
}
