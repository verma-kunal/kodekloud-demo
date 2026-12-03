const express = require("express");
const crypto = require("crypto");

const app = express();
const PORT = process.env.PORT || 3000;

// Kubernetes Downward API environment variables
const POD_NAME = process.env.POD_NAME || process.env.HOSTNAME || "local"; 
const POD_IP = process.env.POD_IP || "unknown"; 
const NODE_NAME = process.env.NODE_NAME || "local"; 

// Map Kubernetes node names to cloud providers
const cloudByNode = {
  "aws-worker": "aws",
  "azure-worker": "azure",
  "gcp-worker": "gcp",
};

const CLOUD = process.env.CLOUD_NAME || cloudByNode[NODE_NAME] || "unknown";

let shuttingDown = false;

// Root endpoint: describe the available API
app.get("/", (req, res) => {
  res.json({
    application: "multi-cloud-demo",
    description: "Multi-cloud Kubernetes demonstration API",
    endpoints: [
      "GET /api/info",
      "GET /healthz",
      "GET /readyz"
    ]
  });
});

// Return information about the pod handling this request
app.get("/api/info", (req, res) => {
  res.set("Cache-Control", "no-store");

  res.json({
    status: "ok",
    request_id: crypto.randomUUID(),
    timestamp: new Date().toISOString(),
    application: "multi-cloud-demo",
    instance: {
      pod: POD_NAME,
      pod_ip: POD_IP,
      node: NODE_NAME,
      cloud: CLOUD
    }
  });
});

// Liveness probe: is the application process alive?
app.get("/healthz", (req, res) => {
  res.status(200).json({
    status: "healthy"
  });
});

// Readiness probe: should this pod receive traffic?
app.get("/readyz", (req, res) => {
  if (shuttingDown) {
    return res.status(503).json({
      status: "not_ready",
      reason: "shutting_down"
    });
  }

  res.status(200).json({
    status: "ready"
  });
});

// Start the HTTP server
const server = app.listen(PORT, "0.0.0.0", () => {
  console.log(`Multi-Cloud Demo API running on port ${PORT}`);
  console.log(`Pod: ${POD_NAME}`);
  console.log(`Node: ${NODE_NAME}`);
  console.log(`Cloud: ${CLOUD}`);
});

// Graceful shutdown
function shutdown(signal) {
  console.log(`${signal} received. Starting graceful shutdown.`);

  shuttingDown = true;

  server.close((error) => {
    if (error) {
      console.error("Error during shutdown:", error);
      process.exit(1);
    }

    console.log("HTTP server closed.");
    process.exit(0);
  });
}

process.on("SIGTERM", () => shutdown("SIGTERM"));
process.on("SIGINT", () => shutdown("SIGINT"));
