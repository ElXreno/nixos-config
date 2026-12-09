const DAY = 86400;
const NARINFO_TTL = 7 * DAY;
const NAR_TTL = 30 * DAY;
const MISSING_TTL = 300;
const DOWN_TTL = 60;
const DOWN_AFTER = 3;
const LOOKUP_ATTEMPTS = 2;
const LOOKUP_RETRY_MS = 100;
const LOOKUP_TIMEOUT_MS = 2000;
const MAX_CONCURRENT_LOOKUPS = 6;
const NAR_HEADERS_TIMEOUT_MS = 10000;
const PRIORITY = 30;

const narinfoPath = /^\/([0-9a-df-np-sv-z]{32})\.narinfo$/;
const narPath = /^\/u\/([a-z0-9-]+)\/(.+)$/;
const narHeaders = [
  "content-type",
  "content-length",
  "content-range",
  "accept-ranges",
  "etag",
  "last-modified",
];

export function upstreamsOf(env) {
  return typeof env.UPSTREAMS === "string"
    ? JSON.parse(env.UPSTREAMS)
    : env.UPSTREAMS;
}

export function rewriteNarinfo(text, name) {
  let url;
  const lines = text.split("\n").map((line) => {
    if (!line.startsWith("URL: ")) {
      return line;
    }
    url = line.slice(5);
    return `URL: u/${name}/${url}`;
  });
  const unsafe =
    !url ||
    url.startsWith("/") ||
    url.includes("://") ||
    url.split(/[/?]/).includes("..");
  return unsafe ? null : lines.join("\n");
}

export function isCompressedNarinfo(text) {
  return !/^Compression:\s*none\s*$/m.test(text);
}

function text(body, status, headers = {}) {
  return new Response(body, {
    status,
    headers: { "content-type": "text/plain; charset=utf-8", ...headers },
  });
}

function forMethod(request, response) {
  return request.method === "HEAD"
    ? new Response(null, { status: response.status, headers: response.headers })
    : response;
}

function info(request, env) {
  const origin = new URL(request.url).origin;
  const upstreams = upstreamsOf(env);
  return text(
    [
      `substituters = ${origin}`,
      `trusted-public-keys = ${upstreams.map((upstream) => upstream.key).join(" ")}`,
      "",
      ...upstreams.map((upstream) => `${upstream.name} ${upstream.url}`),
      "",
    ].join("\n"),
    200,
    { "cache-control": "public, max-age=3600" },
  );
}

