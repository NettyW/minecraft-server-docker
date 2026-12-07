ARG MINECRAFT_IMAGE_TAG=2026.11.1-java25
FROM itzg/minecraft-server:${MINECRAFT_IMAGE_TAG}

ADD --checksum=sha256:0ad843261c567d1924a017d542e14c40f2afff523d940c25ee000742fde4b3a9 --chmod=0644 \
    https://github.com/prometheus/jmx_exporter/releases/download/1.7.0/jmx_prometheus_javaagent-1.7.0.jar \
    /opt/monitoring/jmx-exporter.jar
COPY jmx-exporter.yaml /opt/monitoring/jmx-exporter.yaml
RUN chmod 0755 /opt/monitoring
