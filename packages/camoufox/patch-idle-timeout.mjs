import fs from "node:fs";

const file = process.argv[2];
let src = fs.readFileSync(file, "utf8");

function replaceOnce(target, replacement) {
  const parts = src.split(target);
  if (parts.length !== 2) {
    throw new Error(`expected 1 occurrence of anchor: ${target.slice(0, 80)}`);
  }
  src = parts[0] + replacement + parts[1];
}

replaceOnce(
  `  if (browserContext.isClosed())\n    throw new Error("Browser context was closed before the daemon could start");\n  const server =`,
  `  if (browserContext.isClosed())\n    throw new Error("Browser context was closed before the daemon could start");\n  const idleTimeoutMs = Number(process.env.CAMOUFOX_IDLE_TIMEOUT_MS ?? 1800000);\n  let activeCalls = 0;\n  let stopping = false;\n  let idleTimer = null;\n  const clearIdleTimer = () => {\n    if (idleTimer !== null) {\n      clearTimeout(idleTimer);\n      idleTimer = null;\n    }\n  };\n  const resetIdleTimer = () => {\n    clearIdleTimer();\n    if (!stopping && idleTimeoutMs > 0 && activeCalls === 0) {\n      idleTimer = setTimeout(async () => {\n        stopping = true;\n        await deleteSessionFile(clientInfo, sessionConfig).catch(() => {});\n        if (options?.exitOnClose)\n          gracefullyProcessExitDoNotHang(0);\n      }, idleTimeoutMs);\n      idleTimer.unref();\n    }\n  };\n  const server =`,
);

replaceOnce(
  `    connection.onmessage = async (message) => {\n      const { id, method, params: params2 } = message;\n      try {\n        if (method === "stop") {`,
  `    connection.onmessage = async (message) => {\n      const { id, method, params: params2 } = message;\n      clearIdleTimer();\n      activeCalls++;\n      try {\n        if (method === "stop") {\n          stopping = true;\n          clearIdleTimer();`,
);

replaceOnce(
  `        connection.send({ id, error }).catch(() => {\n        });\n      }\n    };\n  });\n  decorateServer(server);\n  browserContext.on("close", () => Promise.resolve().then(async () => {`,
  `        connection.send({ id, error }).catch(() => {\n        });\n      } finally {\n        activeCalls--;\n        resetIdleTimer();\n      }\n    };\n  });\n  decorateServer(server);\n  browserContext.on("close", () => Promise.resolve().then(async () => {\n    stopping = true;\n    clearIdleTimer();`,
);

replaceOnce(
  `  await saveSessionFile(clientInfo, sessionConfig);\n  return socketPath;`,
  `  await saveSessionFile(clientInfo, sessionConfig);\n  resetIdleTimer();\n  return socketPath;`,
);

fs.writeFileSync(file, src, "utf8");