function sleep(ms, signal) {
  if (signal.aborted) {
    return Promise.resolve();
  }
  return new Promise((resolve) => {
    const onAbort = () => {
      clearTimeout(timer);
      resolve();
    };
    const timer = setTimeout(() => {
      signal.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    signal.addEventListener("abort", onAbort, { once: true });
  });
}

async function ask(upstream, hash, signal) {
  try {
    const response = await fetch(`${upstream.url}/${hash}.narinfo`, {
      headers: { "accept-encoding": "identity" },
      signal: AbortSignal.any([signal, AbortSignal.timeout(LOOKUP_TIMEOUT_MS)]),
    });
    if (response.status !== 200) {
      await response.body?.cancel();
      const missing = response.status === 404 || response.status === 403;
      return missing
        ? { state: "missing" }
        : {
            state: "failed",
            reason: `status ${response.status}`,
            retryable: response.status >= 500,
          };
    }
    const raw = await response.text();
    const body = rewriteNarinfo(raw, upstream.name);
    return body === null
      ? {
          state: "failed",
          reason: "narinfo without a usable URL",
          retryable: false,
        }
      : { state: "found", body, compressed: isCompressedNarinfo(raw) };
  } catch (error) {
    return { state: "failed", reason: String(error), retryable: true };
  }
}

async function lookup(upstream, hash, signal) {
  let result;
  for (let attempt = 0; attempt < LOOKUP_ATTEMPTS; attempt++) {
    if (attempt > 0) {
      await sleep(LOOKUP_RETRY_MS * attempt, signal);
      if (signal.aborted) {
        return result;
      }
    }
    result = await ask(upstream, hash, signal);
    if (result.state !== "failed" || !result.retryable || signal.aborted) {
      break;
    }
  }
  return result;
}

function searchPool(entries, hash, controller, initialFallback) {
  return new Promise((resolve) => {
    const results = new Map();
    let fallback = initialFallback;
    let settled = false;
    let next = 0;

    const finish = (outcome) => {
      if (!settled) {
        settled = true;
        resolve(outcome);
      }
    };

    const workerCount = Math.min(MAX_CONCURRENT_LOOKUPS, entries.length);
    if (workerCount === 0) {
      finish(fallback ?? { results });
      return;
    }

    const runWorker = async () => {
      while (!settled && next < entries.length) {
        const entry = entries[next++];
        let result;
        try {
          result = await lookup(entry.upstream, hash, controller.signal);
        } catch (error) {
          result = { state: "failed", reason: String(error), retryable: false };
        }
        results.set(entry.index, result);
        if (result.state === "found") {
          if (result.compressed) {
            controller.abort();
            finish({ index: entry.index, result });
            return;
          }
          if (!fallback) {
            fallback = { index: entry.index, result };
          }
        }
      }
    };

    Promise.all(Array.from({ length: workerCount }, runWorker)).then(() => {
      finish(fallback ?? { results });
    });
  });
}

async function searchUpstreams(live, hash, controller) {
  if (live.length === 0) {
    return { results: [] };
  }

  const results = new Array(live.length);
  const primary = await lookup(live[0], hash, controller.signal);
  results[0] = primary;

  if (primary.state === "found" && primary.compressed) {
    return { index: 0, result: primary };
  }

  const initialFallback =
    primary.state === "found" ? { index: 0, result: primary } : null;
  const rest = live.slice(1).map((upstream, offset) => ({
    index: offset + 1,
    upstream,
  }));
  const outcome = await searchPool(rest, hash, controller, initialFallback);
  if (outcome.result) {
    return outcome;
  }

  for (const [index, result] of outcome.results.entries()) {
    results[index] = result;
  }
  return { results };
}

async function failuresOf(cache, key) {
  try {
    const stored = await cache.match(key);
    const now = Date.now();
    return Object.fromEntries(
      Object.entries(stored ? await stored.json() : {}).filter(
        ([, failure]) => failure.until > now,
      ),
    );
  } catch {
    return {};
  }
}

async function narinfo(request, env, ctx, hash) {
  const cache = caches.default;
  const key = new Request(new URL(`/${hash}.narinfo`, request.url));
  try {
    const cached = await cache.match(key);
    if (cached) {
      return forMethod(request, cached);
    }
  } catch {}

  const failuresKey = new Request(new URL("/.failures", request.url));
  const failures = await failuresOf(cache, failuresKey);
  const live = upstreamsOf(env).filter(
    (upstream) => (failures[upstream.name]?.count ?? 0) < DOWN_AFTER,
  );

  const started = Date.now();
  const controller = new AbortController();
  const outcome = await searchUpstreams(live, hash, controller);

  if (outcome.result) {
    controller.abort();
    const response = new Response(outcome.result.body, {
      status: 200,
      headers: {
        "content-type": "text/x-nix-narinfo",
        "cache-control": `public, max-age=${NARINFO_TTL}`,
        "x-upstream": live[outcome.index].name,
        "server-timing": `lookup;dur=${Date.now() - started}`,
      },
    });
    ctx.waitUntil(cache.put(key, response.clone()).catch(() => {}));
    return forMethod(request, response);
  }

  const failed = live.filter(
    (_, index) => outcome.results[index]?.state === "failed",
  );
  if (failed.length > 0) {
    const until = Date.now() + DOWN_TTL * 1000;
    for (const upstream of failed) {
      const count = (failures[upstream.name]?.count ?? 0) + 1;
      failures[upstream.name] = { count, until };
      console.warn(
        `${upstream.name} failed ${count} time(s): ${outcome.results[live.indexOf(upstream)].reason}`,
      );
    }
    ctx.waitUntil(
      cache
        .put(
          failuresKey,
          new Response(JSON.stringify(failures), {
            headers: {
              "content-type": "application/json",
              "cache-control": `max-age=${DOWN_TTL}`,
            },
          }),
        )
        .catch(() => {}),
    );
    return text("upstream lookup failed\n", 503, {
      "retry-after": "1",
      "cache-control": "no-store",
      "x-failed": failed.map((upstream) => upstream.name).join(","),
    });
  }

  const response = text("not found\n", 404, {
    "cache-control": `public, max-age=${MISSING_TTL}`,
  });
  ctx.waitUntil(cache.put(key, response.clone()).catch(() => {}));
  return forMethod(request, response);
}

async function nar(request, env, name, path, search) {
  const upstream = upstreamsOf(env).find(
    (candidate) => candidate.name === name,
  );
  if (!upstream) {
    return text("unknown upstream\n", 404);
  }

  const headers = new Headers({ "accept-encoding": "identity" });
  if (request.headers.has("range")) {
    headers.set("range", request.headers.get("range"));
  }

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), NAR_HEADERS_TIMEOUT_MS);
  let response;
  try {
    response = await fetch(`${upstream.url}/${path}${search}`, {
      method: request.method,
      headers,
      signal: controller.signal,
    });
  } catch {
    return text("upstream unreachable\n", 502, { "cache-control": "no-store" });
  } finally {
    clearTimeout(timer);
  }

  if (response.status === 404 || response.status === 403) {
    await response.body?.cancel().catch(() => {});
    return text("not found\n", 404, { "cache-control": "public, max-age=60" });
  }
  if (response.status !== 200 && response.status !== 206) {
    await response.body?.cancel().catch(() => {});
    return text("upstream error\n", 502, { "cache-control": "no-store" });
  }

  const out = new Headers({
    "cache-control": `public, immutable, max-age=${NAR_TTL}`,
    "x-upstream": upstream.name,
  });
  for (const header of narHeaders) {
    if (response.headers.has(header)) {
      out.set(header, response.headers.get(header));
    }
  }
  if (request.method === "HEAD") {
    await response.body?.cancel().catch(() => {});
    return new Response(null, { status: response.status, headers: out });
  }
  return new Response(response.body, {
    status: response.status,
    headers: out,
  });
}

export default {
  async fetch(request, env, ctx) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return text("method not allowed\n", 405, { allow: "GET, HEAD" });
    }

    const url = new URL(request.url);

    if (url.pathname === "/nix-cache-info") {
      return forMethod(
        request,
        text(
          `StoreDir: /nix/store\nWantMassQuery: 1\nPriority: ${PRIORITY}\n`,
          200,
          { "cache-control": "public, max-age=3600" },
        ),
      );
    }

    if (url.pathname === "/") {
      return forMethod(request, info(request, env));
    }

    const narinfoMatch = narinfoPath.exec(url.pathname);
    if (narinfoMatch) {
      return narinfo(request, env, ctx, narinfoMatch[1]);
    }

    const narMatch = narPath.exec(url.pathname);
    if (narMatch) {
      return nar(request, env, narMatch[1], narMatch[2], url.search);
    }

    return text("not found\n", 404);
  },
};
