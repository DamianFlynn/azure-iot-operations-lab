# SIMULATED Sungrow logger (Modbus TCP, unit 247, FC4 registers 8000-8109). Python standard library only.
FROM docker.io/library/python:3.13-alpine@sha256:758d04216452bb905dc25d2c34792b88c111eb4306b754a4cabb655293fca8a5
LABEL org.opencontainers.image.title="sungrow-sim" \
      org.opencontainers.image.description="Simulated Sungrow data logger for the Azure IoT Operations lab (no real device data)" \
      org.opencontainers.image.source="https://github.com/DamianFlynn/azure-iot-operations-lab"
COPY sungrow_sim.py /app/sungrow_sim.py
USER 65534:65534
EXPOSE 5020
ENTRYPOINT ["python3", "-u", "/app/sungrow_sim.py"]
