FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1
WORKDIR /app

RUN pip install --no-cache-dir confluent-kafka "psycopg[binary]" \
 && useradd --system --uid 10003 trafficconsumer

COPY consume.py /app/consume.py
USER trafficconsumer

CMD ["python", "/app/consume.py"]
