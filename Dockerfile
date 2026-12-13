FROM ghcr.io/berriai/litellm:latest

WORKDIR /app

COPY config.yaml /app/config.yaml
COPY request_transformer.py /app/request_transformer.py

EXPOSE 4000

CMD ["--config", "/app/config.yaml"]
