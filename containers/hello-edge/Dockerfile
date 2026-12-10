# Smallest proof image for the lab registry: built by ACR Tasks (az acr build), no local Docker.
# Base from MCR, not Docker Hub, so builds don't hit Docker Hub's anonymous pull limits.
FROM mcr.microsoft.com/azurelinux/busybox:1.36.1-azl3.0.20261207
LABEL org.opencontainers.image.source="https://github.com/DamianFlynn/azure-iot-operations-lab" \
      org.opencontainers.image.description="Azure IoT Operations lab: registry pull proof"
CMD ["sh", "-c", "echo hello-edge from $(hostname) at $(date -u +%FT%TZ); sleep 3600"]
