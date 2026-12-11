# Node-RED for the lab: the official image pinned by digest, with the Modbus nodes BAKED IN at build time
# (no initContainer, no runtime npm install, no palette installs from the editor). Built with `az acr build`
# into the lab registry and pulled by workload identity (msi-acrpull), like the part 4 test image.
FROM docker.io/nodered/node-red:4.1.18-22@sha256:8a6be131ef9adc4283bbac0c03429db071c52154c11db011773c6cfe26608f98
LABEL org.opencontainers.image.title="node-red-lab" \
      org.opencontainers.image.description="Node-RED 4.1.18 + node-red-contrib-modbus 5.62.1 for the Azure IoT Operations lab" \
      org.opencontainers.image.source="https://github.com/DamianFlynn/azure-iot-operations-lab"
RUN npm install --no-audit --no-fund --omit=dev --save-exact node-red-contrib-modbus@5.62.1
COPY lab-settings.js /usr/src/node-red/lab-settings.js
# The official entrypoint passes its arguments on to red.js. It ignores NODE_RED_OPTIONS: with that variable alone
# Node-RED wrote its default settings.js into /data and ran WITHOUT adminAuth (lab-1 image, 2026-12-11).
CMD ["--settings", "/usr/src/node-red/lab-settings.js"]
