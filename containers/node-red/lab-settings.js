// Node-RED settings for the lab (baked into the image, selected with --settings).
// Nothing secret lives here: the admin password and the credential secret come from a Kubernetes secret
// (environment variables). The editor is ClusterIP-only and reached through kubectl port-forward.
const path = require("path");
// bcryptjs ships with Node-RED; resolve it from Node-RED's own install, not from /data.
const bcrypt = require(require.resolve("bcryptjs", { paths: [path.join(__dirname, "node_modules"), "/usr/src/node-red/node_modules"] }));

if (!process.env.NODE_RED_ADMIN_PASSWORD || !process.env.NODE_RED_CREDENTIAL_SECRET) {
  throw new Error("NODE_RED_ADMIN_PASSWORD and NODE_RED_CREDENTIAL_SECRET must be set");
}

module.exports = {
  uiPort: 1880,
  flowFile: "flows.json",
  flowFilePretty: true,
  credentialSecret: process.env.NODE_RED_CREDENTIAL_SECRET,
  adminAuth: {
    type: "credentials",
    users: [{
      username: process.env.NODE_RED_ADMIN_USER || "admin",
      password: bcrypt.hashSync(process.env.NODE_RED_ADMIN_PASSWORD, 10),
      permissions: "*",
    }],
  },
  // No update/telemetry calls home, no projects, no runtime npm installs from flows.
  diagnostics: { enabled: false, ui: false },
  telemetry: { enabled: false },
  editorTheme: { projects: { enabled: false }, palette: { editable: false } },
  functionExternalModules: false,
  externalModules: { autoInstall: false, palette: { allowInstall: false }, modules: { allowInstall: false } },
  exportGlobalContextKeys: false,
  // Two context stores: `memory` (the default) is empty after a restart, `disk` is a file on the /data volume.
  // `disk` writes every 1 s (Node-RED's default is 30 s): a crash can still lose that last second.
  contextStorage: {
    default: { module: "memory" },
    memory: { module: "memory" },
    disk: { module: "localfilesystem", config: { flushInterval: 1 } },
  },
  logging: { console: { level: "info", metrics: false, audit: false } },
};
