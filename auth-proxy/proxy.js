#!/usr/bin/env node
// =============================================================================
// proxy.js — Reverse auth proxy for sandboxed Claude Code sessions
//
// Listens on a local port (default 8787) and forwards requests to upstream
// services, injecting authentication headers. Credentials never enter the
// sandbox — only the proxy (running on the host) has access to them.
//
// Routes:
//   /github/*  → https://github.com/*       (GitHub API + git smart HTTP)
//   /npm/*     → https://registry.npmjs.org/* (npm registry)
//   /pypi/*    → https://pypi.org/*          (PyPI, or custom index)
//
// Read-only enforcement:
//   - Blocks git-receive-pack (git push)
//   - Blocks PUT/DELETE on npm registry (npm publish/unpublish)
//   - Blocks POST to PyPI upload endpoints
//
// Usage:
//   node proxy.js [--port 8787] [--config ~/.safe-ai/credentials.conf]
// =============================================================================

const http = require("http");
const https = require("https");
const fs = require("fs");
const path = require("path");
const url = require("url");

// --- Configuration ---

const DEFAULT_PORT = 8787;
const DEFAULT_CONFIG = path.join(
  process.env.HOME || "/root",
  ".safe-ai",
  "credentials.conf"
);

function parseArgs() {
  const args = process.argv.slice(2);
  const config = { port: DEFAULT_PORT, configPath: DEFAULT_CONFIG };

  for (let i = 0; i < args.length; i++) {
    switch (args[i]) {
      case "--port":
        config.port = parseInt(args[++i], 10);
        break;
      case "--config":
        config.configPath = args[++i];
        break;
      case "--help":
        console.log(`Usage: node proxy.js [--port ${DEFAULT_PORT}] [--config ${DEFAULT_CONFIG}]`);
        process.exit(0);
    }
  }

  return config;
}

// --- Credential loading ---

// Parse INI-style credentials.conf
// Format:
//   [github]
//   token=ghp_xxxxx
//
//   [npm]
//   token=npm_xxxxx
//
//   [pypi]
//   token=pypi-xxxxx
//   index_url=https://private.pypi.example.com/simple/
function loadCredentials(configPath) {
  if (!fs.existsSync(configPath)) {
    console.warn(`[proxy] WARNING: Credentials file not found: ${configPath}`);
    console.warn("[proxy] The proxy will forward requests without authentication.");
    return {};
  }

  const content = fs.readFileSync(configPath, "utf-8");
  const sections = {};
  let currentSection = null;

  for (const rawLine of content.split("\n")) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;

    const sectionMatch = line.match(/^\[(\w+)\]$/);
    if (sectionMatch) {
      currentSection = sectionMatch[1].toLowerCase();
      sections[currentSection] = {};
      continue;
    }

    if (currentSection) {
      const kvMatch = line.match(/^(\w+)\s*=\s*(.+)$/);
      if (kvMatch) {
        sections[currentSection][kvMatch[1].toLowerCase()] = kvMatch[2].trim();
      }
    }
  }

  return sections;
}

// --- Route definitions ---

function buildRoutes(credentials) {
  const routes = {};

  // GitHub
  routes.github = {
    upstream: "https://github.com",
    auth: credentials.github?.token
      ? { Authorization: `Basic ${Buffer.from(`x-access-token:${credentials.github.token}`).toString("base64")}` }
      : null,
  };

  // npm registry
  routes.npm = {
    upstream: "https://registry.npmjs.org",
    auth: credentials.npm?.token
      ? { Authorization: `Bearer ${credentials.npm.token}` }
      : null,
  };

  // PyPI
  const pypiIndexUrl = credentials.pypi?.index_url || "https://pypi.org";
  routes.pypi = {
    upstream: pypiIndexUrl,
    auth: credentials.pypi?.token
      ? { Authorization: `Basic ${Buffer.from(`__token__:${credentials.pypi.token}`).toString("base64")}` }
      : null,
  };

  return routes;
}

// --- Read-only enforcement ---

function isWriteOperation(routeName, method, reqPath) {
  // Git push: blocks requests to */git-receive-pack
  if (reqPath.includes("/git-receive-pack")) {
    return { blocked: true, reason: "git push (git-receive-pack) is blocked" };
  }

  // npm publish/unpublish: blocks PUT and DELETE on npm registry
  if (routeName === "npm" && (method === "PUT" || method === "DELETE")) {
    return { blocked: true, reason: `npm ${method} is blocked (publish/unpublish)` };
  }

  // PyPI upload: blocks POST to upload endpoints
  if (routeName === "pypi" && method === "POST") {
    return { blocked: true, reason: "PyPI upload (POST) is blocked" };
  }

  return { blocked: false };
}

// --- Request logging ---

