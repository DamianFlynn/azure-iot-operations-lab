# SIMULATED IP camera: MediaMTX serves an ffmpeg test pattern over RTSP, onvif_sim.py answers ONVIF.
# One image, two containers in the pod (k8s/camera-sim/camera-sim.yaml). No footage of anything.
FROM docker.io/bluenviron/mediamtx:1.22.1-ffmpeg@sha256:60dfca38d79bdf40b608011396ef4f0ed8435c8d5419d99776dee0d0964d180e
LABEL org.opencontainers.image.title="camera-sim" \
      org.opencontainers.image.description="Simulated ONVIF/RTSP camera for the Azure IoT Operations lab (generated test pattern)" \
      org.opencontainers.image.source="https://github.com/DamianFlynn/azure-iot-operations-lab"
RUN apk add --no-cache python3 font-dejavu
COPY mediamtx.yml /mediamtx.yml
COPY onvif_sim.py /app/onvif_sim.py
USER 65534:65534
EXPOSE 8554 8000