function logRequest(method, reqUrl, statusCode, routeName, blocked) {
  const timestamp = new Date().toISOString();
  const status = blocked ? "BLOCKED" : statusCode;
  console.log(`[proxy] ${timestamp} ${method} ${reqUrl} → ${routeName || "unknown"} [${status}]`);
}

// --- Proxy handler ---

function createHandler(routes) {
  return (req, res) => {
    const parsedUrl = url.parse(req.url);
    const reqPath = parsedUrl.path || "/";

    // Extract route name from first path segment: /github/... → github
    const pathParts = reqPath.split("/").filter(Boolean);
    if (pathParts.length === 0) {
      res.writeHead(200, { "Content-Type": "text/plain" });
      res.end("safe-ai auth proxy\n");
      return;
    }

    const routeName = pathParts[0].toLowerCase();
    const route = routes[routeName];

    if (!route) {
      logRequest(req.method, reqPath, 404, null, false);
      res.writeHead(404, { "Content-Type": "text/plain" });
      res.end(`Unknown route: /${routeName}\nAvailable routes: /${Object.keys(routes).join(", /")}\n`);
      return;
    }

    // Reconstruct upstream path (strip the route prefix)
    const upstreamPath = "/" + pathParts.slice(1).join("/") + (parsedUrl.search || "");

    // Check read-only enforcement
    const writeCheck = isWriteOperation(routeName, req.method, upstreamPath);
    if (writeCheck.blocked) {
      logRequest(req.method, reqPath, 403, routeName, true);
      res.writeHead(403, { "Content-Type": "text/plain" });
      res.end(`Blocked: ${writeCheck.reason}\n`);
      return;
    }

    // Build upstream URL
    const upstream = url.parse(route.upstream);
    const upstreamOptions = {
      hostname: upstream.hostname,
      port: upstream.port || 443,
      path: upstreamPath,
      method: req.method,
      headers: { ...req.headers },
    };

    // Remove host header (will be set by upstream connection)
    delete upstreamOptions.headers.host;
    upstreamOptions.headers.host = upstream.hostname;

    // Inject auth headers
    if (route.auth) {
      Object.assign(upstreamOptions.headers, route.auth);
    }

    // Forward the request
    const proxyReq = https.request(upstreamOptions, (proxyRes) => {
      logRequest(req.method, reqPath, proxyRes.statusCode, routeName, false);

      // Forward status and headers
      res.writeHead(proxyRes.statusCode, proxyRes.headers);
      proxyRes.pipe(res);
    });

    proxyReq.on("error", (err) => {
      logRequest(req.method, reqPath, 502, routeName, false);
      console.error(`[proxy] Upstream error for ${routeName}: ${err.message}`);
      res.writeHead(502, { "Content-Type": "text/plain" });
      res.end(`Upstream error: ${err.message}\n`);
    });

    // Pipe request body (for POST, etc.)
    req.pipe(proxyReq);
  };
}

// --- Main ---

function main() {
  const config = parseArgs();

  console.log(`[proxy] Loading credentials from: ${config.configPath}`);
  const credentials = loadCredentials(config.configPath);

  const configuredServices = Object.keys(credentials);
  if (configuredServices.length > 0) {
    console.log(`[proxy] Configured services: ${configuredServices.join(", ")}`);
  } else {
    console.log("[proxy] No credentials configured — proxy will forward without auth");
  }

  const routes = buildRoutes(credentials);
  const handler = createHandler(routes);
  const server = http.createServer(handler);

  server.listen(config.port, "0.0.0.0", () => {
    console.log(`[proxy] Auth proxy listening on http://0.0.0.0:${config.port}`);
    console.log(`[proxy] Routes:`);
    for (const [name, route] of Object.entries(routes)) {
      const authStatus = route.auth ? "authenticated" : "no auth";
      console.log(`[proxy]   /${name}/* → ${route.upstream}/* (${authStatus})`);
    }
    console.log("[proxy] Read-only enforcement: enabled (git push, npm publish, pip upload blocked)");
    console.log("[proxy] Ready");
  });

  // Graceful shutdown
  const shutdown = (signal) => {
    console.log(`\n[proxy] Received ${signal}, shutting down...`);
    server.close(() => {
      console.log("[proxy] Stopped");
      process.exit(0);
    });
    // Force exit after 5s
    setTimeout(() => process.exit(1), 5000);
  };

  process.on("SIGTERM", () => shutdown("SIGTERM"));
  process.on("SIGINT", () => shutdown("SIGINT"));

  // Write PID file for proxy-ctl.sh
  const pidFile = path.join(
    process.env.HOME || "/root",
    ".safe-ai",
    "proxy.pid"
  );
  try {
    fs.mkdirSync(path.dirname(pidFile), { recursive: true });
    fs.writeFileSync(pidFile, String(process.pid));
  } catch (err) {
    console.warn(`[proxy] Could not write PID file: ${err.message}`);
  }
}

main();
